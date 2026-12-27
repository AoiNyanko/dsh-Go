// Build separately with flutter build windows --debug --target tool/neko_window_probe.dart
// Exercises the actual application entry, native plugins and desktop ProviderScope.
import 'dart:async';
import 'dart:io';
import 'dart:convert';

import 'package:dsh_app/state/sessions_state.dart';

import 'package:dsh_client/dsh_client.dart';

import 'package:dsh_app/main.dart' as app;
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_app/ui/shell/home_shell.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

Future<void> main() async {
  if (!Platform.environment.containsKey('NEKO_BRIDGE')) exit(2);
  final log = File(Platform.environment['NEKO_PROBE_STATUS']!);
  void report(String text) => log.writeAsStringSync('$text\n', mode: FileMode.append, flush: true);
  report('entry');
  final deadline = Timer(const Duration(seconds: 140), () {
    report('timeout');
    exit(1);
  });
  try {
    await app.main(['--minimized']);
    report('shell starting');
    final handler = FlutterError.onError;
    var errors = 0;
    FlutterError.onError = (d) {
      if (errors++ < 4) {
        report(
          'Flutter: ${d.exception.runtimeType} ${d.exceptionAsString().split('\n').first} ${d.context?.toDescription()}',
        );
      }
      handler?.call(d);
    };
    for (var i = 0; i < 210; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 250));
      Element? home;
      void visit(Element e) {
        if (e.widget is HomeShell) home = e;
        if (home == null) e.visitChildren(visit);
      }

      WidgetsBinding.instance.rootElement?.visitChildren(visit);
      if (home == null) continue;
      final scope = ProviderScope.containerOf(home!, listen: false);
      final active = scope.read(activeHostProvider);
      final state = scope.read(activeConnectionProvider);
      if (state.hasError) throw state.error!;
      final connection = state.value;
      if (connection == null) continue;
      if (!active.id.startsWith('neko-') || connection.hostId != active.id || connection.isLocal) {
        throw StateError('not on the NekoTunnel host');
      }
      report('connected, reading sessions');
      final sessions = await connection.client.listSessions().timeout(const Duration(seconds: 25));
      report('remote ready: ${sessions.length} sessions');
      final task = Platform.environment['NEKO_SANDBOX_TASK'];
      if (task == 'square' || task == 'readback') {
        final id = sessions.singleWhere((s) => s.cwd == '/work' && !s.running && !s.blank).sessionId;
        scope.read(currentSessionProvider.notifier).select(id);
        if (task == 'square') {
          await testHandoff(connection.client, id, report);
        } else {
          final snap = await connection.client
              .watch(id)
              .where((e) => e is SessionSnapshotEvent)
              .cast<SessionSnapshotEvent>()
              .first
              .timeout(const Duration(seconds: 15));
          final replies = snap.events.whereType<AssistantMessageEvent>().map((e) => jsonEncode(e.data)).join();
          if (!replies.contains('DOUBLE_OK') || !replies.contains('SQUARE_OK')) {
            throw StateError('missing completed sample turns');
          }
          report('PASS both replies after reopening the remote session');
        }
      }
      await Future<void>.delayed(const Duration(seconds: 3));
      if (errors > 0) throw StateError('widget error');
      report('PASS desktop');
      deadline.cancel();
      exit(0);
    }
    throw StateError('shell not connected');
  } catch (e, st) {
    if (e is DshHttpException) report('HTTP ${e.statusCode}');
    report('FAIL ${e.runtimeType} ${st.toString().split('\n').take(4).join(' ')}');
    exit(1);
  }
}

// This separate test entry is never compiled into the normal app. It will
// operate only on the disposable /work sample after the first client's edit.
Future<void> testHandoff(DshClient client, String id, void Function(String) report) async {
  final ready = Completer<SessionSnapshotEvent>();
  final done = Completer<TurnEndedEvent>();
  var chunks = 0;
  var tools = 0;
  final sub = client.watch(id).listen((event) {
    if (event is SessionSnapshotEvent && !ready.isCompleted) ready.complete(event);
    if (event is AssistantChunkEvent) chunks++;
    if (event is ToolCallEvent) tools++;
    if (event is TurnEndedEvent && ready.isCompleted && !done.isCompleted) done.complete(event);
  });
  try {
    final first = await ready.future.timeout(const Duration(seconds: 15));
    final prior = first.events.whereType<AssistantMessageEvent>().map((e) => jsonEncode(e.data)).join();
    if (first.header.cwd != '/work' || !prior.contains('DOUBLE_OK') || prior.contains('SQUARE_OK')) {
      throw StateError('sample already processed or mismatched');
    }
    report('Harness history verified: ${first.cursor}');
    final receipt = await client.uploadFile(id, utf8.encode('sample attachment\n'), name: 'handoff.txt');
    if (receipt.receiptId.isEmpty) throw StateError('attachment failed');
    report('attachment accepted');
    await client.prompt(
      id,
      '仅在 /work 的样例中，将 math.js 的 square 修正为 x * x，不改 double。运行 node square.test.js 验证。不要访问其他目录、联网或提交。最后简短回答 SQUARE_OK。',
    );
    report('submitted once from dsh-Go');
    final finish = await done.future.timeout(const Duration(seconds: 85));
    report('turn: ${finish.reason.kind}, stream chunks: $chunks, tools: $tools');
    if (finish.reason.kind != 'completed') throw StateError('turn incomplete');
    final ttyId = 'verify-${DateTime.now().millisecondsSinceEpoch}';
    await client.createTerminal(id, id: ttyId, cols: 100, rows: 24);
    final tty = client.attachTerminal(id, ttyId);
    var text = '';
    var sent = false;
    final ok = Completer<void>();
    final frames = tty.frames.listen((frame) {
      if (!sent && tty.writable) {
        sent = tty.write(
          "node double.test.js && node square.test.js && git diff -- math.js && printf 'checks:%s\\n' passed\r",
        );
      }
      if (frame is TerminalOutput) text += frame.data;
      if (!ok.isCompleted && text.contains('checks:passed') && text.contains('x * x') && text.contains('x * 2')) {
        ok.complete();
      }
    });
    try {
      await ok.future.timeout(const Duration(seconds: 15));
      report('PTY both Node checks and Git diff verified');
    } finally {
      await frames.cancel();
      await tty.close();
      await client.closeTerminal(id, ttyId);
    }
  } finally {
    await sub.cancel();
  }
}
