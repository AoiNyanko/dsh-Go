// Opt in with flutter test --no-pub test/remote/neko_live.dart.
// The lab Host, server config file and one-time password are supplied by the
// caller. The second login must be approved separately using the public ID/key.
import 'dart:convert';
import 'dart:io';

import 'package:dsh_app/remote/neko/neko_ffi.dart';
import 'package:dsh_app/remote/neko/neko_host_config.dart';
import 'package:dsh_app/remote/neko/neko_server.dart';
import 'package:dsh_app/remote/secret_store.dart';
import 'package:dsh_app/runtime/runtime_state.dart';
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_app/state/sessions_state.dart';
import 'package:dsh_app/ui/remote/host_switcher.dart';
import 'package:dsh_app/ui/remote/neko_requests.dart';
import 'package:dsh_app/ui/theme/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../shell/golden_harness.dart';
import 'support/fake_relay.dart';

class _RealHttp extends AutomatedTestWidgetsFlutterBinding {
  @override
  bool get overrideHttpClient => false;
}

const _host = HostRef.neko('lab');

class _Launcher extends ConsumerWidget {
  const _Launcher();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final active = ref.watch(activeHostProvider);
    ref.watch(activeConnectionProvider);
    return AppBackdrop(
      child: Scaffold(
        body: Column(
          children: [
            TextButton(
              onPressed: () => showHostSheet(context, onManage: () {}),
              child: const Text('hosts'),
            ),
            if (active == _host) const NekoRequestsTile(_host),
          ],
        ),
      ),
    );
  }
}

void main() {
  final env = Platform.environment;
  if (env['NEKO_LIVE_PEER'] == null) return;
  _RealHttp();
  testWidgets('real tunnel, temporary password and manual approval via the host switcher', (tester) async {
    usePhoneSurface(tester);
    SharedPreferences.setMockInitialValues({});
    final root = Directory.systemTemp.createTempSync('neko-ui-');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => root.path,
    );
    final support = await nekoIdentityPath();
    if (File(support).parent.path != root.path) fail('Unisolated path_provider');
    final identity = await tester.runAsync(() => NekoFfi.ensureIdentity(support));
    if (identity == null) fail('DLL could not initialize a test identity');
    final signal = File(env['NEKO_LIVE_SIGNAL']!);
    signal.createSync(exclusive: true);
    signal.writeAsStringSync(jsonEncode({'id': identity.id, 'key': identity.publicKey}));
    addTearDown(() {
      signal.deleteSync();
      File(support).deleteSync();
      if (root.listSync().isEmpty) root.deleteSync();
    });
    final settings = NekoServer.decode(File(env['NEKO_LIVE_SERVER']!).readAsStringSync());
    final config = NekoHostConfig(
      id: _host.id,
      name: 'Neko UI Lab',
      peerId: env['NEKO_LIVE_PEER']!,
      server: settings.host,
      relay: settings.relay,
      serverKey: settings.key,
      routing: settings.routing,
      protocol: settings.protocol,
      ipFamily: settings.ipFamily,
      wss: settings.wss,
      route: env['NEKO_LIVE_ROUTE'] ?? 'auto',
    );
    await tester.pumpWidget(
      goldenApp(
        home: const _Launcher(),
        brightness: Brightness.light,
        overrides: [
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
          networkKicksProvider.overrideWithValue(const Stream.empty()),
          relayBackendProvider.overrideWithValue(FakeRelayBackend()),
          localRuntimeProvider.overrideWith(
            () => FakeRuntime(const LocalRuntimeState(loaded: true, status: runningStatus)),
          ),
        ],
      ),
    );
    final container = ProviderScope.containerOf(tester.element(find.byType(_Launcher)));
    await container.read(nekoHostsProvider.notifier).save(config, password: env['NEKO_LIVE_PASSWORD']!);
    final timer = Stopwatch()..start();
    Future<void> waitUntil(bool Function() done) async {
      final start = timer.elapsed;
      while (!done()) {
        if (find.text('关闭').evaluate().isNotEmpty && find.byType(NekoRequestsDialog).evaluate().isEmpty) {
          final status = container.read(hostLinkProvider(_host))?.status;
          fail('Login failed at ${status?.step} (${status?.error?.kind}); session list was not accepted');
        }
        if ((timer.elapsed - start).inSeconds >= 85) fail('Timed out waiting for test Host');
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
        await tester.pump(const Duration(milliseconds: 80));
      }
      await tester.pump(const Duration(milliseconds: 500));
    }

    Future<void> switchTo(String key) async {
      await tester.tap(find.text('hosts'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 550));
      final target = find.byKey(ValueKey(key));
      await tester.ensureVisible(target);
      await tester.tap(target);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }

    for (final mode in ['password', 'manual']) {
      container.read(currentSessionProvider.notifier).select('previous');
      await switchTo('host-row-neko-lab');
      if (mode == 'manual') {
        await waitUntil(() => find.text('等待机主手动同意…').evaluate().isNotEmpty);
        expect(container.read(activeHostProvider), HostRef.local);
        expect(container.read(currentSessionProvider), 'previous');
      }
      await waitUntil(
        () => container.read(activeHostProvider) == _host && container.read(activeConnectionProvider).value != null,
      );
      final link = container.read(hostLinkProvider(_host))!;
      expect(link.currentClient, same(container.read(activeConnectionProvider).value!.client));
      debugPrint('PASS login=$mode path=${link.status.path} session/list');
      await waitUntil(() => find.text('接入申请').evaluate().isNotEmpty);
      await tester.tap(find.text('接入申请'));
      await tester.pump();
      await waitUntil(
        () => find.textContaining('没有代批权限').evaluate().isNotEmpty || find.textContaining('代批不可用').evaluate().isNotEmpty,
      );
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      await switchTo('host-row-local-local');
      await tester.pumpAndSettle();
      expect(container.read(activeHostProvider), HostRef.local);
      expect(container.read(currentSessionProvider), 'previous');
      // Riverpod disposes the last subscriber on the next frame. A real
      // socket also needs an I/O turn after that frame to stop its idle timer.
      await waitUntil(() => link.currentClient == null);
      debugPrint('PASS $mode released, local selection restored');
    }
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 16));
  }, timeout: const Timeout(Duration(minutes: 4)));
}
