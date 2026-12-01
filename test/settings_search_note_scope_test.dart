import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onenote/data/app_db.dart';
import 'package:onenote/state/app_state.dart';
import 'package:onenote/ui/settings_page.dart';
import 'package:onenote/ui/theme.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('展开笔记本勾笔记: 默认全选, 排除半选, 全排除出范围, 重勾恢复全部',
      (tester) async {
    final supportDir =
        Directory.systemTemp.createTempSync('onenote_note_scope_ui_test');
    addTearDown(() => supportDir.deleteSync(recursive: true));
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => supportDir.path,
    );
    var now = 1700000000000;
    final db = AppDb(NativeDatabase.memory(), clock: () => now);
    final state = AppState(db);
    addTearDown(() async {
      state.dispose();
      await db.close();
    });
    late Notebook work;
    late Notebook life;
    late Note alpha;
    await tester.runAsync(() async {
      now += 1000;
      work = await db.createNotebook('work');
      now += 1000;
      life = await db.createNotebook('life');
      now += 1000;
      alpha =
          await db.createNote(work.id, title: 'alpha', content: 'alpha body');
      now += 1000;
      await db.createNote(work.id, title: 'beta', content: 'beta body');
      now += 1000;
      await db.createNote(life.id, title: 'gamma', content: 'gamma body');
      await state.init();
    });
    await tester.pumpWidget(MaterialApp(
      theme: buildInkTheme(Brightness.dark),
      home: SettingsPage(state: state),
    ));
    await tester.pumpAndSettle();

    Finder row(String name) => find.ancestor(
        of: find.text(name), matching: find.byType(CheckboxListTile));
    bool? value(String name) =>
        tester.widget<CheckboxListTile>(row(name)).value;
    Future<void> settleState() async {
      var notified = false;
      void listener() => notified = true;
      state.addListener(listener);
      await tester.runAsync(() async {
        final deadline = DateTime.now().add(const Duration(seconds: 10));
        while (!notified && DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
          await tester.pump();
        }
      });
      state.removeListener(listener);
      await tester.pumpAndSettle();
    }

    Future<void> tapRow(String name) async {
      await tester.ensureVisible(row(name));
      await tester.pumpAndSettle();
      await tester.tap(row(name));
      await tester.pump();
      await settleState();
    }

    Future<void> expand(String name) async {
      final button = find.descendant(
          of: row(name), matching: find.byIcon(Icons.expand_more));
      await tester.ensureVisible(button);
      await tester.pumpAndSettle();
      await tester.tap(button);
      await tester.pump();
      await tester.runAsync(() async {
        final deadline = DateTime.now().add(const Duration(seconds: 10));
        while (find.text('alpha').evaluate().isEmpty &&
            DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
          await tester.pump();
        }
      });
      await tester.pumpAndSettle();
    }

    await tester.scrollUntilVisible(find.text('当前搜索全部笔记本与笔记。'), 300);
    await tester.pumpAndSettle();
    expect(value('work'), isTrue);
    expect(find.text('alpha'), findsNothing);

    await expand('work');
    expect(value('alpha'), isTrue);
    expect(value('beta'), isTrue);

    await tapRow('alpha');
    expect(state.searchNoteExclusions[work.id], {alpha.id});
    expect(value('work'), isNull);
    expect(find.text('已排除 1 篇笔记'), findsOneWidget);
    expect(find.text('当前搜索全部笔记本，排除 1 篇笔记。'), findsOneWidget);
    expect((await db.searchNotes('alpha', {})).single.id, alpha.id);
    expect(
        (await state.search('alpha')).map((n) => n.id), isEmpty);

    await tapRow('beta');
    expect(state.searchScope, {life.id});
    expect(value('work'), isFalse);
    expect(find.text('alpha'), findsNothing);

    await tapRow('work');
    expect(state.searchScope, isEmpty);
    expect(state.searchNoteExclusions, isEmpty);
    expect(value('work'), isTrue);

    await expand('work');
    expect(value('alpha'), isTrue);
    expect(value('beta'), isTrue);

    await tapRow('work');
    expect(value('work'), isFalse);
    expect(value('alpha'), isFalse);
    expect(tester.widget<CheckboxListTile>(row('alpha')).onChanged, isNull);
  });
}