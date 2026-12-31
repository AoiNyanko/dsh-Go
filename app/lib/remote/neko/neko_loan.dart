import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

typedef NekoData = Map<String, dynamic>;
const _limit = 2 * 1024 * 1024;

// Each authenticated local socket opens a separate yamux stream on the bridge.
Future<Socket> openLoanSocket(int port, List<int> token) async {
  final socket = await Socket.connect(InternetAddress.loopbackIPv4, port, timeout: const Duration(seconds: 5));
  socket.add(token);
  return socket;
}

Stream<NekoData> _frames(Socket socket) async* {
  final line = BytesBuilder(copy: false);
  await for (final chunk in socket) {
    var start = 0;
    while (start < chunk.length) {
      final end = chunk.indexOf(10, start);
      final part = chunk.sublist(start, end < 0 ? chunk.length : end);
      if (line.length + part.length >= _limit) throw const FormatException();
      line.add(part);
      if (end < 0) break;
      final text = utf8.decode(line.takeBytes());
      if (text.startsWith('HTTP/')) throw UnsupportedError('old host');
      final data = jsonDecode(text);
      if (data is! NekoData) throw const FormatException();
      yield data;
      start = end + 1;
    }
  }
}

class NekoLoan {
  NekoLoan({
    required this.session,
    required this.tools,
    required this.connect,
    required this.execute,
    required this.confirm,
    this.onStatus,
    this.onLog,
    this.dismiss,
    this.isCurrent,
    this.idleTimeout = const Duration(seconds: 35),
    this.retryDelay = const Duration(seconds: 1),
  });
  final String session;
  final List<NekoData> tools;
  final Future<Socket> Function() connect;
  final Future<Object?> Function(String tool, NekoData args) execute;
  final Future<bool> Function(String sessionId, String tool, NekoData args) confirm;
  final void Function(String)? onStatus, onLog;
  final void Function()? dismiss;
  final bool Function()? isCurrent;
  final Duration retryDelay, idleTimeout;
  final _seen = <String>{};
  final _allowed = <String, String>{};
  final _stop = Completer<void>();
  Socket? _socket;
  String? _pending, _pendingTool;
  bool get closed => _stop.isCompleted;
  bool get _active => !closed && (isCurrent?.call() ?? true);

  void _send(Socket socket, NekoData data) {
    final bytes = utf8.encode('${jsonEncode(data)}\n');
    if (bytes.length > _limit) throw const FormatException();
    socket.add(bytes);
  }

  void _cancel() {
    if (_pending == null) return;
    _pending = _pendingTool = null;
    dismiss?.call();
  }

  void _status(List offers) {
    final counts = <String, int>{};
    _allowed.clear();
    for (final offer in offers.cast<NekoData>()) {
      final state = offer['state'];
      // A host may approve a different conversation; that still requires consent here.
      if (state == 'ready' || state == 'blocked' || state == 'waiting') {
        _allowed[offer['id'] as String] = state as String;
      }
      final label = switch (state) {
        'ready' => '可用',
        'pending' => '待机主批准',
        'waiting' => '已批准，等待会话',
        'disabled' => '已停用',
        'removed' => '已撤销',
        'blocked' => '当前会话未授权',
        _ => '不可用',
      };
      counts.update(label, (n) => n + 1, ifAbsent: () => 1);
    }
    if (!_allowed.containsKey(_pendingTool)) _cancel();
    onStatus?.call(counts.entries.map((e) => '${e.value} 项${e.key}').join(' · '));
    if (offers.isNotEmpty && counts['已撤销'] == offers.length) {
      onLog?.call('revoked');
      unawaited(close());
    }
  }

