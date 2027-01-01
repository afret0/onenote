import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onenote/data/app_db.dart';
import 'package:onenote/state/app_state.dart';
import 'package:onenote/ui/conflict_panel.dart';
import 'package:onenote/ui/theme.dart';

class _Seeded {
  const _Seeded(this.db, this.state, this.note);

  final AppDb db;
  final AppState state;
  final Note note;
}

class _Part {
  const _Part(this.text, this.bg);

  final String text;
  final Color? bg;
}

List<_Part> _flatten(InlineSpan root) {
  final parts = <_Part>[];
  void visit(InlineSpan span, TextStyle? parent) {
    final style =
        span.style == null ? parent : (parent?.merge(span.style) ?? span.style);
    if (span is TextSpan) {
      final text = span.text;
      if (text != null && text.isNotEmpty) {
        parts.add(_Part(text, style?.backgroundColor));
      }
      for (final child in span.children ?? const <InlineSpan>[]) {
        visit(child, style);
      }
    }
  }

  visit(root, null);
  return parts;
}

Future<_Seeded> _seed(WidgetTester tester,
    {required List<Map<String, dynamic>> segments,
    required String remoteContent}) async {
  final dir = Directory.systemTemp.createTempSync('onenote_conflict_test');
  addTearDown(() => dir.deleteSync(recursive: true));
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
    const MethodChannel('plugins.flutter.io/path_provider'),
    (call) async => dir.path,
  );
  var now = 1700000000000;
  final db = AppDb(NativeDatabase.memory(), clock: () => now);
  final state = AppState(db);
  addTearDown(() async {
    state.dispose();
    await db.close();
  });
  late Note note;
  await tester.runAsync(() async {
    final nb = await db.createNotebook('工作');
    note = await db.createNote(nb.id, title: '甲', content: 'alpha\nshared');
    now += 1000;
    await db.setConflict(note.id, {
      'remoteMeta': {'deviceName': 'mbp-2023.local', 'updateAt': now},
      'remoteContent': remoteContent,
      'localUpdateAt': now - 500,
      'segments': segments,
    });
  });
  return _Seeded(db, state, note);
}

Future<void> _pumpHost(WidgetTester tester, _Seeded s) async {
  await tester.pumpWidget(MaterialApp(
    theme: buildInkTheme(Brightness.dark),
    home: Scaffold(
      body: Builder(
        builder: (context) => Center(
          child: TextButton(
            onPressed: () =>
                showConflictPanel(context, state: s.state, noteId: s.note.id),
            child: const Text('打开裁决'),
          ),
        ),
      ),
    ),
  ));
  await tester.tap(find.text('打开裁决'));
  await tester.pump();
  for (var i = 0; i < 20; i++) {
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump();
    if (find.byType(ConflictPanel).evaluate().isNotEmpty) {
      break;
    }
  }
  await tester.pumpAndSettle();
  expect(find.byType(ConflictPanel), findsOneWidget);
}

