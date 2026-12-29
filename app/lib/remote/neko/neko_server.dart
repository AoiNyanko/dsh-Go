import 'dart:convert';
import 'dart:io';

bool _validSocketUrl(String value, String protocol, {bool root = false}) {
  if (!value.startsWith('$protocol://') || value.contains(RegExp(r'[\s\\@?#\x00-\x1f\x7f]'))) return false;
  // Dart's default port for ws(s) is 0, so parsing it directly would discard
  // an explicit :0. HTTP(S) has the same authority syntax and ports as WS(S).
  final u = Uri.tryParse(value.replaceFirst('ws', 'http'));
  return u != null &&
      u.host.isNotEmpty &&
      u.port > 0 &&
      u.port <= 65535 &&
      (!root || !value.substring(6).replaceFirst(RegExp(r'/+$'), '').contains('/'));
}

/// Match the HBBS relay address, independently of its WebSocket URL.
class NekoRelayRule {
  NekoRelayRule._(this.relay, this.protocol, this.url);
  final String relay, protocol, url;

  factory NekoRelayRule({required String relay, required String protocol, String url = ''}) {
    final node = NekoServer._endpoint(relay, 21117).toLowerCase();
    if (!const ['tcp', 'ws', 'wss'].contains(protocol)) {
      throw const FormatException('不支持的节点协议');
    }
    url = url.trim();
    if (url.isEmpty && protocol == 'ws' && int.parse(node.split(':').last) > 65533) {
      throw const FormatException('此节点端口加 2 后超出范围，请自定义 WebSocket 地址');
    }
    if (url.isNotEmpty) {
      if (utf8.encode(url).length > 512 || protocol == 'tcp' || !_validSocketUrl(url, protocol)) {
        throw const FormatException('请填写与协议匹配的 WebSocket 地址，不含账户、查询或片段');
      }
    }
    return NekoRelayRule._(node, protocol, url);
  }

  factory NekoRelayRule.fromJson(Object? value) {
    if (value is! Map ||
        value['relay'] is! String ||
        value['protocol'] is! String ||
        value.entries.any((e) => !const {'relay', 'protocol', 'url'}.contains(e.key) || e.value is! String)) {
      throw const FormatException('中继节点规则格式错误');
    }
    return NekoRelayRule(relay: value['relay'], protocol: value['protocol'], url: value['url'] ?? '');
  }

  Map<String, String> toJson() => {'relay': relay, 'protocol': protocol, if (url.isNotEmpty) 'url': url};
}

/// A missing mode with a populated relay is a saved single-gateway profile.
/// The stored host:port alone cannot tell us whether the user pinned it.
class NekoRelayPolicy {
  static const maxRules = 64;
  const NekoRelayPolicy._(this.mode, this.protocol, this.rules);
  const NekoRelayPolicy.legacy() : this._('', 'auto', const []);
  final String mode, protocol;
  final List<NekoRelayRule> rules;

  factory NekoRelayPolicy({String mode = '', String protocol = 'auto', List<NekoRelayRule> rules = const []}) {
    if (!const ['', 'auto', 'fixed'].contains(mode) || !const ['auto', 'tcp', 'ws', 'wss'].contains(protocol)) {
      throw const FormatException('中继模式或协议无效');
    }
    if (rules.length > maxRules) throw const FormatException('最多允许 $maxRules 条中继规则');
    if (rules.map((r) => r.relay).toSet().length != rules.length) {
      throw const FormatException('同一中继节点只能设置一条规则');
    }
    return NekoRelayPolicy._(mode, protocol, List.unmodifiable(rules));
  }

  factory NekoRelayPolicy.fromJson(Map map) {
    final mode = map['relay_mode'] ?? '';
    final protocol = map['relay_protocol'] ?? 'auto';
    final rules = map['relay_rules'] ?? const [];
    if (mode is! String || protocol is! String || rules is! List) {
      throw const FormatException('中继设置格式错误');
    }
    return NekoRelayPolicy(mode: mode, protocol: protocol, rules: rules.map(NekoRelayRule.fromJson).toList());
  }

