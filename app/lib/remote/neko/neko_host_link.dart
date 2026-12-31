import 'dart:async';
import 'dart:math';

import 'package:dsh_client/dsh_client.dart';

import '../link_status.dart';
import 'neko_ffi.dart';
import 'neko_host_config.dart';

class NekoHostLink implements HostLink {
  NekoHostLink({required this.config, required this.beginLogin, this.takeOtp, this.onVerified, Stream<void>? kicks}) {
    _kickSub = kicks?.listen((_) => kick());
  }

  NekoHostConfig config;
  final Future<NekoLogin> Function() beginLogin;
  final String? Function()? takeOtp;
  final Future<void> Function(String key)? onVerified;
  NekoBridgeSession? _bridge;
  NekoBridgeSession? get bridge => _bridge;
  Future<void> previousLoan = Future.value();

  final _statusController = StreamController<HostLinkStatus>.broadcast();
  final _clientController = StreamController<DshClient>.broadcast();
  StreamSubscription<void>? _kickSub;
  StreamSubscription<DshConnectionState>? _muxSub;
  StreamSubscription<DeviceHubPresence>? _presence;
  Timer? _watchdog;

  HostLinkStatus _status = HostLinkStatus.idle;
  DshClient? _client;
  int _handle = 0;
  int? _connectId;
  bool _closed = false;
  bool _cancelled = false;
  Future<DshClient>? _opening;

  @override
  HostLinkStatus get status => _status;

  @override
  Stream<HostLinkStatus> get statuses => _statusController.stream;

  @override
  DshClient? get currentClient => _client;

  @override
  Stream<DshClient> get clients => _clientController.stream;

  void updateConfig(NekoHostConfig next) {
    config = next;
  }

  void _emit(HostLinkStatus next) {
    if (_closed) return;
    _status = next;
    _statusController.add(next);
  }

  RelayPath? _mapPath(String path) => switch (path) {
    'lan' => RelayPath.lan,
    'quic' || 'quic6' || 'tcp-punch' || 'kcp' || 'kcp6' || 'webrtc' => RelayPath.p2p,
    'hbbr' || 'ws' || 'wss' => RelayPath.relay,
    'direct' => RelayPath.direct,
    _ => null,
  };

  @override
  Future<DshClient> open() {
    if (_closed) return Future.error(const HostLinkError(HostLinkErrorKind.tunnelFailed, '连接已关闭'));
    if (_client != null && _status.isConnected) {
      return Future.value(_client!);
    }
    return _opening ??= _connect().whenComplete(() => _opening = null);
  }

