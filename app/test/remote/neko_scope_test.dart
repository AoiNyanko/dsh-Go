import 'package:dsh_app/ui/remote/neko_tools.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('托管范围仅保存被控端显式选择，保留不在当前列表中的规则', (tester) async {
    tester.view.physicalSize = const Size(390, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    Map<String, dynamic>? result;
    final item = {
      'sessions': ['session-1'],
      'extra': ['old-session'],
      'blocked': ['session-2'],
    };
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                result = await showDialog<Map<String, dynamic>>(
                  context: context,
                  builder: (_) =>
                      NekoSessionScopeDialog(item: item, titles: const {'session-1': '当前项目', 'session-2': '其他任务'}),
                );
              },
              child: const Text('修改'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('修改'));
    await tester.pumpAndSettle();
    expect(find.text('当前项目'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '其他任务');
    await tester.pumpAndSettle();
    expect(find.text('当前项目'), findsNothing);
    expect(find.text('session-2'), findsOneWidget);
    await tester.tap(find.byType(DropdownButton<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('额外允许').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(result, {
      'extra': ['old-session', 'session-2'],
      'blocked': <String>[],
    });
    expect(item['blocked'], ['session-2']);
    await tester.tap(find.text('修改'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(result, isNull);
  });
}
