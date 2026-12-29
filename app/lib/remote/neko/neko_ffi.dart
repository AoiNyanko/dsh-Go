import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';

import 'neko_server.dart';

typedef _EnsureIdNative = Pointer<Utf8> Function(Pointer<Utf8>);
typedef _EnsureIdDart = Pointer<Utf8> Function(Pointer<Utf8>);

typedef _ConnectNative = Pointer<Utf8> Function(Pointer<Utf8>);
typedef _ConnectDart = Pointer<Utf8> Function(Pointer<Utf8>);

typedef _AliveNative = Int32 Function(Uint64);
typedef _AliveDart = int Function(int);

typedef _CloseNative = Void Function(Uint64);
typedef _CloseDart = void Function(int);

typedef _RequestsNative = Pointer<Utf8> Function(Uint64, Pointer<Utf8>);
typedef _RequestsDart = Pointer<Utf8> Function(int, Pointer<Utf8>);

typedef _FreeNative = Void Function(Pointer<Utf8>);
typedef _FreeDart = void Function(Pointer<Utf8>);

class NekoIdentity {
  const NekoIdentity({required this.id, required this.publicKey});
  final String id;
  final String publicKey;
}

class NekoBridgeSession {
  const NekoBridgeSession({
    required this.handle,
    required this.port,
    required this.token,
    required this.path,
    this.hostKey = '',
    this.ipFamily = '',
    this.relayServer = '',
  });
  final int handle;
  final int port;
  final List<int> token;
  final String path;
  final String ipFamily;
  final String relayServer;
  String get pathLabel => switch (ipFamily) {
    'ipv4' => '$path · IPv4',
    'ipv6' => '$path · IPv6',
    _ => path,
  };
  final String hostKey;
  Uri get base => Uri.parse('http://127.0.0.1:$port');

  // Authenticate each local socket before HTTP or WebSocket bytes. The
  // capability stays out of URLs, application headers and the remote Harness.
  HttpClient makeClient() {
    final http = HttpClient();
    http.findProxy = (_) => 'DIRECT';
    http.connectionFactory = (uri, proxyHost, proxyPort) async {
      if (uri.host != base.host || uri.port != port || proxyHost != null) {
        throw const SocketException('Unexpected NekoTunnel endpoint');
      }
      final task = await Socket.startConnect(InternetAddress.loopbackIPv4, port);
      return ConnectionTask.fromSocket(
        task.socket.then((socket) {
          socket.add(token);
          return socket;
        }),
        task.cancel,
      );
    };
    return http;
  }
}

class NekoFfiException implements Exception {
  const NekoFfiException(this.message, {this.code});
  final String? code;
  final String message;
  @override
  String toString() => message;
}

DynamicLibrary _openNekoLibrary() {
  if (Platform.isWindows) {
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    final candidates = ['$exeDir${Platform.pathSeparator}nekotunnel.dll', 'nekotunnel.dll'];
    for (final c in candidates) {
      if (File(c).existsSync()) return DynamicLibrary.open(c);
    }
    return DynamicLibrary.open('nekotunnel.dll');
  }
  if (Platform.isAndroid || Platform.isLinux) {
    return DynamicLibrary.open('libnekotunnel.so');
  }
  if (Platform.isMacOS) {
    return DynamicLibrary.open('libnekotunnel.dylib');
  }
  if (Platform.isIOS) {
    return DynamicLibrary.process();
  }
  throw UnsupportedError('NekoTunnel FFI is not supported on ${Platform.operatingSystem}');
}

class _NekoBindings {
  _NekoBindings(DynamicLibrary lib)
    : _lib = lib,
      ensureIdentity = lib.lookupFunction<_EnsureIdNative, _EnsureIdDart>('neko_ensure_identity'),
      connectBridge = lib.lookupFunction<_ConnectNative, _ConnectDart>('neko_connect_bridge'),
      bridgeAlive = lib.lookupFunction<_AliveNative, _AliveDart>('neko_bridge_alive'),
      bridgeClose = lib.lookupFunction<_CloseNative, _CloseDart>('neko_bridge_close'),
      stringFree = lib.lookupFunction<_FreeNative, _FreeDart>('neko_string_free');

  final _EnsureIdDart ensureIdentity;
  final _ConnectDart connectBridge;
  final _AliveDart bridgeAlive;
  final _CloseDart bridgeClose;
  final _FreeDart stringFree;
  final DynamicLibrary _lib;
  late final cancel = _lib.providesSymbol('neko_cancel_connect')
      ? _lib.lookupFunction<_CloseNative, _CloseDart>('neko_cancel_connect')
      : null;
  late final requests = _lib.providesSymbol('neko_bridge_requests')
      ? _lib.lookupFunction<_RequestsNative, _RequestsDart>('neko_bridge_requests')
      : null;

  static _NekoBindings? _cached;
  static _NekoBindings get instance => _cached ??= _NekoBindings(_openNekoLibrary());
}

String _takeJson(_NekoBindings b, Pointer<Utf8> ptr) {
  try {
    return ptr.toDartString();
  } finally {
    b.stringFree(ptr);
  }
}

