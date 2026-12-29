import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../state/hosts_state.dart';
import 'neko_ffi.dart';
import 'neko_server.dart';

class NekoHostConfig {
  const NekoHostConfig({
    required this.id,
    required this.name,
    required this.peerId,
    required this.server,
    required this.relay,
    required this.serverKey,
    this.api = '',
    this.hostKey = '',
    this.wss = '',
    this.ipFamily = 'auto',
    this.protocol = 'auto',
    this.routing = const NekoRelayPolicy.legacy(),
    this.lend = const [],
    this.requireOtp = false,
    this.route = 'auto',
    this.service = 'harness',
  });

  final String id;
  final String name;
  final String peerId;
  final String server;
  final String relay;
  final String serverKey;
  final String api;
  final String hostKey;
  final String wss;
  final String ipFamily;
  final String protocol;
  final NekoRelayPolicy routing;
  // Local references only. The provider owns credentials and enforces each invocation.
  final List<String> lend;
  final bool requireOtp;
  final String route;
  final String service;

  String get connectionKey {
    final base = '$peerId|$server|$relay|$serverKey|$route|$service|$requireOtp|$wss|$ipFamily|$protocol';
    return routing.requiresRules ? '$base|${jsonEncode(routing)}' : base;
  }

  NekoServer get serverConfig => NekoServer(
    host: server,
    relay: relay,
    key: serverKey,
    api: api,
    wss: wss,
    ipFamily: ipFamily,
    protocol: protocol,
    routing: routing,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'peerId': peerId,
    'server': server,
    'relay': relay,
    'serverKey': serverKey,
    'api': api,
    if (hostKey.isNotEmpty) 'hostKey': hostKey,
    if (wss.isNotEmpty) 'wss': wss,
    if (ipFamily != 'auto') 'ip_family': ipFamily,
    if (protocol != 'auto') 'protocol': protocol,
    ...routing.toJson(),
    if (lend.isNotEmpty) 'lend': lend,
    'requireOtp': requireOtp,
    'route': route,
    'service': service,
  };

  static NekoHostConfig? fromJson(Map<String, dynamic> m) {
    final id = m['id'];
    final name = m['name'];
    final peerId = m['peerId'];
    final server = m['server'];
    final relay = m['relay'];
    final serverKey = m['serverKey'];
    if (id is! String ||
        name is! String ||
        peerId is! String ||
        server is! String ||
        relay is! String ||
        serverKey is! String ||
        (m['hostKey'] != null && (m['hostKey'] is! String || !NekoServer.validKey(m['hostKey'] as String))) ||
        (m['ip_family'] != null && !NekoServer.families.contains(m['ip_family'])) ||
        (m['protocol'] != null && !NekoServer.protocols.contains(m['protocol']))) {
      return null;
    }
    final NekoRelayPolicy routing;
    try {
      routing = NekoRelayPolicy.fromJson(m);
      if (routing.mode == 'fixed' && relay.isEmpty) return null;
    } on FormatException {
      return null;
    }
    return NekoHostConfig(
      id: id,
      name: name,
      peerId: peerId,
      server: server,
      relay: relay,
      serverKey: serverKey,
      requireOtp: m['requireOtp'] == true,
      api: (m['api'] as String?) ?? '',
      hostKey: (m['hostKey'] as String?) ?? '',
      wss: (m['wss'] as String?) ?? '',
      ipFamily: (m['ip_family'] as String?) ?? 'auto',
      protocol: (m['protocol'] as String?) ?? 'auto',
      routing: routing,
      lend: (m['lend'] as List?)?.whereType<String>().toList(growable: false) ?? const [],
      route: (m['route'] as String?) ?? 'auto',
      service: (m['service'] as String?) ?? 'harness',
    );
  }

  NekoHostConfig copyWith({
    String? name,
    String? peerId,
    String? server,
    String? relay,
    String? serverKey,
    String? hostKey,
    List<String>? lend,
    String? route,
    String? service,
  }) {
    final replaced =
        (peerId != null && peerId != this.peerId) ||
        (server != null && server != this.server) ||
        (serverKey != null && serverKey != this.serverKey);
    final newPin = hostKey ?? (replaced ? '' : this.hostKey);
    final changedDevice = replaced || this.hostKey.isNotEmpty && newPin != this.hostKey;
    return NekoHostConfig(
      id: id,
      name: name ?? this.name,
      peerId: peerId ?? this.peerId,
      server: server ?? this.server,
      relay: relay ?? this.relay,
      serverKey: serverKey ?? this.serverKey,
      api: api,
      hostKey: newPin,
      wss: wss,
      ipFamily: ipFamily,
      protocol: protocol,
      routing: routing,
      lend: changedDevice ? const [] : lend ?? this.lend,
      requireOtp: requireOtp,
      route: route ?? this.route,
      service: service ?? this.service,
    );
  }
}

