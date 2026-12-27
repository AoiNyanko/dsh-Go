import 'dart:async';
import 'dart:io';

import 'package:dsh_app/remote/neko/bridge.dart';
import 'package:dsh_client/dsh_client.dart';

Future<void> main(List<String> args) async {
  final client = await NekoBridge.fromEnvironment()!.connect();
  try {
    await client.listSessions();
    stdout.writeln('dsh-Go listSessions OK');
    if (args.isEmpty) return;
    final s = await client.createSession(cwd: args.single);
    stdout.writeln('dsh-Go createSession OK');
    final id = 'probe-${DateTime.now().millisecondsSinceEpoch}';
    await client.createTerminal(s.sessionId, id: id, cols: 90, rows: 24);
    try {
      final tty = client.attachTerminal(s.sessionId, id);
      final ok = Completer<void>();
      var got = '';
      var sent = false;
      final sub = tty.frames.listen(
        (frame) {
          if (tty.writable && !sent) sent = tty.write("printf 'neko%s\\n' 7260\r");
          if (frame is TerminalOutput) {
            got += frame.data;
            if (got.contains('neko7260') && !ok.isCompleted) ok.complete();
          }
        },
        onError: (Object e) {
          if (!ok.isCompleted) ok.completeError(e);
        },
      );
      try {
        await ok.future.timeout(const Duration(seconds: 15));
        stdout.writeln('dsh-Go PTY input/output OK');
      } finally {
        await sub.cancel();
        await tty.close();
      }
    } finally {
      await client.closeTerminal(s.sessionId, id);
    }
  } finally {
    await client.close();
  }
}