  Future<DshClient> _connect() async {
    _cancelled = false;
    _teardownSession();
    _emit(const HostLinkStatus(HostLinkPhase.connecting, step: HostLinkStep.connect, detail: 'NekoTunnel 正在连接…'));
    var manual = false;
    try {
      final otp = config.requireOtp ? takeOtp?.call() : null;
      if (config.requireOtp && otp == null) {
        const error = HostLinkError(HostLinkErrorKind.authFailed, '请从远程主机重新输入动态验证码');
        _emit(const HostLinkStatus(HostLinkPhase.failed, error: error));
        throw error;
      }
      final login = await beginLogin().timeout(const Duration(seconds: 10));
      final pw = login.password ?? '';
      if (_closed || _cancelled) throw const HostLinkError(HostLinkErrorKind.tunnelFailed, '已取消连接');
      final idPath = await nekoIdentityPath();
      if (_closed || _cancelled) throw const HostLinkError(HostLinkErrorKind.tunnelFailed, '已取消连接');
      manual = pw.isEmpty;
      if (manual) {
        _emit(const HostLinkStatus(HostLinkPhase.connecting, step: HostLinkStep.connect, detail: '等待机主手动同意…'));
      }
      final random = Random.secure();
      _connectId = (random.nextInt(1 << 21) << 32) | (random.nextInt(1 << 32) | 1);
      final NekoBridgeSession session;
      try {
        var expired = false;
        session =
            await NekoFfi.connectBridge(
                  identityPath: idPath,
                  connectId: _connectId,
                  cancelled: () => expired || _closed || _cancelled,
                  server: config.server,
                  relay: config.relay,
                  key: config.serverKey,
                  hostKey: config.hostKey,
                  ipFamily: config.ipFamily,
                  protocol: config.protocol,
                  routing: config.routing,
                  wss: config.wss,
                  peer: config.peerId,
                  password: pw,
                  otp: otp,
                  route: config.route,
                  service: config.service,
                )
                .then((result) {
                  if (expired) NekoFfi.closeBridge(result.handle);
                  return result;
                })
                .timeout(
                  Duration(seconds: manual ? 95 : 45),
                  onTimeout: () {
                    expired = true;
                    if (_connectId case final id?) NekoFfi.cancelConnect(id);
                    throw const HostLinkError(HostLinkErrorKind.tunnelFailed, '建立隧道超时，请重试', retryable: true);
                  },
                );
      } on NekoFfiException catch (error) {
        if (!_closed && !_cancelled) await login.failed(error);
        rethrow;
      } finally {
        _connectId = null;
      }
      if (_closed || _cancelled) {
        NekoFfi.closeBridge(session.handle);
        throw const HostLinkError(HostLinkErrorKind.tunnelFailed, '已取消连接');
      }
      _handle = session.handle;
      _bridge = session;
      if (config.hostKey.isEmpty && session.hostKey.isNotEmpty) {
        await onVerified?.call(session.hostKey).timeout(const Duration(seconds: 10));
      }
      await login.accepted().timeout(const Duration(seconds: 10));
      if (_closed || _cancelled) throw const HostLinkError(HostLinkErrorKind.tunnelFailed, '已取消连接');
      _emit(
        HostLinkStatus(
          HostLinkPhase.connecting,
          step: HostLinkStep.tunnel,
          completed: const {HostLinkStep.connect},
          detail: '已建立 ${session.pathLabel} 隧道，正在连接 Harness…',
        ),
      );
      final connection = DshConnection(session.base, httpClientFactory: session.makeClient);
      final DshClient client;
      try {
        var expired = false;
        client = await DshClient.connectCarrier(DshHttpCarrier(connection))
            .then((result) {
              if (expired) unawaited(result.close());
              return result;
            })
            .timeout(
              const Duration(seconds: 20),
              onTimeout: () {
                expired = true;
                throw const HostLinkError(HostLinkErrorKind.tunnelFailed, '隧道已建立，但 Harness 响应超时', retryable: true);
              },
            );
      } catch (_) {
        connection.close(force: true);
        rethrow;
      }
      if (_closed || _cancelled) {
        await client.close();
        _teardownSession();
        throw const HostLinkError(HostLinkErrorKind.tunnelFailed, '已取消连接');
      }
      _client = client;
      // The stock Host derives device status from this Gateway stream.
      // Older Hosts may lack it. Presence must not fail the chat connection.
      void startPresence() {
        if (_client != client || _presence != null) return;
        _presence = client.watchDevicePresence().listen(
          (_) {},
          onError: (Object _) {},
          onDone: () {
            if (_client == client) _presence = null;
          },
        );
      }

      startPresence();
      _muxSub = client.mux.states.listen((s) {
        if (s == DshConnectionState.connected) startPresence();
        if (s == DshConnectionState.closed && !_closed) {
          _onDisconnected('Harness 事件流断开');
        }
      });
      _watchdog = Timer.periodic(const Duration(seconds: 5), (_) => kick());
      _emit(
        HostLinkStatus(
          HostLinkPhase.connected,
          completed: const {HostLinkStep.connect, HostLinkStep.tunnel},
          path: _mapPath(session.path),
          detail: 'NekoTunnel (${session.pathLabel})',
        ),
      );
      _clientController.add(client);
      return client;
    } on HostLinkError catch (error) {
      _teardownSession();
      if (!_cancelled && _status.phase == HostLinkPhase.connecting) {
        _emit(HostLinkStatus(HostLinkPhase.failed, error: error));
      }
      rethrow;
    } on Object catch (e) {
      _teardownSession();
      if (_cancelled) throw const HostLinkError(HostLinkErrorKind.tunnelFailed, '已取消连接');
      final msg = e.toString();
      final refused = msg.contains('login refused') || msg.contains('password') || msg.contains('denied');
      final code = e is NekoFfiException ? e.code : null;
      final timedOut = e is TimeoutException || msg.toLowerCase().contains('timeout') || msg.contains('deadline');
      final kind = refused || (manual && !timedOut) || code == 'host_key_mismatch'
          ? HostLinkErrorKind.authFailed
          : HostLinkErrorKind.tunnelFailed;
      final err = HostLinkError(
        kind,
        code == 'host_key_mismatch'
            ? '被控端公钥与保存的设备不一致。请向机主核对并重新配对'
            : code == 'upgrade_required'
            ? '当前原生库不支持设备公钥校验或所选传输，请更新 DSH-Go'
            : refused
            ? (manual ? '机主未同意连接或申请已过期' : '认证失败，请检查口令或验证码')
            : timedOut
            ? '连接超时，请重新尝试'
            : 'NekoTunnel 连接失败，请检查主机和网络',
        detail: msg,
        retryable: kind == HostLinkErrorKind.tunnelFailed,
      );
      _emit(HostLinkStatus(HostLinkPhase.failed, error: err));
      throw err;
    }
  }

