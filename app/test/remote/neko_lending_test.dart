import 'dart:async';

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
    'id': id,
    'tool': tool,
    'args': <String, dynamic>{},
  };
  test('Only selected tools in the authenticated conversation can run and calls are not replayed', () async {
    var executed = 0, closed = 0;
    final results = <NekoData>[];
    final replies = [
      [call('status'), call('not_mine', session: ''), call('not_selected', tool: 'mcp__other')],
      [call('status')],
    ];
    final statuses = <String>[];
    String? loanId;
    final loan = NekoLoan(
      onStatus: statuses.add,
      session: 'chat',
      tools: [nekoDeviceTools.first],
      send: (body) async {
        loanId ??= body['loan'] as String;
        expect(body['loan'], loanId);
        if (body['action'] == 'close') {
          closed++;
          return {};
        }
        expect(body['sessions'], ['chat']);
        results.addAll((body['results'] as List).cast<NekoData>());
        if (replies.isEmpty) throw StateError('offline');
        return {
          'calls': replies.removeAt(0),
          'offers': [
            {'state': replies.isEmpty ? 'ready' : 'pending'},
          ],
        };
      },
      execute: (tool, args) async {
        executed++;
        return {'battery': 72};
      },
      confirm: (source, tool, args) async => false,
    );
    await expectLater(loan.run(), throwsStateError);
    expect(loan.closed, isTrue);
    expect(statuses, ['1 项待机主批准', '1 项可用']);
    expect(executed, 1);
    expect(closed, 1);
    expect(
      results,
      unorderedEquals([
        {
          'id': 'status',
          'value': {'battery': 72},
        },
        {'id': 'not_selected', 'error': 'not_allowed'},
        {'id': 'not_mine', 'error': 'not_allowed'},
      ]),
    );
  });
  for (final offline in [true, false]) {
    test('Sensitive action waits for consent during polling, offline = $offline', () async {
      final decision = Completer<bool>();
      final pollStarted = Completer<void>();
      final launch = Completer<void>();
      var executed = 0, closed = 0, polls = 0;
      final loan = NekoLoan(
        session: 'chat',
        tools: [nekoDeviceTools.last],
        send: (body) async {
          if (body['action'] == 'close') {
            closed++;
            return {};
          }
          if (polls++ == 0) {
            return {
              'calls': [call('q', tool: 'android_timer')],
            };
          }
          if (polls == 2) {
            pollStarted.complete();
            await launch.future;
            return {'calls': <NekoData>[]};
          }
          throw StateError('disconnected');
        },
        execute: (tool, args) async {
          executed++;
          return null;
        },
        confirm: (source, tool, args) => decision.future,
      );
      final task = loan.run();
      await pollStarted.future;
      expect(executed, 0);
      if (offline) await loan.close();
      decision.complete(true);
      launch.complete();
      if (offline) {
        await task;
      } else {
        await expectLater(task, throwsStateError);
      }
      expect(closed, 1);
      expect(executed, offline ? 0 : 1);
    });
  }
  test('Other conversations must ask every time, even for battery status', () async {
    int confirms = 0, calls = 0, polls = 0;
    final results = <NekoData>[];
    final loan = NekoLoan(
      session: 'chat',
      tools: [nekoDeviceTools.first],
      send: (body) async {
        if (body['action'] == 'close') return {};
        await Future<void>.delayed(Duration.zero);
        results.addAll((body['results'] as List).cast<NekoData>());
        if (++polls > 3) throw StateError('offline');
        return {
          'calls': polls == 3 ? <NekoData>[] : [call('q$polls', session: 'other')],
        };
      },
      execute: (tool, args) async {
        calls++;
        return 52;
      },
      confirm: (source, tool, args) async {
        expect(source, 'other');
        expect(tool, 'android_status');
        return ++confirms == 1;
      },
    );
    await expectLater(loan.run(), throwsStateError);
    expect(confirms, 2);
    expect(calls, 1);
    expect(results, [
      {'id': 'q1', 'value': 52},
      {'id': 'q2', 'error': 'declined'},
    ]);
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
