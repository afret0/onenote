import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onenote/data/app_db.dart';
import 'package:onenote/state/app_state.dart';
import 'package:onenote/ui/home_page.dart';
import 'package:onenote/ui/markdown_view.dart';
import 'package:onenote/ui/pdf_inline.dart';
import 'package:onenote/ui/theme.dart';

void main() {
  Future<(AppDb, AppState, Note, String)> seed(
      WidgetTester tester, String Function(String id) content) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final dir = Directory.systemTemp.createTempSync('onenote_pdf_collapse');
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
    late String pdfId;
    await tester.runAsync(() async {
      final work = await db.createNotebook('工作');
      now += 1000;
      await state.init();
      pdfId = await state.attachments!
          .save(Uint8List.fromList(utf8.encode('%PDF-1.4 test')), 'doc.pdf');
      now += 1000;
      note = await db.createNote(work.id,
          title: '附件笔记', content: content(pdfId));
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
    return (db, state, note, pdfId);
  }

  Finder pdfLink() => find.descendant(
      of: find.byType(MarkdownView),
      matching: find.byWidgetPredicate((w) =>
          w is Text &&
          w.textSpan != null &&
          w.textSpan!.toPlainText().contains('doc.pdf')));

  Finder inlinePdf() => find.descendant(
      of: find.byType(MarkdownView), matching: find.byType(PdfInline));

  double pdfHeight(WidgetTester tester) => tester.getSize(inlinePdf()).height;

  Finder resizeHandles() => find.descendant(
      of: find.byType(MarkdownView),
      matching: find.byWidgetPredicate(
          (w) => w is MouseRegion && w.cursor == SystemMouseCursors.resizeColumn));

  Future<void> openMenu(WidgetTester tester) async {
    final topLeft = tester.getTopLeft(pdfLink());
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

  testWidgets('pdf defaults collapsed and toggle persists across restart',
      (tester) async {
    final (db, state, note, pdfId) = await seed(
        tester, (id) => 'before\n\n[doc.pdf](onenote-asset://$id)\n\nafter');
    expect(pdfHeight(tester), 0);
    expect(pdfLink(), findsOneWidget);
    expect(resizeHandles(), findsNothing);

    await openMenu(tester);
    expect(find.text('展开'), findsOneWidget);
    expect(find.text('收起'), findsNothing);
    await tapMenu(tester, '展开');
    expect(pdfHeight(tester), greaterThan(0));
    expect(resizeHandles(), findsNWidgets(2));
    expect(state.pdfCollapsed[pdfId], false);
    await tester.runAsync(() async {
      expect(await db.getSetting('${AppDb.pdfCollapsedPrefix}$pdfId'), '0');
    });

    await openMenu(tester);
    expect(find.text('收起'), findsOneWidget);
    await tapMenu(tester, '收起');
    expect(pdfHeight(tester), 0);
    expect(resizeHandles(), findsNothing);
    expect(state.pdfCollapsed[pdfId], true);
    await tester.runAsync(() async {
      expect(await db.getSetting('${AppDb.pdfCollapsedPrefix}$pdfId'), '1');
    });

    final state2 = AppState(db);
    addTearDown(state2.dispose);
    await remount(tester, db, state2, note.id);
    expect(state2.pdfCollapsed[pdfId], true);
    expect(pdfHeight(tester), 0);

    await openMenu(tester);
    await tapMenu(tester, '展开');
    expect(pdfHeight(tester), greaterThan(0));
    final state3 = AppState(db);
    addTearDown(state3.dispose);
    await remount(tester, db, state3, note.id);
    expect(state3.pdfCollapsed[pdfId], false);
    expect(resizeHandles(), findsNWidgets(2));
  });

  testWidgets('image context menu has no collapse item', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final dir = Directory.systemTemp.createTempSync('onenote_pdf_collapse_img');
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
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder);
      canvas.drawRect(const Rect.fromLTWH(0, 0, 40, 30),
          ui.Paint()..color = const ui.Color(0xFF7719AA));
      final image = await recorder.endRecording().toImage(40, 30);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      final work = await db.createNotebook('工作');
      now += 1000;
      await state.init();
      final imageId =
          await state.attachments!.save(data!.buffer.asUint8List(), 'pic.png');
      now += 1000;
      final note = await db.createNote(work.id,
          title: '图片笔记',
          content: 'before\n\n![pic.png](onenote-asset://$imageId)');
      await state.refresh();
      await state.openNote(note.id);
      await tester.pumpWidget(MaterialApp(
        theme: buildInkTheme(Brightness.dark),
        home: HomePage(state: state),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await tester.pump();
      for (var i = 0; i < 20; i++) {
        final img = find.descendant(
            of: find.byType(MarkdownView), matching: find.byType(Image));
        if (tester.getSize(img).width > 0) {
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 50));
        await tester.pump();
      }
    });
    final img = find.descendant(
        of: find.byType(MarkdownView), matching: find.byType(Image));
    await tester.tap(img, buttons: kSecondaryButton);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('另存为'), findsOneWidget);
    expect(find.text('展开'), findsNothing);
    expect(find.text('收起'), findsNothing);
  });
}