class NekoHostsState {
  const NekoHostsState({this.hosts = const [], this.loaded = false});
  final List<NekoHostConfig> hosts;
  final bool loaded;

  NekoHostConfig? byId(String id) {
    for (final h in hosts) {
      if (h.id == id) return h;
    }
    return null;
  }
}

const _kNekoHostsPrefsKey = 'neko_tunnel_hosts_v1';
String _passwordKey(String hostId) => 'neko_tunnel_pw_$hostId';

Future<String> nekoIdentityPath() async {
  final dir = await getApplicationSupportDirectory();
  return '${dir.path}${Platform.pathSeparator}nekotunnel-client.json';
}

final nekoIdentityProvider = FutureProvider<NekoIdentity?>((ref) async {
  if (!NekoFfi.isAvailable) return null;
  final path = await nekoIdentityPath();
  return NekoFfi.ensureIdentity(path);
});

class NekoLogin {
  const NekoLogin(this.password, this._finish);
  final String? password;
  final Future<void> Function(bool) _finish;

  Future<void> accepted() => _finish(true);

  Future<void> failed(Object error) async {
    if (error is NekoFfiException && error.code == 'password_rejected') {
      await _finish(false);
    }
  }
}

class NekoHostsNotifier extends Notifier<NekoHostsState> {
  final _candidates = <String, ({String password, bool remember})>{};
  final _attempts = <String, Object>{};
  // One login only. No OTP is written to preferences or to the password store.
  final _codes = <String, (String, DateTime)>{};
  void supplyOtp(NekoHostConfig config, String code) {
    _codes[config.connectionKey] = (code, DateTime.now());
  }

  String? takeOtp(NekoHostConfig config) {
    final entry = _codes.remove(config.connectionKey);
    if (entry == null || DateTime.now().difference(entry.$2).inSeconds >= 30) return null;
    return entry.$1;
  }

  final Completer<void> _ready = Completer<void>();
  Future<void> get ready => _ready.future;

  @override
  NekoHostsState build() {
    unawaited(_load());
    return const NekoHostsState();
  }

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_kNekoHostsPrefsKey);
      final list = <NekoHostConfig>[];
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          for (final item in decoded) {
            if (item is Map<String, dynamic>) {
              final cfg = NekoHostConfig.fromJson(item);
              if (cfg != null) list.add(cfg);
            }
          }
        }
      }
      state = NekoHostsState(hosts: list, loaded: true);
    } catch (_) {
      state = const NekoHostsState(hosts: [], loaded: true);
    } finally {
      if (!_ready.isCompleted) _ready.complete();
    }
  }

  Future<void> _persist(List<NekoHostConfig> hosts) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kNekoHostsPrefsKey, jsonEncode(hosts.map((h) => h.toJson()).toList()));
  }

  Future<void> save(NekoHostConfig config, {String? password, bool remember = false}) async {
    await ready;
    final list = [...state.hosts];
    final idx = list.indexWhere((h) => h.id == config.id);
    if (idx >= 0) {
      list[idx] = config;
    } else {
      list.add(config);
    }
    // Keep the last working secret until a replacement is authenticated.
    if (password != null) {
      _attempts.remove(config.id);
      _candidates.remove(config.id);
      if (password.isEmpty) {
        if (idx >= 0) await ref.read(secretStoreProvider).delete(_passwordKey(config.id));
      } else {
        _candidates[config.id] = (password: password, remember: remember);
      }
    }
    await _persist(list);
    state = NekoHostsState(hosts: list, loaded: true);
  }

  Future<void> remove(String id) async {
    await ready;
    _candidates.remove(id);
    _attempts.remove(id);
    await ref.read(activeHostProvider.notifier).forget((host) => host == HostRef.neko(id));
    final list = state.hosts.where((h) => h.id != id).toList();
    state = NekoHostsState(hosts: list, loaded: true);
    await _persist(list);
    final store = ref.read(secretStoreProvider);
    await store.delete(_passwordKey(id));
  }

  Future<NekoLogin> beginLogin(String id) async {
    final attempt = _attempts[id] = Object();
    final store = ref.read(secretStoreProvider);
    final key = _passwordKey(id);
    final candidate = _candidates[id];
    if (candidate != null && !candidate.remember) _candidates.remove(id);
    final password = candidate?.password ?? await store.read(key);
    return NekoLogin(password, (accepted) async {
      if (_attempts[id] != attempt) return;
      _attempts.remove(id);
      if (candidate != null) {
        _candidates.remove(id);
        if (accepted && candidate.remember) await store.write(key, candidate.password);
      } else if (!accepted && password != null) {
        await store.delete(key);
      }
    });
  }
}

final nekoHostsProvider = NotifierProvider<NekoHostsNotifier, NekoHostsState>(NekoHostsNotifier.new);
