import 'dart:async';
import 'dart:convert';

import 'package:dsh_app/remote/link_status.dart';
import 'package:dsh_app/remote/neko/neko_ffi.dart';
import 'package:dsh_app/remote/neko/neko_host_config.dart';
import 'package:dsh_app/remote/neko/neko_host_link.dart';
import 'package:dsh_app/remote/secret_store.dart';
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/draft_store.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_app/state/sessions_state.dart';
import 'package:dsh_app/ui/chat/chat_screen.dart';
import 'package:dsh_app/ui/remote/host_key_dialog.dart';
import 'package:dsh_app/ui/remote/neko_requests.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../chat/support/harness.dart';

const _a = HostRef.neko('a');
const _b = HostRef.neko('b');
const _config = NekoHostConfig(
  id: 'b',
  name: 'Host B',
  peerId: '1234',
  server: 'example.invalid',
  relay: 'relay.invalid',
  serverKey: 'public',
);

class _Client extends DshClient {
  _Client() : super(DshConnection(Uri.parse('http://127.0.0.1:9')));
  final sessions = Completer<List<SessionSummary>>();
  @override
  Future<List<SessionSummary>> listSessions() => sessions.future;
}

class _Link implements HostLink {
  final opened = Completer<DshClient>();
  @override
  DshClient? currentClient;
  @override
  Future<DshClient> open() async => currentClient = await opened.future;
  @override
  HostLinkStatus get status => const HostLinkStatus(HostLinkPhase.connecting, detail: '等待机主手动同意…');
  @override
  Stream<HostLinkStatus> get statuses => const Stream.empty();
  @override
  Stream<DshClient> get clients => const Stream.empty();
  @override
  void kick() {}
  @override
  void retry() {}
  @override
  Future<void> close() async {}
}