  Future<Map<String, dynamic>> requests(String cmd, {int? id}) async {
    final handle = _handle;
    if (handle == 0 || !_status.isConnected) throw const NekoFfiException('连接已断开');
    final result = await NekoFfi.requests(handle, cmd, id: id);
    if (handle != _handle) throw const NekoFfiException('连接已变更，请重新打开审批列表');
    return result;
  }

  void _onDisconnected(String reason) {
    _teardownSession();
    _emit(
      HostLinkStatus(
        HostLinkPhase.failed,
        error: HostLinkError(HostLinkErrorKind.tunnelFailed, reason, retryable: true),
      ),
    );
  }

  void _teardownSession() {
    _watchdog?.cancel();
    _watchdog = null;
    unawaited(_presence?.cancel());
    _presence = null;
    unawaited(_muxSub?.cancel());
    _muxSub = null;
    final oldClient = _client;
    _client = null;
    final oldHandle = _handle;
    _handle = 0;
    _bridge = null;
    unawaited(_releaseBridge(oldClient, oldHandle));
  }

  // The mux writes its WebSocket close frame over the bridge. Closing the
  // native socket first races that write, particularly on Windows.
  Future<void> _releaseBridge(DshClient? client, int handle) async {
    try {
      if (client != null) await client.close().timeout(const Duration(seconds: 2));
    } on Object {
      // A disconnected peer may never acknowledge the close frame.
    } finally {
      if (handle > 0) NekoFfi.closeBridge(handle);
    }
  }

  @override
  void kick() {
    // A lost bridge may have been disconnected by its owner. A resume event
    // can check an existing session, but only a user action may request a new one.
    if (!_closed && _status.isConnected && _handle > 0 && !NekoFfi.isAlive(_handle)) {
      _onDisconnected('NekoTunnel 会话已断开');
    }
  }

  @override
  void retry() {
    if (_closed) return;
    unawaited(open().then<void>((_) {}, onError: (_) {}));
  }

  // A retry on the active host still has observers after the dialog closes.
  void cancelPending() {
    if (_opening == null || _cancelled) return;
    _cancelled = true;
    if (_connectId case final id? when NekoFfi.isAvailable) NekoFfi.cancelConnect(id);
    _teardownSession();
    _emit(const HostLinkStatus(HostLinkPhase.failed, error: HostLinkError(HostLinkErrorKind.tunnelFailed, '已取消连接')));
  }

  @override
  Future<void> close() async {
    _closed = true;
    cancelPending();
    await _kickSub?.cancel();
    _teardownSession();
    await _statusController.close();
    await _clientController.close();
  }
}