Future<void> _confirm(WidgetTester tester) async {
  await tester.tap(find.text('确认合并'));
  await tester.pump();
  for (var i = 0; i < 40; i++) {
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
    await tester.pump();
    if (find.text('冲突已合并保存').evaluate().isNotEmpty) {
      break;
    }
  }
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('面板高度随内容收缩，短冲突不再固定撑满留大片空白', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final s = await _seed(tester, segments: [
      {'conflict': true, 'local': 'alpha\nshared', 'remote': 'beta\nshared'},
    ], remoteContent: 'beta\nshared');
    await _pumpHost(tester, s);
    final surface = find.byWidgetPredicate((w) =>
        w is ConstrainedBox &&
        w.constraints.maxWidth == 880 &&
        w.constraints.maxHeight == 720);
    final size = tester.getSize(surface);
    expect(size.height, lessThan(420));
    expect(find.text('确认合并'), findsOneWidget);
    expect(find.text('高亮 = 与另一侧不同'), findsOneWidget);
  });

  testWidgets('冲突块高亮与另一侧不同的字符，相同部分保持原样', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final s = await _seed(tester, segments: [
      {'conflict': true, 'local': 'alpha\nshared', 'remote': 'beta\nshared'},
    ], remoteContent: 'beta\nshared');
    await _pumpHost(tester, s);
    final t = inkOf(tester.element(find.byType(ConflictPanel)));
    final texts = find.byType(SelectableText);
    expect(texts, findsNWidgets(2));
    final localParts =
        _flatten(tester.widget<SelectableText>(texts.at(0)).textSpan!);
    final remoteParts =
        _flatten(tester.widget<SelectableText>(texts.at(1)).textSpan!);
    expect(localParts.map((p) => p.text).join(), 'alpha\nshared');
    expect(remoteParts.map((p) => p.text).join(), 'beta\nshared');
    expect(localParts.any((p) => p.bg == t.searchMark), isTrue);
    expect(remoteParts.any((p) => p.bg == t.searchMark), isTrue);
    for (final part in [...localParts, ...remoteParts]) {
      if (part.text.contains('shared')) {
        expect(part.bg, isNot(t.searchMark));
      }
    }
  });

  testWidgets('默认选本机，确认合并保留本机块', (WidgetTester tester) async {
    final s = await _seed(tester, segments: [
      {'conflict': true, 'local': 'alpha\nshared', 'remote': 'beta\nshared'},
    ], remoteContent: 'beta\nshared');
    await _pumpHost(tester, s);
    await _confirm(tester);
    expect(find.text('冲突已合并保存'), findsOneWidget);
    await tester.runAsync(() async {
      final note = await s.db.getNote(s.note.id);
      expect(note.content, 'alpha\nshared');
      expect(await s.db.getConflict(s.note.id), isNull);
    });
  });

  testWidgets('点选远端卡后确认合并写入远端块', (WidgetTester tester) async {
    final s = await _seed(tester, segments: [
      {'conflict': true, 'local': 'alpha\nshared', 'remote': 'beta\nshared'},
    ], remoteContent: 'beta\nshared');
    await _pumpHost(tester, s);
    await tester.tap(find.widgetWithText(MouseRegion, 'mbp-2023.local'));
    await tester.pumpAndSettle();
    await _confirm(tester);
    expect(find.text('冲突已合并保存'), findsOneWidget);
    await tester.runAsync(() async {
      final note = await s.db.getNote(s.note.id);
      expect(note.content, 'beta\nshared');
      expect(await s.db.getConflict(s.note.id), isNull);
    });
  });

  testWidgets('一侧整块删除时显示占位，另一侧全量高亮', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final s = await _seed(tester, segments: [
      {'conflict': true, 'local': '', 'remote': '整段只在远端'},
    ], remoteContent: '整段只在远端');
    await _pumpHost(tester, s);
    final t = inkOf(tester.element(find.byType(ConflictPanel)));
    expect(find.text('（删除了这段内容）'), findsOneWidget);
    final texts = find.byType(SelectableText);
    expect(texts, findsNWidgets(2));
    final remoteParts =
        _flatten(tester.widget<SelectableText>(texts.at(1)).textSpan!);
    expect(remoteParts.map((p) => p.text).join(), '整段只在远端');
    expect(remoteParts.every((p) => p.bg == t.searchMark), isTrue);
  });

  testWidgets('窄屏底部按钮两行排布不溢出，确认合并整行且可合并', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final s = await _seed(tester, segments: [
      {'conflict': true, 'local': 'alpha\nshared', 'remote': 'beta\nshared'},
    ], remoteContent: 'beta\nshared');
    await _pumpHost(tester, s);
    expect(tester.takeException(), isNull);
    final footer = tester.getSize(find.descendant(
        of: find.byType(ConflictPanel), matching: find.byType(LayoutBuilder)));
    final confirm = tester.getRect(find.widgetWithText(FilledButton, '确认合并'));
    final later = tester.getRect(find.widgetWithText(TextButton, '稍后裁决'));
    expect(confirm.right, lessThanOrEqualTo(390 - spaceLg));
    expect(confirm.width, footer.width);
    expect(confirm.top, greaterThanOrEqualTo(later.bottom));
    await _confirm(tester);
    expect(find.text('冲突已合并保存'), findsOneWidget);
  });
}