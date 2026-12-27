import 'dart:convert';
import 'dart:io';

/// RustDesk Flutter ServerConfig. Never includes a device password or local key.
class NekoServer {
  NekoServer._(this.host, this.relay, this.api, this.key);
  final String host, relay, api, key;

  factory NekoServer({required String host, required String relay, required String key, String api = ''}) {
    final id = _endpoint(host, 21116);
    final split = id.lastIndexOf(':');
    final relayAddress = relay.trim().isEmpty
        ? _endpoint(id.substring(0, split), int.parse(id.substring(split + 1)) + 1)
        : _endpoint(relay, 21117);
    if (!RegExp(r'^[a-zA-Z0-9+/]{43}=$').hasMatch(key.trim()) || base64Encode(base64Decode(key.trim())) != key.trim()) {
      throw const FormatException('请核对 hbbs 服务器公钥');
    }
    api = api.trim();
    if (api.isNotEmpty) {
      final u = Uri.tryParse(api);
      if (u == null ||
          !['http', 'https'].contains(u.scheme) ||
          u.host.isEmpty ||
          u.userInfo.isNotEmpty ||
          u.hasQuery ||
          u.hasFragment ||
          api.contains(RegExp(r'[\s\\@]'))) {
        throw const FormatException('请核对 API 地址');
      }
    }
    return NekoServer._(id, relayAddress, api, key.trim());
  }

  static String _endpoint(String address, int port) {
    final raw = address.trim();
    final ip = InternetAddress.tryParse(raw);
    if (ip?.type == InternetAddressType.IPv6 && port > 0 && port <= 65535) return '[$raw]:$port';
    final m = RegExp(r'^([A-Za-z0-9.-]+|\[[0-9a-fA-F:.]+\])(?::([0-9]{1,5}))?$').firstMatch(raw);
    if (m == null) throw const FormatException('请核对服务器地址');
    final h = m[1]!;
    if (h.startsWith('[') && InternetAddress.tryParse(h.substring(1, h.length - 1))?.type != InternetAddressType.IPv6) {
      throw const FormatException('请核对 IPv6 地址');
    }
    if (m[2] != null) port = int.parse(m[2]!);
    if (port < 1 || port > 65535) throw const FormatException('请核对端口');
    return '$h:$port';
  }

  factory NekoServer.decode(String input) {
    final value = input.trim().replaceFirst(RegExp('^config='), '').trim();
    final json = value.startsWith('{') ? value : utf8.decode(base64Decode(value.split('').reversed.join()));
    final map = jsonDecode(json);
    if (map is! Map) throw const FormatException('配置格式错误');
    String field(String name) {
      final item = map[name] ?? '';
      if (item is! String) throw const FormatException('配置字段错误');
      return item;
    }

    return NekoServer(host: field('host'), relay: field('relay'), api: field('api'), key: field('key'));
  }

  String encode() {
    final json = jsonEncode({'host': host, 'relay': relay, 'api': api, 'key': key});
    return base64UrlEncode(utf8.encode(json)).split('').reversed.join();
  }
}
