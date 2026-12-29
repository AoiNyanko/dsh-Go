import 'dart:convert';

import 'neko_server.dart';

/// A public invitation. A scanned device key must be checked by the native
/// handshake before any password or remote capability can be released.
class NekoInvite {
  const NekoInvite({required this.peer, required this.hostKey, required this.server, this.name = ''});

  final String peer;
  final String hostKey;
  final String name;
  final NekoServer server;

  static const prefix = 'nekotunnel://pair?v=1#';
  static const advancedPrefix = 'nekotunnel://pair?v=2#';
  static const maxLength = 16384;
  static bool matches(String text) => text.trimLeft().toLowerCase().startsWith('nekotunnel:');

  String encode() {
    final routing = server.routing;
    final advanced =
        server.protocol != 'auto' ||
        server.ipFamily != 'auto' ||
        routing.mode == 'fixed' ||
        routing.protocol != 'auto' ||
        routing.rules.isNotEmpty;
    final payload = jsonEncode({
      'peer': peer,
      'hostKey': hostKey,
      'server': server.host,
      'relay': routing.mode == 'auto' ? '' : server.relay,
      'key': server.key,
      if (server.api.isNotEmpty) 'api': server.api,
      if (server.wss.isNotEmpty) 'wss': server.wss,
      if (server.protocol != 'auto') 'protocol': server.protocol,
      if (server.ipFamily != 'auto') 'ip_family': server.ipFamily,
      if (advanced) ...routing.toJson(),
      if (name.isNotEmpty) 'name': name,
    });
    return (advanced ? advancedPrefix : prefix) + base64UrlEncode(utf8.encode(payload)).replaceAll('=', '');
  }

  factory NekoInvite.decode(String text) {
    final value = text.trim();
    final advanced = value.startsWith(advancedPrefix);
    if (!advanced && !value.startsWith(prefix)) throw const FormatException('不支持的 NekoTunnel 配对链接');
    const invalid = FormatException('NekoTunnel 配对链接无效');
    final encoded = value.substring((advanced ? advancedPrefix : prefix).length);
    if (value.length > maxLength || !RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(encoded)) throw invalid;
    final Object? data;
    try {
      data = jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(encoded))));
    } on FormatException {
      throw invalid;
    }
    if (data is! Map<String, dynamic>) throw invalid;
    const fields = {'peer', 'hostKey', 'server', 'relay', 'key', 'api', 'wss', 'name'};
    const options = {'protocol', 'ip_family', 'relay_mode', 'relay_protocol'};
    for (final entry in data.entries) {
      if (advanced && entry.key == 'relay_rules' && entry.value is List) continue;
      if (entry.value is! String || !(fields.contains(entry.key) || advanced && options.contains(entry.key))) {
        throw invalid;
      }
    }
    final values = data;
    String field(String key) => (values[key] as String?) ?? '';
    final id = field('peer');
    final pin = field('hostKey');
    if (!RegExp(r'^[a-zA-Z0-9_-]{6,64}$').hasMatch(id) || !NekoServer.validKey(pin)) throw invalid;
    return NekoInvite(
      peer: id,
      hostKey: pin,
      name: field('name').trim(),
      server: NekoServer(
        host: field('server'),
        relay: field('relay'),
        key: field('key'),
        api: field('api'),
        wss: field('wss'),
        protocol: data['protocol'] ?? 'auto',
        ipFamily: data['ip_family'] ?? 'auto',
        routing: NekoRelayPolicy.fromJson(data),
      ),
    );
  }
}
