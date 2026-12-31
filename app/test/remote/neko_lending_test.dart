import 'dart:async';
import 'dart:io';
import 'dart:convert';

import 'package:dsh_app/remote/neko/neko_host_config.dart';
import 'package:dsh_app/remote/neko/neko_lending.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const host = NekoHostConfig(
    id: 'h',
    name: 'vm',
    peerId: '12345678',
    server: 'example.org',
    relay: '',
    serverKey: 'server',
    lend: ['android_status'],
  );
  test('First verified key retains local choices. Changing identity withdraws them.', () {
    final pinned = host.copyWith(hostKey: 'one');
    expect(pinned.lend, host.lend);
    expect(pinned.copyWith(peerId: '22222222').hostKey, isEmpty);
    expect(pinned.copyWith(serverKey: 'other').lend, isEmpty);
    expect(pinned.copyWith(server: 'other').hostKey, isEmpty);
    expect(pinned.copyWith(hostKey: 'two').lend, isEmpty);
    expect(pinned.copyWith(name: 'new').hostKey, 'one');
  });
  NekoData call(String id, {String session = 'chat', String tool = 'android_status'}) => {
    'sessionId': session,
    'type': 'call',
    'id': id,
    'tool': tool,
    'args': <String, dynamic>{},
  };
  Future<ServerSocket> server() async {
    final s = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(s.close);
    return s;
  }

  test('MUX restores offers only, guards tools and requires other conversations to confirm', () async {
    final s = await server();
    final clients = StreamIterator(s);
    addTearDown(clients.cancel);
    int calls = 0, confirms = 0;
    final statuses = <String>[];
    final loan = NekoLoan(
      session: 'chat',
      tools: [nekoDeviceTools.first],
      connect: () => openLoanSocket(s.port, [42]),
      onStatus: statuses.add,
      retryDelay: const Duration(milliseconds: 10),
      execute: (tool, args) async => ++calls,
      confirm: (source, tool, args) async {
        expect(source, 'other');
        return ++confirms == 1;
      },
    );
    addTearDown(loan.close);
    final run = loan.run();
    for (var i = 0; i < 2; i++) {
      expect(await clients.moveNext(), isTrue);
      final socket = clients.current;
      final lines = StreamIterator(socket.cast<List<int>>().transform(utf8.decoder).transform(const LineSplitter()));
      Future<NekoData> read() async {
        expect(await lines.moveNext(), isTrue);
        return jsonDecode(lines.current) as NekoData;
      }

      void send(NekoData msg) => socket.writeln(jsonEncode(msg));
      expect(await lines.moveNext(), isTrue);
      expect(lines.current, '*\x00NTL1');
      final offer = await read();
      expect(offer['type'], 'offer');
      expect(offer['sessions'], ['chat']);
      for (final state in ['pending', 'ready']) {
        send({
          'type': 'status',
          'offers': [
            {'state': state, 'id': 'android_status'},
          ],
        });
      }
      send(call('read'));
      if (i == 0) {
        expect((await read())['value'], 1);
        send(call('bad', session: ''));
        send(call('wrong', tool: 'mcp__other'));
        expect((await read())['error'], 'not_allowed');
        expect((await read())['error'], 'not_allowed');
      } else {
        send(call('q1', session: 'other'));
        expect(await read(), {'type': 'result', 'id': 'q1', 'value': 2});
        send(call('q2', session: 'other'));
        expect((await read())['error'], 'declined');
        await loan.close();
        expect((await read())['type'], 'stop');
      }
      socket.destroy();
      await lines.cancel();
    }
    await run;
    expect(calls, 2);
    expect(confirms, 2);
    expect(statuses, containsAllInOrder(['1 项待机主批准', '1 项可用', '工具连接中断，正在恢复…', '1 项可用']));
  });
  for (final mode in ['revoke', 'disconnect', 'stop', 'cancel']) {
    test('Pending consent becomes invalid on $mode', () async {
      final s = await server();
      final decision = Completer<bool>(), asked = Completer<void>(), dismissed = Completer<void>();
      int executes = 0, dials = 0;
      final loan = NekoLoan(
        session: 'chat',
        tools: [nekoDeviceTools.last],
        connect: () {
          dials++;
          return openLoanSocket(s.port, []);
        },
        execute: (tool, args) async => ++executes,
        confirm: (_, _, _) {
          asked.complete();
          return decision.future;
        },
        dismiss: () => dismissed.complete(),
      );
      addTearDown(loan.close);
      final run = loan.run();
      final socket = await s.first;
      socket.listen((_) {}, onError: (Object _) {});
      void status(String state) => socket.writeln(
        jsonEncode({
          'type': 'status',
          'offers': [
            {'id': 'android_timer', 'state': state},
          ],
        }),
      );
      status('ready');
      socket.writeln(jsonEncode(call('timer', tool: 'android_timer')));
      await asked.future;
      switch (mode) {
        case 'revoke':
          status('removed');
        case 'disconnect':
          socket.destroy();
        case 'stop':
          await loan.close();
        case 'cancel':
          socket.writeln(jsonEncode({'type': 'cancel', 'id': 'timer'}));
      }
      await dismissed.future;
      decision.complete(true);
      if (mode != 'revoke') await loan.close();
      await run;
      socket.destroy();
      expect(executes, 0);
      expect(dials, 1);
      expect(loan.closed, isTrue);
    });
  }
  test('Stop interrupts backoff even if the bridge is offline', () async {
    final retry = Completer<void>();
    var dials = 0;
    final loan = NekoLoan(
      session: 'chat',
      tools: [nekoDeviceTools.first],
      connect: () async {
        dials++;
        throw const SocketException('offline');
      },
      onStatus: (_) => retry.complete(),
      retryDelay: const Duration(minutes: 1),
      confirm: (_, _, _) async => false,
      execute: (_, _) async => null,
    );
    final run = loan.run();
    await retry.future;
    await loan.close();
    await run.timeout(const Duration(seconds: 2));
    expect(dials, 1);
  });
  test('Silent socket is destroyed and a fresh tool stream opens', () async {
    final s = await server();
    final connected = Completer<void>();
    final sockets = <Socket>[];
    s.listen((socket) {
      sockets.add(socket);
      socket.listen((_) {}, onError: (Object _) {});
      if (sockets.length == 2) connected.complete();
    });
    final log = <String>[];
    final loan = NekoLoan(
      session: 'chat',
      tools: [nekoDeviceTools.first],
      connect: () => openLoanSocket(s.port, []),
      onLog: log.add,
      retryDelay: const Duration(milliseconds: 10),
      idleTimeout: const Duration(milliseconds: 100),
      confirm: (_, _, _) async => false,
      execute: (_, _) async => null,
    );
    final run = loan.run();
    try {
      await connected.future.timeout(const Duration(seconds: 3));
      expect(log.first, contains('idle_timeout'));
    } finally {
      await loan.close();
      for (final socket in sockets) {
        socket.destroy();
      }
      await run;
    }
  });
  test('Reject invalid timer input even after consent', () async {
    for (final args in <NekoData>[
      {},
      {'seconds': 0},
      {'seconds': 86401},
      {'seconds': 500, 'open': 'app'},
    ]) {
      await expectLater(executeNekoTool('android_timer', args, null), throwsFormatException);
    }
  });
}
