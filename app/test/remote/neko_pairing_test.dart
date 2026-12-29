import 'dart:convert';
import 'dart:io';

import 'package:dsh_app/remote/neko/neko_ffi.dart';
import 'package:dsh_app/remote/neko/neko_host_config.dart';
import 'package:dsh_app/remote/neko/neko_invite.dart';
import 'package:dsh_app/remote/neko/neko_server.dart';
import 'package:dsh_app/remote/neko/neko_server_fields.dart';
import 'package:dsh_app/remote/neko/neko_share_profile.dart';
import 'package:dsh_app/ui/remote/neko_share.dart';
import 'package:dsh_app/ui/share/qr_code.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final key = base64Encode(List.filled(32, 1)), hostKey = base64Encode(List.filled(32, 3));
  final server = NekoServer(host: 'example.org', key: key, relay: '', api: 'https://api.example.org');
  final invite = NekoInvite(peer: '12345678', hostKey: hostKey, server: server, name: '测试机');
  test('QR invites carry public keys and server addresses only', () {
    final s = invite.encode();
    expect(s, startsWith('nekotunnel://pair?v=1#'));
    expect(Uri.parse(s).fragment, isNot(contains('=')));
    expect(QrCode.encode(s).version, lessThanOrEqualTo(40));
    final parsed = NekoInvite.decode(s);
    expect(parsed.hostKey, hostKey);
    expect(parsed.peer, invite.peer);
    expect(parsed.name, '测试机');
    expect(parsed.server.encode(), server.encode());
    final payload =
        jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(Uri.parse(s).fragment)))) as Map<String, dynamic>;
    expect(payload.keys, unorderedEquals(['peer', 'hostKey', 'server', 'relay', 'key', 'api', 'name']));
  });
  test('reject wrong version, bad key and hidden authorization requests', () {
    final base = {'peer': '12345678', 'hostKey': hostKey, 'server': 'id.example.org', 'relay': '', 'key': key};
    String link(Map<String, String> extra) =>
        NekoInvite.prefix + base64Url.encode(utf8.encode(jsonEncode({...base, ...extra}))).replaceAll('=', '');
    for (final v in [
      invite.encode().replaceAll('v=1', 'v=3'),
      link({'relay_mode': 'fixed'}),
      link({'hostKey': 'bad'}),
      link({'peer': 'a?b'}),
      link({'password': 'never'}),
      link({'lend': 'phone'}),
      link({'wss': 'ws://bad'}),
      '${NekoInvite.prefix}%7B',
    ]) {
      expect(() => NekoInvite.decode(v), throwsFormatException);
    }
  });
  test('legacy server configuration still parses with auto transport', () {
    final s = NekoServer.decode('config=${server.encode()}');
    expect(s.host, 'example.org:21116');
    expect(s.relay, 'example.org:21117');
    expect(s.protocol, 'auto');
    expect(s.ipFamily, 'auto');
    expect(s.wss, '');
    expect(s.routing.mode, 'auto');
    expect(s.routing.protocol, 'auto');
  });
  test('public unpadded Base64URL works for all payload lengths', () {
    for (final name in ['x', 'xy', 'xyz']) {
      final link = NekoInvite(peer: invite.peer, hostKey: hostKey, server: server, name: name).encode();
      expect(NekoInvite.decode(link).name, name);
      final config = NekoServer(host: name, relay: '', key: key);
      expect(NekoServer.decode(config.encode().replaceAll('=', '')).host, config.host);
    }
  });
  test('legacy named relays stay unchanged until edited, auto tracks changes to HBBS', () {
    final s = NekoServer.decode(
      jsonEncode({'host': 'id.org', 'relay': 'my.org:21117', 'key': key, 'wss': 'wss://gw.org'}),
    );
    final editor = NekoServerEditor()..fill(s);
    addTearDown(editor.dispose);
    expect(editor.relay.text, 'my.org:21117');
    expect(editor.read().routing.requiresRules, isFalse);
    expect(NekoInvite(peer: invite.peer, hostKey: hostKey, server: s).encode(), startsWith(NekoInvite.prefix));
    editor.relay.clear();
    editor.host.text = 'id2.org:24116';
    expect(editor.read().relay, 'id2.org:24117');
    editor.fill(NekoServer.decode(editor.read().encode()));
    expect(editor.relay.text, isEmpty);
    editor.relay.text = 'fixed.example.org';
    final fixed = NekoInvite(peer: invite.peer, hostKey: hostKey, server: editor.read()).encode();
    expect(fixed, startsWith(NekoInvite.advancedPrefix));
    expect(NekoInvite.decode(fixed).server.routing.mode, 'fixed');
    expect(NekoInvite.decode(fixed).server.relay, 'fixed.example.org:21117');
  });
  final policy = NekoRelayPolicy(
    mode: 'auto',
    protocol: 'tcp',
    rules: [
      NekoRelayRule(relay: 'A.EXAMPLE.ORG', protocol: 'ws'),
      NekoRelayRule(relay: '[::1]:32117', protocol: 'wss'),
      NekoRelayRule(relay: 'b.example.org', protocol: 'wss', url: 'wss://gw.example.org:8443/custom'),
    ],
  );
  test('v2 invitation and saved host retain per-node protocols and default independently', () {
    final s = NekoServer(
      host: 'id.example.org',
      relay: 'old:21117',
      key: key,
      routing: policy,
      protocol: 'wss',
      wss: 'wss://gateway.example.org',
      ipFamily: 'ipv6',
    );
    expect(s.relay, 'id.example.org:21117');
    expect(s.routing.rules.first.relay, 'a.example.org:21117');
    final v2 = NekoInvite(peer: invite.peer, hostKey: hostKey, server: s).encode();
    expect(v2, startsWith(NekoInvite.advancedPrefix));
    expect(NekoInvite.decode(v2).server.transport, s.transport);
    expect(NekoServer.decode(s.encode()).transport, s.transport);
    final host = NekoHostConfig(
      id: 'a',
      peerId: invite.peer,
      name: 'A',
      server: s.host,
      relay: s.relay,
      serverKey: key,
      protocol: s.protocol,
      wss: s.wss,
      ipFamily: s.ipFamily,
      routing: policy,
    );
    final saved = NekoHostConfig.fromJson(host.toJson())!;
    expect(saved.copyWith(hostKey: hostKey).serverConfig.transport, s.transport);
    expect(saved.connectionKey, host.connectionKey);
    expect(saved.connectionKey, isNot(NekoHostConfig.fromJson({...host.toJson(), 'relay_rules': []})!.connectionKey));
  });
  test('invalid or ambiguous rules and hidden invitation metadata are rejected', () {
    for (final url in [
      'ws://host',
      'wss://host?secret=a',
      'wss://a@host',
      'wss://host#k',
      'wss://host:0',
      'wss://host/'.padRight(194, '长'),
    ]) {
      expect(() => NekoRelayRule(relay: 'a', protocol: 'wss', url: url), throwsFormatException);
    }
    expect(() => NekoRelayRule(relay: 'a:65534', protocol: 'ws'), throwsFormatException);
    expect(
      () => NekoRelayPolicy(
        rules: [
          ...policy.rules,
          NekoRelayRule(relay: 'a.example.org:21117', protocol: 'tcp'),
        ],
      ),
      throwsFormatException,
    );
    expect(
      () => NekoRelayPolicy(
        rules: List.generate(65, (i) => NekoRelayRule(relay: 'n$i', protocol: 'tcp')),
      ),
      throwsFormatException,
    );
    expect(
      () => NekoServer(
        host: 'a',
        relay: '',
        key: key,
        routing: NekoRelayPolicy(mode: 'fixed'),
      ),
      throwsFormatException,
    );
    final payload = {
      'server': 'id.org',
      'peer': invite.peer,
      'hostKey': hostKey,
      'key': key,
      'relay_rules': [
        {'relay': 'a', 'protocol': 'tcp', 'password': 'secret'},
      ],
    };
    final v2 = NekoInvite.advancedPrefix + base64UrlEncode(utf8.encode(jsonEncode(payload))).replaceAll('=', '');
    expect(() => NekoInvite.decode(v2), throwsFormatException);
  });
  test('old native library cannot silently downgrade a sharing profile', () async {
    final profile = NekoShareProfile(
      'unused',
      command: (p) async {
        expect(p['action'], 'capabilities');
        return {'pin': true};
      },
    );
    await expectLater(profile.prepare(server), throwsA(isA<NekoFfiException>()));
  });
  test('custom transport round trips and refuses unsafe WSS endpoints', () {
    final s = NekoServer(
      host: '::1',
      relay: '',
      key: key,
      protocol: 'wss',
      ipFamily: 'ipv6',
      wss: 'wss://gw.example.org:443',
    );
    expect(NekoServer.decode(s.encode()).transport, s.transport);
    for (final v in ['', 'http://gw', 'wss://bad@host', 'wss://gw/route', 'wss://gw?a=1']) {
      expect(() => NekoServer(host: 'a', relay: '', key: key, protocol: 'wss', wss: v), throwsFormatException);
    }
  });
  test('old saved hosts default to no lending and keep their former IDs', () {
    final old = {
      'id': 'row',
      'peerId': '12345678',
      'name': 'Test',
      'server': server.host,
      'relay': server.relay,
      'serverKey': key,
    };
    final host = NekoHostConfig.fromJson(old)!;
    expect(host.lend, isEmpty);
    expect(host.hostKey, isEmpty);
    final bound = host.copyWith(hostKey: hostKey, lend: ['example_tool']);
    final parsed = NekoHostConfig.fromJson(bound.toJson())!;
    expect(parsed.id, host.id);
    expect(parsed.hostKey, hostKey);
    expect(parsed.lend, ['example_tool']);
    expect(parsed.connectionKey, host.connectionKey);
  });
  test('retry after failed registration updates the existing profile', () async {
    final tmp = await Directory.systemTemp.createTemp('nt-share-test-');
    final config = File('${tmp.path}/nekotunnel-host.json');
    addTearDown(() async {
      if (await config.exists()) await config.delete();
      await tmp.delete();
    });
    var encoded = '';
    final stages = <String>[];
    final profile = NekoShareProfile(
      tmp.path,
      command: (p) async {
        if (p['action'] == 'capabilities') return {'relay_rules': true};
        stages.add(p['action'] as String);
        expect(p['config'], config.path);
        if (p['action'] == 'configure' || !await config.exists()) {
          encoded = p['server_config'] as String;
          await config.create();
        }
        return {'id': invite.peer, 'hostKey': hostKey, 'server_config': encoded};
      },
    );
    expect(await profile.load(), isNull);
    final a = await profile.prepare(server);
    final other = NekoServer(host: 'second.example.org', relay: '', key: key, routing: policy);
    final b = await profile.prepare(other);
    expect(b.hostKey, a.hostKey);
    expect(b.server.host, other.host);
    expect(b.server.transport, other.transport);
    expect((await profile.load())!.host, other.host);
    expect(stages, ['prepare', 'configure', 'prepare', 'prepare']);
  });
  test('errors identify their stage without exposing raw native messages', () {
    final problem = shareProblem('启动共享', const NekoFfiException('sensitive example'));
    expect(problem, contains('启动共享'));
    expect(problem, isNot(contains('sensitive')));
    expect(shareProblem('启动共享', const NekoFfiException('admin socket already in use')), contains('管理通道'));
  });
  testWidgets('advanced rules can target the active relay without pinning it on small screens', (tester) async {
    tester.view.physicalSize = const Size(360, 760);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final editor = NekoServerEditor()..fill(server);
    addTearDown(editor.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: NekoServerFields(editor: editor, currentRelay: 'selected.org:21117'),
          ),
        ),
      ),
    );
    Future<void> tap(Finder finder) async {
      await tester.ensureVisible(finder);
      await tester.pumpAndSettle();
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    await tap(find.text('中继、API 和网络选项'));
    await tap(find.text('中继节点规则（0）'));
    await tap(find.text('当前连接的中继节点'));
    expect(find.descendant(of: find.byType(AlertDialog), matching: find.text('selected.org:21117')), findsOneWidget);
    await tap(find.text('确定'));
    expect(editor.read().routing.mode, 'auto');
    expect(editor.read().routing.rules.single.toJson(), {'relay': 'selected.org:21117', 'protocol': 'wss'});
    await tap(find.byTooltip('移除规则'));
    await tap(find.text('添加节点规则'));
    await tester.enterText(find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextField)), 'new.org');
    await tap(find.text('确定'));
    expect(editor.read().routing.rules.single.relay, 'new.org:21117');
    expect(tester.takeException(), isNull);
  });
  testWidgets('manual fields and invitation QR fit a narrow Android viewport', (tester) async {
    tester.view.physicalSize = const Size(360, 760);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final editor = NekoServerEditor()..fill(server);
    addTearDown(editor.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => ListView(
              children: [
                NekoServerFields(editor: editor),
                TextButton(onPressed: () => showNekoInvitation(context, invite), child: const Text('邀请')),
              ],
            ),
          ),
        ),
      ),
    );
    expect(find.byType(TextFormField), findsNWidgets(2));
    await tester.tap(find.text('邀请'));
    await tester.pumpAndSettle();
    expect(find.byType(QrCodeView), findsOneWidget);
    expect(tester.widget<QrCodeView>(find.byType(QrCodeView)).data, invite.encode());
    expect(tester.takeException(), isNull);
  });
}
