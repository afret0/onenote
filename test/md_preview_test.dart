import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onenote/data/app_db.dart';
import 'package:onenote/state/app_state.dart';
import 'package:onenote/ui/home_page.dart';
import 'package:onenote/ui/markdown_preview.dart';
import 'package:onenote/ui/markdown_view.dart';
import 'package:onenote/ui/theme.dart';

void main() {
  Future<(AppDb, AppState, Note, String)> seed(
      WidgetTester tester, String Function(String id) content,
      {String? mdBody, String name = 'plan.md'}) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final dir = Directory.systemTemp.createTempSync('onenote_md_preview');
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
    late String mdId;
    await tester.runAsync(() async {
      final work = await db.createNotebook('工作');
      now += 1000;
      await state.init();
      mdId = await state.attachments!.save(
          Uint8List.fromList(
              utf8.encode(mdBody ?? '# 方案\n\n第一段内容。\n\n第二段内容。')),
          name);
      now += 1000;
      note = await db.createNote(work.id,
          title: '附件笔记', content: content(mdId));
      await state.refresh();
      await state.openNote(note.id);
      await tester.pumpWidget(MaterialApp(
        theme: buildInkTheme(Brightness.dark),
        home: HomePage(state: state),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await tester.pump();
    });
    return (db, state, note, mdId);
  }

  Finder mdLink(String name) => find.descendant(
      of: find.byType(MarkdownView),
      matching: find.byWidgetPredicate((w) =>
          w is Text &&
          w.textSpan != null &&
          w.textSpan!.toPlainText().contains(name)));

  Finder preview() => find.descendant(
      of: find.byType(MarkdownView),
      matching: find.byType(MarkdownPreview));

  Finder resizeHandles() => find.descendant(
      of: find.byType(MarkdownView),
      matching: find.byWidgetPredicate(
          (w) => w is MouseRegion && w.cursor == SystemMouseCursors.resizeColumn));

  Future<void> openMenu(WidgetTester tester, String name) async {
    final topLeft = tester.getTopLeft(mdLink(name));
    await tester.tapAt(topLeft + const Offset(30, 10),
        buttons: kSecondaryButton);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  Future<void> tapMenu(WidgetTester tester, String label) async {
    await tester.tap(find.text(label));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
  }

  Future<void> waitPreviewLoaded(WidgetTester tester) async {
    await tester.runAsync(() async {
      for (var i = 0; i < 40; i++) {
        final inner = find.descendant(
            of: preview(), matching: find.byType(MarkdownView));
        if (inner.evaluate().isNotEmpty) {
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 25));
        await tester.pump();
      }
    });
    await tester.pump();
  }

  Future<void> remount(
      WidgetTester tester, AppDb db, AppState state, String noteId) async {
    await tester.runAsync(() async {
      await state.init();
      await state.openNote(noteId);
      await tester.pumpWidget(MaterialApp(
        theme: buildInkTheme(Brightness.dark),
        home: HomePage(state: state),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await tester.pump();
    });
  }

  testWidgets('md defaults collapsed and toggle persists across restart',
      (tester) async {
    final (db, state, note, mdId) = await seed(
        tester, (id) => 'before\n\n[plan.md](onenote-asset://$id)\n\nafter');
    expect(tester.getSize(preview()).height, 0);
    expect(mdLink('plan.md'), findsOneWidget);
    expect(resizeHandles(), findsNothing);

    await openMenu(tester, 'plan.md');
    expect(find.text('展开'), findsOneWidget);
    expect(find.text('收起'), findsNothing);
    await tapMenu(tester, '展开');
    await waitPreviewLoaded(tester);
    expect(tester.getSize(preview()).height, greaterThan(0));
    expect(
        find.descendant(
            of: preview(),
            matching: find.text('第一段内容。', findRichText: true)),
        findsOneWidget);
    expect(resizeHandles(), findsNWidgets(2));
    expect(state.mdCollapsed[mdId], false);
    await tester.runAsync(() async {
      expect(await db.getSetting('${AppDb.mdCollapsedPrefix}$mdId'), '0');
    });

    await openMenu(tester, 'plan.md');
    expect(find.text('收起'), findsOneWidget);
    await tapMenu(tester, '收起');
    expect(tester.getSize(preview()).height, 0);
    expect(resizeHandles(), findsNothing);
    expect(state.mdCollapsed[mdId], true);
    await tester.runAsync(() async {
      expect(await db.getSetting('${AppDb.mdCollapsedPrefix}$mdId'), '1');
    });

    final state2 = AppState(db);
    addTearDown(state2.dispose);
    await remount(tester, db, state2, note.id);
    expect(state2.mdCollapsed[mdId], true);
    expect(tester.getSize(preview()).height, 0);

    await openMenu(tester, 'plan.md');
    await tapMenu(tester, '展开');
    await waitPreviewLoaded(tester);
    expect(tester.getSize(preview()).height, greaterThan(0));
    final state3 = AppState(db);
    addTearDown(state3.dispose);
    await remount(tester, db, state3, note.id);
    expect(state3.mdCollapsed[mdId], false);
    await waitPreviewLoaded(tester);
    expect(resizeHandles(), findsNWidgets(2));
  });

  testWidgets('expanded md flows full height without inner scroll',
      (tester) async {
    final long = List.generate(80, (i) => '段落 $i 的内容行。').join('\n\n');
    final (_, _, _, _) = await seed(
        tester, (id) => '[long.md](onenote-asset://$id)',
        mdBody: long, name: 'long.md');
    await openMenu(tester, 'long.md');
    await tapMenu(tester, '展开');
    await waitPreviewLoaded(tester);
    expect(tester.getSize(preview()).height, greaterThan(1500));
    expect(
        find.descendant(of: preview(), matching: find.byType(Scrollable)),
        findsNothing);
  });

  testWidgets('touch tap on md link opens the attachment menu',
      (tester) async {
    final (_, state, _, mdId) = await seed(
        tester, (id) => '[plan.md](onenote-asset://$id)');
    final topLeft = tester.getTopLeft(mdLink('plan.md'));
    await tester.tapAt(topLeft + const Offset(30, 10));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('展开'), findsOneWidget);
    await tapMenu(tester, '展开');
    await waitPreviewLoaded(tester);
    expect(state.mdCollapsed[mdId], false);
    expect(tester.getSize(preview()).height, greaterThan(0));
  });

  testWidgets('preview card stays within the note text column',
      (tester) async {
    final (_, _, _, _) = await seed(
        tester, (id) => 'before\n\n[plan.md](onenote-asset://$id)\n\nafter');
    await openMenu(tester, 'plan.md');
    await tapMenu(tester, '展开');
    await waitPreviewLoaded(tester);
    final bodyLeft = tester.getTopLeft(find.descendant(
        of: find.byType(MarkdownView),
        matching: find.text('before', findRichText: true))).dx;
    final cardRect = tester.getRect(preview());
    expect(cardRect.width, lessThanOrEqualTo(noteTextColumnWidth + 1));
    expect((cardRect.left - bodyLeft).abs(), lessThan(2));
  });

  testWidgets('preview sits on its own line in wide panes', (tester) async {
    final (_, _, _, _) = await seed(
        tester,
        (id) =>
            'before\n\n[webdav轻量迁移与存储方案.md](onenote-asset://$id)\n\nafter',
        name: 'webdav轻量迁移与存储方案.md');
    tester.view.physicalSize = const Size(2400, 1000);
    tester.view.devicePixelRatio = 1.0;
    await tester.pump();
    await openMenu(tester, 'webdav轻量迁移与存储方案.md');
    await tapMenu(tester, '展开');
    await waitPreviewLoaded(tester);
    final paraRect =
        tester.getRect(mdLink('webdav轻量迁移与存储方案.md'));
    final bodyLeft = tester.getTopLeft(find.descendant(
        of: find.byType(MarkdownView),
        matching: find.text('before', findRichText: true))).dx;
    final cardRect = tester.getRect(preview());
    expect(cardRect.top, greaterThan(paraRect.top + 20));
    expect((cardRect.left - bodyLeft).abs(), lessThan(2));
  });

  testWidgets('dragging either edge widens the preview card', (tester) async {
    final (db, state, _, mdId) = await seed(
        tester, (id) => 'before\n\n[plan.md](onenote-asset://$id)\n\nafter');
    tester.view.physicalSize = const Size(2400, 1000);
    tester.view.devicePixelRatio = 1.0;
    await tester.pump();
    await openMenu(tester, 'plan.md');
    await tapMenu(tester, '展开');
    await waitPreviewLoaded(tester);
    expect(tester.getSize(preview()).width, noteTextColumnWidth);
    expect(
        (tester.getRect(resizeHandles().first).right -
                tester.getRect(preview()).right)
            .abs(),
        lessThan(2));

    Future<void> dragHandle(double dx, {bool left = false}) async {
      final center = tester
          .getCenter(left ? resizeHandles().last : resizeHandles().first);
      final gesture = await tester.startGesture(center);
      await gesture.moveBy(const Offset(20, 0));
      await tester.pump();
      for (var i = 0; i < 4; i++) {
        await gesture.moveBy(Offset(dx / 4, 0));
        await tester.pump();
      }
      await gesture.up();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }

    await dragHandle(200);
    expect(tester.getSize(preview()).width, noteTextColumnWidth + 200);
    expect(state.assetWidths[mdId], noteTextColumnWidth + 200);
    final cardRight = tester.getRect(preview()).right;
    final rightHandle = tester.getRect(resizeHandles().first);
    expect((rightHandle.right - cardRight).abs(), lessThan(2));
    await tester.runAsync(() async {
      expect(await db.getSetting('${AppDb.assetWidthPrefix}$mdId'),
          '${(noteTextColumnWidth + 200).round()}');
    });

    await dragHandle(-100, left: true);
    expect(tester.getSize(preview()).width, noteTextColumnWidth + 300);
    expect(state.assetWidths[mdId], noteTextColumnWidth + 300);
  });

  testWidgets('md inside md preview stays a plain link', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final dir = Directory.systemTemp.createTempSync('onenote_md_nested');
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
    await tester.runAsync(() async {
      final work = await db.createNotebook('工作');
      now += 1000;
      await state.init();
      final innerId = await state.attachments!.save(
          Uint8List.fromList(utf8.encode('# 内层\n\n内层正文。')), 'inner.md');
      now += 1000;
      final outerId = await state.attachments!.save(
          Uint8List.fromList(utf8.encode(
              '# 外层\n\n[inner.md](onenote-asset://$innerId)')),
          'outer.md');
      now += 1000;
      final note = await db.createNote(work.id,
          title: '嵌套笔记',
          content: '[outer.md](onenote-asset://$outerId)');
      await state.refresh();
      await state.openNote(note.id);
      await tester.pumpWidget(MaterialApp(
        theme: buildInkTheme(Brightness.dark),
        home: HomePage(state: state),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await tester.pump();
    });
    await openMenu(tester, 'outer.md');
    await tapMenu(tester, '展开');
    await waitPreviewLoaded(tester);
    expect(preview(), findsOneWidget);
    expect(
        find.descendant(
            of: preview(),
            matching: find.text('inner.md', findRichText: true)),
        findsOneWidget);
  });
}