import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onenote/data/app_db.dart';
import 'package:onenote/state/app_state.dart';
import 'package:onenote/ui/home_page.dart';
import 'package:onenote/ui/markdown_view.dart';
import 'package:onenote/ui/theme.dart';

void main() {
  Future<Uint8List> pngBytes(int w, int h) async {
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    canvas.drawRect(Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
        ui.Paint()..color = const ui.Color(0xFF7719AA));
    final image = await recorder.endRecording().toImage(w, h);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    return data!.buffer.asUint8List();
  }

  Future<(AppDb, AppState, Note, String)> seed(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final dir = Directory.systemTemp.createTempSync('onenote_asset_resize');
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
    late String imageId;
    await tester.runAsync(() async {
      final bytes = await pngBytes(400, 300);
      final work = await db.createNotebook('工作');
      now += 1000;
      await state.init();
      imageId = await state.attachments!.save(bytes, 'pic.png');
      now += 1000;
      note = await db.createNote(work.id,
          title: '附件笔记',
          content: 'before text\n\n'
              '![pic.png](onenote-asset://$imageId)\n\n'
              'middle text');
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
      await tester.pump(const Duration(milliseconds: 300));
      final image = find.descendant(
          of: find.byType(MarkdownView), matching: find.byType(Image));
      for (var i = 0; i < 20 && tester.getSize(image).width == 0; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
        await tester.pump();
      }
    });
    return (db, state, note, imageId);
  }

  Finder inlineImage() => find.descendant(
      of: find.byType(MarkdownView), matching: find.byType(Image));

  Finder resizeHandles() => find.descendant(
      of: find.byType(MarkdownView),
      matching: find.byWidgetPredicate(
          (w) => w is MouseRegion && w.cursor == SystemMouseCursors.resizeColumn));

  Finder paragraph(String text) => find.descendant(
      of: find.byType(MarkdownView),
      matching: find.byWidgetPredicate((w) =>
          w is Text &&
          w.textSpan != null &&
          w.textSpan!.toPlainText().contains(text)));

  Finder columnBox(String text) => find
      .ancestor(of: paragraph(text), matching: find.byType(ConstrainedBox))
      .first;

  Future<void> dragHandle(WidgetTester tester, double dx,
      {bool left = false}) async {
    final center =
        tester.getCenter(left ? resizeHandles().last : resizeHandles().first);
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

  testWidgets('drag widens image past text column and persists',
      (tester) async {
    final (db, state, _, imageId) = await seed(tester);
    expect(tester.getSize(inlineImage()).width, 400);
    expect(tester.getSize(columnBox('middle text')).width, 732);

    await dragHandle(tester, 300);
    expect(tester.getSize(inlineImage()).width, 700);
    expect(tester.getSize(columnBox('middle text')).width, 732);
    expect(state.assetWidths[imageId], 700);
    await tester.runAsync(() async {
      expect(await db.getSetting('${AppDb.assetWidthPrefix}$imageId'), '700');
    });

    final state2 = AppState(db);
    addTearDown(state2.dispose);
    await tester.runAsync(() async {
      await state2.init();
      await state2.openNote(state.openNoteId!);
      await tester.pumpWidget(MaterialApp(
        theme: buildInkTheme(Brightness.dark),
        home: HomePage(state: state2),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await tester.pump();
      for (var i = 0; i < 20 && tester.getSize(inlineImage()).width == 0; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
        await tester.pump();
      }
    });
    expect(state2.assetWidths[imageId], 700);
    expect(tester.getSize(inlineImage()).width, 700);
  });

  testWidgets('left edge drag mirrors right edge and persists',
      (tester) async {
    final (db, state, _, imageId) = await seed(tester);
    expect(resizeHandles(), findsNWidgets(2));
    await dragHandle(tester, -300, left: true);
    expect(tester.getSize(inlineImage()).width, 700);
    expect(state.assetWidths[imageId], 700);
    await tester.runAsync(() async {
      expect(await db.getSetting('${AppDb.assetWidthPrefix}$imageId'), '700');
    });
    await dragHandle(tester, 1000, left: true);
    expect(state.assetWidths[imageId], 320);
    expect(tester.getSize(inlineImage()).width, 320);
  });

  testWidgets('drag left clamps at 320 and window shrink clamps display only',
      (tester) async {
    final (_, state, _, imageId) = await seed(tester);
    await dragHandle(tester, 300);
    expect(state.assetWidths[imageId], 700);

    await dragHandle(tester, -1000);
    expect(state.assetWidths[imageId], 320);
    expect(tester.getSize(inlineImage()).width, 320);

    await dragHandle(tester, 300);
    expect(state.assetWidths[imageId], 620);
    tester.view.physicalSize = const Size(1000, 900);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    final shrunkAvail = tester.getSize(find.byType(MarkdownView)).width;
    expect(shrunkAvail, lessThan(620));
    expect(tester.getSize(inlineImage()).width, shrunkAvail - 48,
        reason: '左对齐后拖宽上限扣两侧 gutter');
    expect(state.assetWidths[imageId], 620);
    tester.view.physicalSize = const Size(1400, 900);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.getSize(inlineImage()).width, 620);
  });
}