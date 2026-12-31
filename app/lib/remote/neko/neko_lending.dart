import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/services.dart';

import '../../state/connection_state.dart';
import 'neko_loan.dart';

export 'neko_loan.dart';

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