Future<ProviderContainer> _begin(WidgetTester tester, _Link link) async {
  final container = ProviderContainer(overrides: [hostLinkProvider(_b).overrideWithValue(link)]);
  addTearDown(container.dispose);
  await container.read(nekoHostsProvider.notifier).save(_config);
  container.read(activeHostProvider.notifier).select(_a);
  container.read(currentSessionProvider.notifier).select('original');
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        home: Consumer(
          builder: (context, ref, _) =>
              TextButton(onPressed: () => activateHost(context, ref, _b), child: const Text('connect')),
        ),
      ),
    ),
  );
  await tester.tap(find.text('connect'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  expect(find.text('等待机主手动同意…'), findsOneWidget);
  return container;
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('a successful login leaves the old session active until session/list succeeds', (tester) async {
    final link = _Link();
    final container = await _begin(tester, link);
    final client = _Client();
    link.opened.complete(client);
    await tester.pump();
    expect(container.read(activeHostProvider), _a);
    expect(container.read(currentSessionProvider), 'original');
    client.sessions.complete([]);
    await tester.pumpAndSettle();
    expect(container.read(activeHostProvider), _b);
    expect(container.read(currentSessionProvider), isNull);
    final active = container.read(activeHostProvider.notifier);
    container.read(currentSessionProvider.notifier).select('second');
    active.selectConnected(_a, {'original'});
    expect(container.read(currentSessionProvider), 'original');
    active.selectConnected(_b, {'other'});
    expect(container.read(currentSessionProvider), isNull);
  });

  testWidgets('cancel discards a late authorization', (tester) async {
    final link = _Link();
    final container = await _begin(tester, link);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    link.opened.complete(_Client());
    await tester.pumpAndSettle();
    expect(container.read(activeHostProvider), _a);
    expect(container.read(currentSessionProvider), 'original');
  });

  testWidgets('approval refusal keeps the current session and hides transport details', (tester) async {
    final link = _Link();
    final container = await _begin(tester, link);
    link.opened.completeError(const HostLinkError(HostLinkErrorKind.authFailed, '拒绝接入', detail: 'sensitive'));
    await tester.pumpAndSettle();
    expect(find.text('拒绝接入'), findsOneWidget);
    expect(find.textContaining('sensitive'), findsNothing);
    expect(container.read(activeHostProvider), _a);
    expect(container.read(currentSessionProvider), 'original');
  });

  testWidgets('a failed session list never commits the candidate host', (tester) async {
    final link = _Link();
    final container = await _begin(tester, link);
    final client = _Client();
    link.opened.complete(client);
    await tester.pump();
    client.sessions.completeError(StateError('unavailable'));
    await tester.pumpAndSettle();
    expect(find.text('无法读取远程会话列表'), findsOneWidget);
    expect(container.read(activeHostProvider), _a);
    expect(container.read(currentSessionProvider), 'original');
  });

  test('NekoTunnel isolates matching IDs and new chats, including deletion and persisted drafts', () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final drafts = container.read(draftStoreProvider.notifier);
    for (final host in [_a, _b, HostRef.local]) {
      for (final session in [null, 'shared']) {
        drafts.save(chatDraftKey(host, session), '${host.id}-$session', const []);
      }
    }
    drafts.forget(chatDraftKey(_a, 'shared'));
    await drafts.flush();
    final saved = jsonDecode((await SharedPreferences.getInstance()).getString(DraftStore.preferenceKey)!);
    expect(saved.length, 5);
    expect(saved['new']['t'], 'local-null');
    expect(saved[chatDraftKey(_a, null)]['t'], 'a-null');
    expect(saved[chatDraftKey(_b, null)]['t'], 'b-null');
    expect(saved[chatDraftKey(_b, 'shared')]['t'], 'b-shared');
    expect(saved['shared']['t'], 'local-shared');
  });

  test('temporary passwords are single-use, a manual request clears a saved password', () async {
    final store = MemorySecretStore();
    final container = ProviderContainer(overrides: [secretStoreProvider.overrideWithValue(store)]);
    addTearDown(container.dispose);
    final hosts = container.read(nekoHostsProvider.notifier);
    await hosts.save(_config, password: 'temporary');
    expect(store.values, isEmpty);
    expect((await hosts.beginLogin('b')).password, 'temporary');
    expect((await hosts.beginLogin('b')).password, isNull);
    await hosts.save(_config, password: 'fixed', remember: true);
    expect((await hosts.beginLogin('b')).password, 'fixed');
    await (await hosts.beginLogin('b')).accepted();
    expect(store.values.values.single, 'fixed');
    await hosts.save(_config, password: '');
    expect((await hosts.beginLogin('b')).password, isNull);
    expect(store.values, isEmpty);
  });

  test('only an explicit rejection of the current saved credential forgets it', () async {
    SharedPreferences.setMockInitialValues({});
    final store = MemorySecretStore();
    final container = ProviderContainer(overrides: [secretStoreProvider.overrideWithValue(store)]);
    addTearDown(container.dispose);
    final hosts = container.read(nekoHostsProvider.notifier);
    const bad = NekoFfiException('rejected', code: 'password_rejected');
    await hosts.save(_config, password: 'old', remember: true);
    await (await hosts.beginLogin('b')).accepted();
    for (final error in ['timeout', 'login refused', 'password rejected', 'denied']) {
      await (await hosts.beginLogin('b')).failed(NekoFfiException(error));
      expect(store.values.values.single, 'old');
    }
    for (final remember in [false, true]) {
      await hosts.save(_config, password: 'typo', remember: remember);
      await (await hosts.beginLogin('b')).failed(bad);
      expect((await hosts.beginLogin('b')).password, 'old');
    }
    final stale = await hosts.beginLogin('b');
    await hosts.save(_config, password: 'new', remember: true);
    await (await hosts.beginLogin('b')).failed(const NekoFfiException('timeout'));
    expect(store.values.values.single, 'old');
    final retry = await hosts.beginLogin('b');
    expect(retry.password, 'new');
    await retry.accepted();
    await stale.failed(bad);
    expect(store.values.values.single, 'new');
    await (await hosts.beginLogin('b')).failed(bad);
    expect(store.values, isEmpty);
  });

  test('resuming a failed tunnel never requests credentials until the user retries', () async {
    final kicks = StreamController<void>.broadcast(sync: true);
    addTearDown(kicks.close);
    var attempts = 0;
    final link = NekoHostLink(
      config: _config,
      kicks: kicks.stream,
      beginLogin: () async {
        attempts++;
        throw StateError('credential store offline');
      },
    );
    addTearDown(link.close);
    await expectLater(link.open(), throwsA(isA<HostLinkError>()));
    expect(link.status.phase, HostLinkPhase.failed);
    kicks.add(null);
    await Future<void>.delayed(Duration.zero);
    expect(attempts, 1);
    link.retry();
    await Future<void>.delayed(Duration.zero);
    expect(attempts, 2);
  });

  test('cancelling an active retry before credential lookup finishes skips the native handshake', () async {
    final credential = Completer<NekoLogin>();
    final link = NekoHostLink(config: _config, beginLogin: () => credential.future);
    addTearDown(link.close);
    final pending = link.open();
    link.cancelPending();
    credential.complete(NekoLogin(null, (_) async {}));
    await expectLater(pending, throwsA(isA<HostLinkError>()));
    expect(link.status.error?.message, '已取消连接');
    expect(link.currentClient, isNull);
  });

  testWidgets('the actual composer follows a host change even if the session ID is identical', (tester) async {
    usePhoneView(tester);
    mockClipboard(tester);
    await tester.pumpWidget(testApp(const ChatScreen(), overrides: ChatHarness(session: 'shared').overrides));
    await pumpFrames(tester);
    final container = ProviderScope.containerOf(tester.element(find.byType(ChatScreen)));
    final active = container.read(activeHostProvider.notifier);
    final sessions = container.read(currentSessionProvider.notifier);
    final field = find.byType(TextField);
    String text() => tester.widget<TextField>(field).controller!.text;
    await tester.enterText(field, 'local');
    active.selectConnected(_a, {'shared'});
    sessions.select('shared');
    await tester.pump();
    expect(text(), isEmpty);
    await tester.enterText(field, 'host A');
    active.selectConnected(_b, {'shared'});
    sessions.select('shared');
    await tester.pump();
    expect(text(), isEmpty);
    await tester.enterText(field, 'host B');
    active.selectConnected(_a, {'shared'});
    await tester.pump();
    expect(text(), 'host A');
    active.select(HostRef.local);
    await tester.pump();
    expect(text(), 'local');
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 500));
  });

  testWidgets('delegated decisions use the displayed request ID once and handle revocation', (tester) async {
    final calls = <(String, int?)>[];
    final decision = Completer<Map<String, dynamic>>();
    await tester.pumpWidget(
      MaterialApp(
        home: NekoRequestsDialog(
          name: 'A',
          send: (cmd, {id}) async {
            calls.add((cmd, id));
            if (cmd != 'list') return decision.future;
            if (calls.length > 1) return {'ok': false, 'error': 'not delegated'};
            return {
              'ok': true,
              'pending': [
                {
                  'id': 42,
                  'client_id': '123',
                  'age_secs': 2,
                  'services': ['harness'],
                  'key': 'public',
                },
              ],
            };
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('harness'), findsOneWidget);
    await tester.tap(find.text('同意接入'));
    await tester.tap(find.text('拒绝'));
    decision.complete({'ok': true, 'id': 42, 'decision': 'approved'});
    await tester.pumpAndSettle();
    expect(calls, [('list', null), ('approve', 42)]);
    await tester.tap(find.text('刷新'));
    await tester.pumpAndSettle();
    expect(find.textContaining('没有代批权限'), findsOneWidget);
    expect(find.text('同意接入'), findsNothing);
  });
}
