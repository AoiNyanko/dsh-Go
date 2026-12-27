import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app.dart';
import '../../desktop/ui/desktop_layout_state.dart';
import '../../desktop/ui/window_controls.dart';
import '../../desktop/window.dart';
import '../../state/connection_state.dart';
import '../../state/hosts_state.dart';
import '../../ui/shell/home_shell.dart';
import 'bridge.dart';
import 'mode.dart';

class _RemoteLaunch extends DesktopFirstRunController {
  @override
  bool build() => true;
}

// This window is pinned to the peer the launcher authenticated. Never start
// this computer's engine, restore an unrelated host or sync local API keys.
class _PinnedHost extends ActiveHostController {
  @override
  HostRef build() => ref.read(defaultHostProvider);

  @override
  Future<void> get ready => Future.value();

  @override
  void select(HostRef host) {}
}

ProviderScope nekoDesktop(NekoBridge bridge) {
  final host = HostRef.computer('neko-${bridge.peer}');
  final remote = FutureProvider<HostConnection>((ref) async {
    final client = await bridge.connect();
    if (!ref.mounted) {
      await client.close();
      throw StateError('NekoTunnel window closed');
    }
    ref.onDispose(() => unawaited(client.close()));
    return HostConnection(
      client: client,
      isLocal: false,
      kind: host.kind,
      hostId: host.id,
      name: 'NekoTunnel · ${bridge.peer}',
    );
  });
  return ProviderScope(
    overrides: [
      nekoPeerProvider.overrideWithValue(bridge.peer),
      desktopFirstRunDoneProvider.overrideWith(_RemoteLaunch.new),
      defaultHostProvider.overrideWithValue(host),
      activeHostProvider.overrideWith(_PinnedHost.new),
      hostNameProvider(host).overrideWithValue('NekoTunnel · ${bridge.peer}'),
      activeConnectionProvider.overrideWith((ref) => ref.watch(remote)),
      windowControlsProvider.overrideWithValue(DesktopWindow.instance),
    ],
    child: const DshApp(home: HomeShell()),
  );
}