/// Static wrapper around `nekotunnel`'s C-ABI. Blocking network handshakes run
/// inside a background [Isolate] so Flutter UI frames stay smooth.
class NekoFfi {
  /// Trusted local owner commands, separate from the connected-device protocol.
  static Future<Map<String, dynamic>> host(Map<String, Object?> command) {
    final input = jsonEncode(command);
    return Isolate.run(() {
      final bindings = _NekoBindings.instance;
      final call = bindings._lib.lookupFunction<_ConnectNative, _ConnectDart>('neko_host_command');
      final p = input.toNativeUtf8();
      try {
        final reply = jsonDecode(_takeJson(bindings, call(p))) as Map<String, dynamic>;
        if (reply['ok'] != true) {
          throw NekoFfiException(reply['error'] as String? ?? '共享不可用', code: reply['code'] as String?);
        }
        return reply;
      } finally {
        calloc.free(p);
      }
    });
  }

  static bool get isAvailable {
    try {
      _NekoBindings.instance;
      return true;
    } catch (_) {
      return false;
    }
  }

  static Future<NekoIdentity> ensureIdentity(String identityPath) {
    return Isolate.run(() {
      final b = _NekoBindings.instance;
      final p = identityPath.toNativeUtf8();
      try {
        final raw = _takeJson(b, b.ensureIdentity(p));
        final map = jsonDecode(raw) as Map<String, dynamic>;
        if (map['ok'] != true) {
          throw NekoFfiException((map['error'] as String?) ?? 'failed to initialize NekoTunnel identity');
        }
        return NekoIdentity(id: map['id'] as String, publicKey: map['public'] as String);
      } finally {
        calloc.free(p);
      }
    });
  }

  static Future<NekoBridgeSession> connectBridge({
    required String identityPath,
    required String server,
    required String relay,
    required String key,
    required String peer,
    required String password,
    int? connectId,
    String? otp,
    String route = 'auto',
    String service = 'harness',
    String hostKey = '',
    String ipFamily = 'auto',
    String protocol = 'auto',
    String wss = '',
    NekoRelayPolicy routing = const NekoRelayPolicy.legacy(),
    bool Function()? cancelled,
  }) async {
    // Legacy libraries silently ignore unknown JSON fields. Never send a
    // password or OTP through one when pinning or a specific route is required.
    if (hostKey.isNotEmpty || ipFamily != 'auto' || protocol != 'auto' || wss.isNotEmpty || routing.requiresRules) {
      try {
        final caps = await host({'action': 'capabilities'});
        if (caps['pin'] != true ||
            !(caps['protocols'] as List).contains(protocol) ||
            (routing.requiresRules && caps['relay_rules'] != true)) {
          throw const NekoFfiException('unsupported');
        }
      } on Object {
        throw const NekoFfiException('upgrade_required', code: 'upgrade_required');
      }
    }
    if (cancelled?.call() == true) throw const NekoFfiException('已取消连接', code: 'cancelled');
    final payload = jsonEncode({
      'identity_path': identityPath,
      'connect_id': ?connectId,
      'server': server,
      'relay': relay,
      'key': key,
      'peer': peer,
      if (hostKey.isNotEmpty) 'hostKey': hostKey,
      'ip_family': ipFamily,
      'protocol': protocol,
      'wss': wss,
      ...routing.toJson(),
      'password': password,
      if (otp != null && otp.isNotEmpty) 'otp': otp,
      'route': route,
      'service': service,
    });
    return Isolate.run(() {
      final b = _NekoBindings.instance;
      final p = payload.toNativeUtf8();
      try {
        final raw = _takeJson(b, b.connectBridge(p));
        final map = jsonDecode(raw) as Map<String, dynamic>;
        if (map['ok'] != true) {
          throw NekoFfiException(
            (map['error'] as String?) ?? 'NekoTunnel connection failed',
            code: map['code'] as String?,
          );
        }
        final token = map['token'];
        if (hostKey.isNotEmpty && map['hostKey'] != hostKey) {
          b.bridgeClose((map['handle'] as num).toInt());
          throw const NekoFfiException('host key changed', code: 'host_key_mismatch');
        }
        if (token is! String || !RegExp(r'^[0-9a-f]{64}$').hasMatch(token)) {
          b.bridgeClose((map['handle'] as num).toInt());
          throw const NekoFfiException('请更新配套 NekoTunnel 动态库');
        }
        return NekoBridgeSession(
          token: [for (var i = 0; i < 64; i += 2) int.parse(token.substring(i, i + 2), radix: 16)],
          handle: (map['handle'] as num).toInt(),
          port: (map['port'] as num).toInt(),
          path: (map['path'] as String?) ?? 'auto',
          ipFamily: (map['ipFamily'] as String?) ?? '',
          relayServer: (map['relay_server'] as String?) ?? '',
          hostKey: (map['hostKey'] as String?) ?? '',
        );
      } finally {
        calloc.free(p);
      }
    });
  }

  static void cancelConnect(int connectId) => _NekoBindings.instance.cancel?.call(connectId);

  static Future<Map<String, dynamic>> requests(int handle, String cmd, {int? id}) {
    final payload = jsonEncode({'cmd': cmd, 'id': ?id});
    return Isolate.run(() {
      final bindings = _NekoBindings.instance;
      final call = bindings.requests;
      if (call == null) throw const NekoFfiException('请更新配套 NekoTunnel 动态库');
      final p = payload.toNativeUtf8();
      try {
        return jsonDecode(_takeJson(bindings, call(handle, p))) as Map<String, dynamic>;
      } finally {
        calloc.free(p);
      }
    });
  }

  static bool isAlive(int handle) {
    if (handle <= 0) return false;
    try {
      return _NekoBindings.instance.bridgeAlive(handle) == 1;
    } catch (_) {
      return false;
    }
  }

  static void closeBridge(int handle) {
    if (handle <= 0) return;
    try {
      _NekoBindings.instance.bridgeClose(handle);
    } catch (_) {}
  }
}