  bool get requiresRules => mode.isNotEmpty || protocol != 'auto' || rules.isNotEmpty;
  Map<String, dynamic> toJson() => {
    if (mode.isNotEmpty) 'relay_mode': mode,
    if (protocol != 'auto') 'relay_protocol': protocol,
    if (rules.isNotEmpty) 'relay_rules': rules.map((r) => r.toJson()).toList(),
  };
}

/// RustDesk Flutter ServerConfig. Never includes a device password or local key.
class NekoServer {
  NekoServer._(this.host, this.relay, this.api, this.key, this.wss, this.ipFamily, this.protocol, this.routing);
  final String host, relay, api, key, wss, ipFamily, protocol;
  final NekoRelayPolicy routing;

  factory NekoServer({
    required String host,
    required String relay,
    required String key,
    String api = '',
    String wss = '',
    String ipFamily = 'auto',
    String protocol = 'auto',
    NekoRelayPolicy routing = const NekoRelayPolicy.legacy(),
  }) {
    final id = _endpoint(host, 21116);
    final split = id.lastIndexOf(':');
    if (relay.trim().isEmpty) {
      if (routing.mode == 'fixed') throw const FormatException('请填写指定的中继服务器');
      routing = NekoRelayPolicy(mode: 'auto', protocol: routing.protocol, rules: routing.rules);
    }
    final relayAddress = routing.mode == 'auto'
        ? _endpoint(id.substring(0, split), int.parse(id.substring(split + 1)) + 1)
        : _endpoint(relay, 21117);
    if (!validKey(key.trim())) {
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
    wss = wss.trim();
    if (wss.isNotEmpty && !_validSocketUrl(wss, 'wss', root: true)) {
      throw const FormatException('请填写 wss://网关地址，可含端口，不含路径');
    }
    if (!families.contains(ipFamily) || !protocols.contains(protocol)) {
      throw const FormatException('不支持的网络设置');
    }
    if (protocol == 'wss' && wss.isEmpty) throw const FormatException('请填写 WSS 网关地址');
    return NekoServer._(id, relayAddress, api, key.trim(), wss, ipFamily, protocol, routing);
  }

  static const families = ['auto', 'ipv4', 'ipv6'];
  static const protocols = ['auto', 'quic', 'kcp', 'webrtc', 'tcp', 'wss'];
  static bool validKey(String key) =>
      RegExp(r'^[a-zA-Z0-9+/]{43}=$').hasMatch(key) && base64Encode(base64Decode(key)) == key;

  static String _endpoint(String address, int port) {
    if (address.length > 300) throw const FormatException('服务器地址过长');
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
    final json = value.startsWith('{')
        ? value
        : utf8.decode(base64Decode(base64.normalize(value.split('').reversed.join())));
    final map = jsonDecode(json);
    if (map is! Map) throw const FormatException('配置格式错误');
    String field(String name) {
      final item = map[name] ?? '';
      if (item is! String) throw const FormatException('配置字段错误');
      return item;
    }

    return NekoServer(
      host: field('host'),
      relay: field('relay'),
      api: field('api'),
      key: field('key'),
      wss: field('wss'),
      ipFamily: map.containsKey('ip_family') ? field('ip_family') : 'auto',
      protocol: map.containsKey('protocol') ? field('protocol') : 'auto',
      routing: NekoRelayPolicy.fromJson(map),
    );
  }

  Map<String, dynamic> get transport => {'ip_family': ipFamily, 'protocol': protocol, 'wss': wss, ...routing.toJson()};

  String encode() {
    final json = jsonEncode({
      'host': host,
      'relay': relay,
      'api': api,
      'key': key,
      if (wss.isNotEmpty) 'wss': wss,
      if (ipFamily != 'auto') 'ip_family': ipFamily,
      if (protocol != 'auto') 'protocol': protocol,
      ...routing.toJson(),
    });
    return base64UrlEncode(utf8.encode(json)).split('').reversed.join();
  }
}
