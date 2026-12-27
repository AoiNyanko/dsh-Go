// Local only. No device identity, remote connection or model is required.
import 'dart:convert';
import 'dart:io';

import 'package:dsh_app/remote/neko/neko_ffi.dart';
import 'package:dsh_app/remote/neko/neko_server.dart';
import 'package:dsh_client/dsh_client.dart';

Future<void> main() async {
  final key = base64Encode(List.filled(32, 5));
  final settings = NekoServer.decode(
    jsonEncode({'host': '[2001:db8::5]:24116', 'api': 'https://api.example.org', 'key': key}),
  );
  final text = settings.encode();
  final parsed = NekoServer.decode('config=$text');
  if (parsed.relay != '[2001:db8::5]:24117' || parsed.key != key || parsed.api != 'https://api.example.org')
    throw StateError('server settings');
  final token = List.generate(32, (i) => i);
  final listener = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final session = NekoBridgeSession(handle: 0, port: listener.port, token: token, path: 'quic6');
  final client = DshConnection(session.base, httpClientFactory: session.makeClient);
  final seen = <String>[];
  final sub = listener.listen((socket) async {
    final request = <int>[];
    await for (final bytes in socket) {
      request.addAll(bytes);
      if (request.length < 32) continue;
      final headers = latin1.decode(request.skip(32).toList());
      if (!headers.contains('\r\n\r\n')) continue;
      for (int i = 0; i < 32; i++) {
        if (request[i] != token[i]) throw StateError('invalid local preface');
      }
      seen.add(headers.split(' ')[1]);
      final status = headers.startsWith('GET /ws ') ? '401 Unauthorized' : '200 OK';
      socket.write('HTTP/1.1 $status\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok');
      await socket.flush();
      await socket.close();
      return;
    }
  });
  try {
    await client.get('/rpc');
    await client.getBounded('/attachment', maxBytes: 8);
    try {
      await client.connectWebSocket('/ws');
      throw StateError('accepted refused websocket');
    } on DshHttpException catch (e) {
      if (e.statusCode != 401) rethrow;
    }
    if (seen.join(',') != '/rpc,/attachment,/ws') throw StateError('missing request');
    stdout.writeln('PASS RustDesk config, local socket authentication, HTTP, attachments and WebSocket handshake');
  } finally {
    client.close(force: true);
    await sub.cancel();
    await listener.close();
  }
}
