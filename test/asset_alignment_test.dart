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

  Future<AppState> seed(WidgetTester tester, double viewWidth) async {
    tester.view.physicalSize = Size(viewWidth, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final dir = Directory.systemTemp.createTempSync('onenote_asset_align');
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
      final work = await db.createNotebook('work');
      now += 1000;
      await state.init();
      final store = state.attachments!;
      final a = await store.save(await pngBytes(900, 400), 'a.png');
      final b = await store.save(await pngBytes(900, 400), 'b.png');
      final c = await store.save(await pngBytes(900, 300), 'c.png');
      final d = await store.save(await pngBytes(400, 300), 'd.png');
      await state.setAssetWidth(d, 500);
      now += 1000;
      final note = await db.createNote(work.id,
          title: 't',
          content: '![a](onenote-asset://$a)\n![b](onenote-asset://$b)\n\n'
              '## 标题\n\n'
              '6213361039901570378  \n![c](onenote-asset://$c)  \n\n'
              '![d](onenote-asset://$d)\n');
      await state.refresh();
      await state.openNote(note.id);
      await tester.pumpWidget(MaterialApp(
        theme: buildInkTheme(Brightness.dark),
        home: HomePage(state: state),
      ));
      final images = find.descendant(
          of: find.byType(MarkdownView), matching: find.byType(Image));
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        await Future<void>.delayed(const Duration(milliseconds: 50));
        if (images.evaluate().length == 4 &&
            List.generate(4, (i) => tester.getSize(images.at(i)).width)
                .every((w) => w > 0)) {
          break;
        }
      }
    });
    return state;
  }

  Finder images() => find.descendant(
      of: find.byType(MarkdownView), matching: find.byType(Image));

  Finder bodyText() => find.descendant(
      of: find.byType(MarkdownView),
      matching: find.byWidgetPredicate((w) =>
          w is Text &&
          w.textSpan != null &&
          w.textSpan!.toPlainText() == '标题'));

  testWidgets('宽屏下纯附件段/含文字段/拖宽图与正文左缘对齐', (tester) async {
    await seed(tester, 2200);
    final heading = tester.getRect(bodyText().first);
    for (var i = 0; i < 3; i++) {
      final r = tester.getRect(images().at(i));
      expect((r.left - heading.left).abs(), lessThan(0.5),
          reason: 'image $i left ${r.left} vs body ${heading.left}');
    }
    expect(tester.getSize(images().at(0)).width, greaterThan(684),
        reason: '宽图仍可向右超出正文列');
    final pane = tester.getRect(find.byType(MarkdownView));
    final resized = tester.getRect(images().at(3));
    expect((resized.center.dx - pane.center.dx).abs(), lessThan(1.0),
        reason: '拖宽后的图自动居中');
  });

  testWidgets('窄内容区下左缘同样一致', (tester) async {
    await seed(tester, 1400);
    final heading = tester.getRect(bodyText().first);
    for (var i = 0; i < 3; i++) {
      final r = tester.getRect(images().at(i));
      expect((r.left - heading.left).abs(), lessThan(0.5));
    }
    final pane = tester.getRect(find.byType(MarkdownView));
    final resized = tester.getRect(images().at(3));
    expect((resized.center.dx - pane.center.dx).abs(), lessThan(1.0));
  });
}