import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../state/hosts_state.dart';
import 'neko_ffi.dart';

class NekoHostConfig {
  const NekoHostConfig({
    required this.id,
    required this.name,
    required this.peerId,
    required this.server,
    required this.relay,
    required this.serverKey,
    this.api = '',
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
  final bool requireOtp;
  final String route;
  final String service;

  String get connectionKey => '$peerId|$server|$relay|$serverKey|$route|$service|$requireOtp';

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'peerId': peerId,
    'server': server,
    'relay': relay,
    'serverKey': serverKey,
    'api': api,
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
        serverKey is! String) {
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
    String? route,
    String? service,
  }) => NekoHostConfig(
    id: id,
    name: name ?? this.name,
    peerId: peerId ?? this.peerId,
    server: server ?? this.server,
    relay: relay ?? this.relay,
    serverKey: serverKey ?? this.serverKey,
    api: api,
    requireOtp: requireOtp,
    route: route ?? this.route,
    service: service ?? this.service,
  );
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

class NekoHostsNotifier extends Notifier<NekoHostsState> {
  final _temporary = <String, String>{};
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
    // Save the credential before publishing a host that can be opened immediately.
    if (password != null) {
      final store = ref.read(secretStoreProvider);
      _temporary.remove(config.id);
      if (remember && password.isNotEmpty) {
        await store.write(_passwordKey(config.id), password);
      } else {
        if (idx >= 0) await store.delete(_passwordKey(config.id));
        if (password.isNotEmpty) _temporary[config.id] = password;
      }
    }
    await _persist(list);
    state = NekoHostsState(hosts: list, loaded: true);
  }

  Future<void> remove(String id) async {
    await ready;
    _temporary.remove(id);
    await ref.read(activeHostProvider.notifier).forget((host) => host == HostRef.neko(id));
    final list = state.hosts.where((h) => h.id != id).toList();
    state = NekoHostsState(hosts: list, loaded: true);
    await _persist(list);
    final store = ref.read(secretStoreProvider);
    await store.delete(_passwordKey(id));
  }

  Future<String?> loadPassword(String id) async {
    final temporary = _temporary.remove(id);
    if (temporary != null) return temporary;
    final store = ref.read(secretStoreProvider);
    return store.read(_passwordKey(id));
  }
}

final nekoHostsProvider = NotifierProvider<NekoHostsNotifier, NekoHostsState>(NekoHostsNotifier.new);
