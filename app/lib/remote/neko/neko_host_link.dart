import 'dart:async';

import 'package:dsh_client/dsh_client.dart';

import '../link_status.dart';
import 'neko_ffi.dart';
import 'neko_host_config.dart';

class NekoHostLink implements HostLink {
  NekoHostLink({required this.config, required this.loadPassword, this.takeOtp, Stream<void>? kicks}) {
    _kickSub = kicks?.listen((_) => kick());
  }

  NekoHostConfig config;
  final Future<String?> Function() loadPassword;
  final String? Function()? takeOtp;

  final _statusController = StreamController<HostLinkStatus>.broadcast();
  final _clientController = StreamController<DshClient>.broadcast();
  StreamSubscription<void>? _kickSub;
  StreamSubscription<DshConnectionState>? _muxSub;
  Timer? _watchdog;

  HostLinkStatus _status = HostLinkStatus.idle;
  DshClient? _client;
  int _handle = 0;
  bool _closed = false;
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

  RelayPath _mapPath(String path) => switch (path) {
    'lan' => RelayPath.lan,
    'quic' || 'quic6' || 'tcp-punch' => RelayPath.p2p,
    'hbbr' => RelayPath.relay,
    _ => RelayPath.direct,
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
    _teardownSession();
    _emit(const HostLinkStatus(HostLinkPhase.connecting, step: HostLinkStep.connect, detail: 'NekoTunnel 正在连接…'));
    try {
      final pw = (await loadPassword()) ?? '';
      if (pw.isEmpty) {
        _emit(const HostLinkStatus(
          HostLinkPhase.connecting,
          step: HostLinkStep.connect,
          detail: '等待机主手动同意…',
        ));
      }
      final otp = config.requireOtp ? takeOtp?.call() : null;
      if (config.requireOtp && otp == null) {
        const error = HostLinkError(HostLinkErrorKind.authFailed, '请从远程主机重新输入动态验证码');
        _emit(const HostLinkStatus(HostLinkPhase.failed, error: error));
        throw error;
      }
      final idPath = await nekoIdentityPath();
      final session = await NekoFfi.connectBridge(
        identityPath: idPath,
        server: config.server,
        relay: config.relay,
        key: config.serverKey,
        peer: config.peerId,
        password: pw,
        otp: otp,
        route: config.route,
        service: config.service,
      );
      if (_closed) {
        NekoFfi.closeBridge(session.handle);
        throw const HostLinkError(HostLinkErrorKind.tunnelFailed, '已取消连接');
      }
      _handle = session.handle;
      _emit(
        HostLinkStatus(
          HostLinkPhase.connecting,
          step: HostLinkStep.tunnel,
          completed: const {HostLinkStep.connect},
          detail: '已建立 ${session.path} 隧道，正在连接 Harness…',
        ),
      );
      final connection = DshConnection(session.base, httpClientFactory: session.makeClient);
      final DshClient client;
      try {
        client = await DshClient.connectCarrier(DshHttpCarrier(connection));
      } catch (_) {
        connection.close(force: true);
        rethrow;
      }
      if (_closed) {
        await client.close();
        _teardownSession();
        throw const HostLinkError(HostLinkErrorKind.tunnelFailed, '已取消连接');
      }
      _client = client;
      _muxSub = client.mux.states.listen((s) {
        if (s == DshConnectionState.closed && !_closed) {
          _onDisconnected('Harness 事件流断开');
        }
      });
      _watchdog = Timer.periodic(const Duration(seconds: 5), (_) {
        if (_handle > 0 && !NekoFfi.isAlive(_handle) && !_closed) {
          _onDisconnected('NekoTunnel 会话已断开');
        }
      });
      _emit(
        HostLinkStatus(
          HostLinkPhase.connected,
          completed: const {HostLinkStep.connect, HostLinkStep.tunnel},
          path: _mapPath(session.path),
          detail: 'NekoTunnel (${session.path})',
        ),
      );
      _clientController.add(client);
      return client;
    } on HostLinkError {
      _teardownSession();
      rethrow;
    } on Object catch (e) {
      _teardownSession();
      final msg = e.toString();
      final kind = msg.contains('refused') || msg.contains('password') || msg.contains('denied')
          ? HostLinkErrorKind.authFailed
          : HostLinkErrorKind.tunnelFailed;
      final err = HostLinkError(
        kind,
        'NekoTunnel 连接失败',
        detail: msg,
        retryable: kind == HostLinkErrorKind.tunnelFailed,
      );
      _emit(HostLinkStatus(HostLinkPhase.failed, error: err));
      throw err;
    }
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
    unawaited(_muxSub?.cancel());
    _muxSub = null;
    final oldClient = _client;
    _client = null;
    if (oldClient != null) unawaited(oldClient.close());
    final oldHandle = _handle;
    _handle = 0;
    if (oldHandle > 0) NekoFfi.closeBridge(oldHandle);
  }

  @override
  void kick() {
    if (_closed) return;
    if (_status.phase == HostLinkPhase.failed && _status.error?.kind != HostLinkErrorKind.authFailed) {
      unawaited(open().then<void>((_) {}, onError: (_) {}));
    }
  }

  @override
  void retry() {
    if (_closed) return;
    unawaited(open().then<void>((_) {}, onError: (_) {}));
  }

  @override
  Future<void> close() async {
    _closed = true;
    await _kickSub?.cancel();
    _teardownSession();
    await _statusController.close();
    await _clientController.close();
  }
}
