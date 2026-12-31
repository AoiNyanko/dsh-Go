import 'dart:async';
import 'dart:math';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/services.dart';

import '../../state/connection_state.dart';
import 'neko_ffi.dart';

typedef NekoData = Map<String, dynamic>;

const nekoDeviceTools = [
  {
    'id': 'android_status',
    'name': 'android_status',
    'description': '读取当前 Android 设备的系统版本、电量和充电状态。',
    'inputSchema': {'type': 'object', 'properties': <String, dynamic>{}, 'additionalProperties': false},
  },
  {
    'id': 'android_timer',
    'name': 'android_timer',
    'description': '请求在手机上打开系统时钟倒计时。每次由机主确认。',
    'inputSchema': {
      'type': 'object',
      'properties': {
        'seconds': {'type': 'integer', 'minimum': 1, 'maximum': 86400},
      },
      'required': ['seconds'],
      'additionalProperties': false,
    },
  },
];

String toolLabel(String id) => switch (id) {
  'android_status' => '读取手机电量和系统版本',
  'android_timer' => '打开系统倒计时',
  _ => id,
};

/// Never attach the launch cookie to a remote carrier, even when a remote
/// link also happens to use a loopback address.
class NekoToolApi {
  NekoToolApi._(this._client, this._uri, this._cookie);
  final HttpClient _client;
  final Uri _uri;
  final String? _cookie;

  static NekoToolApi? local(HostConnection? local) {
    if (local == null || !local.isLocal) return null;
    final carrier = local.client.carrier;
    if (carrier is! DshHttpCarrier) return null;
    final connection = carrier.connection;
    final address = connection.baseUri;
    final cookie = connection.cookie?.header;
    if (cookie == null || address.scheme != 'http' || InternetAddress.tryParse(address.host)?.isLoopback != true) {
      return null;
    }
    return NekoToolApi._(HttpClient()..findProxy = (_) => 'DIRECT', address.resolve('/api/nekotunnel/tools'), cookie);
  }

  factory NekoToolApi.remote(NekoBridgeSession session) =>
      NekoToolApi._(session.makeClient(), session.base.resolve('/api/nekotunnel/lend'), null);

  Future<NekoData> post(NekoData data) async {
    final request = await _client.postUrl(_uri);
    request.followRedirects = false;
    request.headers.contentType = ContentType.json;
    request.headers.set('x-nekotunnel', '1');
    request.headers.set('origin', _uri.origin);
    if (_cookie != null) request.headers.set(HttpHeaders.cookieHeader, _cookie);
    request.add(utf8.encode(jsonEncode(data)));
    final reply = await request.close();
    final body = BytesBuilder(copy: false);
    await for (final chunk in reply) {
      if (body.length + chunk.length > 2097152) throw const FormatException('tool response too large');
      body.add(chunk);
    }
    if (reply.statusCode != 200) throw const FormatException('tool service unavailable');
    final response = jsonDecode(utf8.decode(body.takeBytes()));
    if (response is! NekoData || response['ok'] != true) throw const FormatException('tool request refused');
    return response;
  }

  void close() => _client.close(force: true);
}

Future<Object?> executeNekoTool(String tool, NekoData args, NekoToolApi? local) async {
  const channel = MethodChannel('dsh/app');
  switch (tool) {
    case 'android_status':
      if (args.isNotEmpty) throw const FormatException();
      return channel.invokeMapMethod<String, dynamic>('nekoDeviceStatus');
    case 'android_timer':
      final seconds = args['seconds'];
      if (args.length != 1 || seconds is! int || seconds < 1 || seconds > 86400) throw const FormatException();
      if (await channel.invokeMethod<bool>('nekoOpenTimer', {'seconds': seconds}) != true) {
        throw StateError('timer unavailable');
      }
      return {'opened': true};
    default:
      if (local == null || !tool.startsWith('mcp__')) throw StateError('tool offline');
      final reply = await local
          .post({'action': 'execute', 'id': tool, 'args': args})
          .timeout(const Duration(seconds: 82));
      return reply['value'];
  }
}

/// Owns a single authenticated lending stream. Results are sent once, never
/// retried after a lost acknowledgement. Polls continue while consent is pending.
class NekoLoan {
  NekoLoan({
    required this.session,
    required this.tools,
    required this.send,
    required this.execute,
    required this.confirm,
    this.onStatus,
  });
  final String session;
  final List<NekoData> tools;
  final Future<NekoData> Function(NekoData body) send;
  final Future<Object?> Function(String tool, NekoData args) execute;
  final Future<bool> Function(String sessionId, String tool, NekoData args) confirm;
  final void Function(String)? onStatus;
  final _loan = Random.secure().nextInt(1 << 32).toRadixString(16);
  final _results = <NekoData>[];
  final _seen = <String>{};
  bool _closed = false;
  bool _pending = false;
  bool get closed => _closed;

  Future<void> run() async {
    try {
      while (!_closed) {
        final results = List.of(_results);
        _results.clear();
        final reply = await send({
          'action': 'poll',
          'loan': _loan,
          'name': 'DSH-Go Android',
          'sessions': [session],
          'tools': tools,
          'results': results,
        }).timeout(const Duration(seconds: 20));
        if (_closed) return;
        final offers = reply['offers'];
        if (offers is List) {
          final counts = <String, int>{};
          for (final offer in offers.whereType<Map>()) {
            final label = switch (offer['state']) {
              'ready' => '可用',
              'pending' => '待机主批准',
              'waiting' => '已批准，等待会话',
              _ => '不可用',
            };
            counts.update(label, (n) => n + 1, ifAbsent: () => 1);
          }
          onStatus?.call(counts.entries.map((e) => '${e.value} 项${e.key}').join(' · '));
        } else {
          onStatus?.call('已提供工具，主机未返回授权状态');
        }
        for (final call in (reply['calls'] as List).cast<NekoData>()) {
          final id = call['id'] as String;
          if (!_seen.add(id)) continue;
          unawaited(_dispatch(id, call));
        }
      }
    } finally {
      await close();
    }
  }

  Future<void> _dispatch(String id, NekoData call) async {
    final tool = call['tool'];
    final args = call['args'];
    final source = call['sessionId'];
    if (tool is! String ||
        args is! NekoData ||
        source is! String ||
        source.isEmpty ||
        source.length > 180 ||
        RegExp(r'[\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]').hasMatch(source) ||
        !tools.any((t) => t['id'] == tool)) {
      _results.add({'id': id, 'error': 'not_allowed'});
      return;
    }
    if (_pending) {
      _results.add({'id': id, 'error': 'busy'});
      return;
    }
    _pending = true;
    try {
      // The host owner can extend a loan to other conversations, but those
      // conversations never inherit the lender's automatic read permission.
      if ((source != session || tool != 'android_status') && !await confirm(source, tool, args)) {
        if (!_closed) _results.add({'id': id, 'error': 'declined'});
        return;
      }
      if (_closed) return;
      final value = await execute(tool, args);
      if (!_closed) _results.add({'id': id, 'value': value});
    } on Object {
      if (!_closed) _results.add({'id': id, 'error': 'result_unknown'});
    } finally {
      _pending = false;
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _results.clear();
    try {
      await send({'action': 'close', 'loan': _loan}).timeout(const Duration(seconds: 2));
    } on Object {
      // A broken tunnel cannot acknowledge withdrawal. The Host also times out the lease.
    }
  }
}