  Future<void> run() async {
    var failures = 0;
    while (_active) {
      Timer? heartbeat;
      Socket? socket;
      var reason = 'eof';
      try {
        final stream = socket = await connect();
        if (!_active) break;
        _socket = stream;
        unawaited(
          stream.done.catchError((Object _) {
            stream.destroy();
          }),
        );
        stream.write('\x00NTL1\n');
        _send(stream, {
          'type': 'offer',
          'name': 'DSH-Go Android',
          'sessions': [session],
          'tools': tools,
        });
        heartbeat = Timer.periodic(const Duration(seconds: 10), (_) {
          if (!_active) {
            stream.destroy();
            return;
          }
          try {
            _send(stream, {'type': 'ping'});
          } on Object {
            stream.destroy();
          }
        });
        await for (final frame in _frames(stream).timeout(
          idleTimeout,
          onTimeout: (_) {
            reason = 'idle_timeout';
            stream.destroy();
          },
        )) {
          if (!_active) {
            break;
          }
          switch (frame['type']) {
            case 'status':
              if (failures > 0) onLog?.call('restored');
              failures = 0;
              _status(frame['offers'] as List);
            case 'call':
              final id = frame['id'] as String;
              if (id.isEmpty || id.length > 128) throw const FormatException();
              if (_seen.length >= 65536) {
                onStatus?.call('本次共享已达调用上限，请重新连接');
                await close();
                break;
              }
              if (_seen.add(id)) unawaited(_dispatch(stream, id, frame));
            case 'cancel':
              if (frame['id'] == _pending) _cancel();
            case 'pong':
              break;
            default:
              throw const FormatException();
          }
        }
      } on UnsupportedError {
        onStatus?.call('请升级主机 NekoTunnel 插件');
        onLog?.call('unsupported_host');
        break;
      } on Object catch (e) {
        reason = e is SocketException ? 'socket ${e.osError?.errorCode}' : e.runtimeType.toString();
      } finally {
        heartbeat?.cancel();
        _socket = null;
        _allowed.clear();
        _cancel();
        socket?.destroy();
      }
      if (!_active) break;
      final delay = retryDelay * (1 << failures.clamp(0, 4));
      failures++;
      onLog?.call('$reason retry=${delay.inMilliseconds}ms');
      onStatus?.call('工具连接中断，正在恢复…');
      await _stop.future.timeout(delay, onTimeout: () {});
    }
    await close();
  }

  Future<void> _dispatch(Socket stream, String id, NekoData call) async {
    final tool = call['tool'], args = call['args'], source = call['sessionId'];
    bool live() => _active && stream == _socket && _pending == id;
    void result(NekoData data) {
      try {
        _send(stream, {'type': 'result', 'id': id, ...data});
      } on Object {
        stream.destroy();
      }
    }

    if (tool is! String ||
        args is! NekoData ||
        source is! String ||
        source.isEmpty ||
        source.length > 180 ||
        RegExp(r'[\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]').hasMatch(source) ||
        !_allowed.containsKey(tool) ||
        (source == session && _allowed[tool] != 'ready') ||
        !tools.any((t) => t['id'] == tool)) {
      result({'error': 'not_allowed'});
      return;
    }
    if (_pending != null) {
      result({'error': 'busy'});
      return;
    }
    _pending = id;
    _pendingTool = tool;
    try {
      if ((source != session || tool != 'android_status') && !await confirm(source, tool, args)) {
        if (live()) result({'error': 'declined'});
        return;
      }
      if (!live()) return;
      final value = await execute(tool, args);
      if (live()) result({'value': value});
    } on Object catch (e) {
      onLog?.call('execution_failed ${e.runtimeType}');
      if (live()) result({'error': 'result_unknown'});
    } finally {
      if (_pending == id) _pending = _pendingTool = null;
    }
  }

  Future<void> close() async {
    if (closed) return;
    _stop.complete();
    _cancel();
    final stream = _socket;
    if (stream == null) return;
    try {
      _send(stream, {'type': 'stop'});
      await stream.flush().timeout(const Duration(seconds: 1));
    } on Object {
      onLog?.call('withdraw_stream_lost');
    } finally {
      stream.destroy();
    }
  }
}
