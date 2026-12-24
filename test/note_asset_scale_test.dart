import 'dart:io';
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onenote/data/app_db.dart';
import 'package:onenote/state/app_state.dart';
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

  Finder image() => find.descendant(
      of: find.byType(MarkdownView), matching: find.byType(Image));

  Finder handles() => find.descendant(
      of: find.byType(MarkdownView),
      matching: find.byWidgetPredicate(
          (w) => w is MouseRegion && w.cursor == SystemMouseCursors.resizeColumn));

  double imageWidth(WidgetTester tester) {
    final f = image();
    if (f.evaluate().isEmpty) {
      return 0;
    }
    return tester.getSize(f).width;
  }

  Future<void> settleImage(WidgetTester tester, double min) async {
    for (var i = 0; i < 40 && imageWidth(tester) < min; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await tester.pump();
    }
  }

  testWidgets('natural image scales with note column width', (tester) async {
    tester.view.physicalSize = const Size(1600, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final dir = Directory.systemTemp.createTempSync('onenote_asset_scale');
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
    late String id;
    late AppState ready;
    await tester.runAsync(() async {
      final work = await db.createNotebook('工作');
      now += 1000;
      await state.init();
      ready = state;
      id = await state.attachments!.save(await pngBytes(400, 300), 'pic.png');
      now += 1000;
    });
    final content = '![pic.png](onenote-asset://$id)';
    Widget view(double column) => MaterialApp(
          theme: buildInkTheme(Brightness.dark),
          home: Scaffold(
            body: Center(
              child: MarkdownView(
                content: content,
                attachments: ready.attachments,
                columnWidth: column,
                assetWidths: const {},
                onAssetResize: (_, __) {},
              ),
            ),
          ),
        );
    await tester.runAsync(() async {
      await tester.pumpWidget(view(noteTextColumnWidth));
      await tester.pump();
      await settleImage(tester, 1);
    });
    expect(imageWidth(tester), closeTo(400, 1));

    await tester.runAsync(() async {
      await tester.pumpWidget(view(noteTextColumnWidth * 1.5));
      await tester.pump();
      await settleImage(tester, 500);
    });
    expect(imageWidth(tester), closeTo(600, 1));
  });

  testWidgets('recorded width scales and drag writes base back',
      (tester) async {
    tester.view.physicalSize = const Size(1600, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final dir = Directory.systemTemp.createTempSync('onenote_asset_scale_rec');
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
    late String id;
    await tester.runAsync(() async {
      final work = await db.createNotebook('工作');
      now += 1000;
      await state.init();
      id = await state.attachments!.save(await pngBytes(400, 300), 'pic.png');
      now += 1000;
    });
    final content = '![pic.png](onenote-asset://$id)';
    double? recorded;
    Widget view(double column) => MaterialApp(
          theme: buildInkTheme(Brightness.dark),
          home: Scaffold(
            body: Center(
              child: MarkdownView(
                content: content,
                attachments: state.attachments,
                columnWidth: column,
                assetWidths: {id: 400.0},
                onAssetResize: (_, w) => recorded = w,
              ),
            ),
          ),
        );
    final scale = 1.5;
    await tester.runAsync(() async {
      await tester.pumpWidget(view(noteTextColumnWidth * scale));
      await tester.pump();
      await settleImage(tester, 1);
    });
    expect(imageWidth(tester), closeTo(400 * scale, 1));

    final right = handles().first;
    final start = tester.getCenter(right);
    final gesture = await tester.startGesture(start);
    await gesture.moveBy(const Offset(20, 0));
    await gesture.moveBy(const Offset(60, 0));
    await gesture.up();
    await tester.pump();
    expect(recorded, isNotNull);
    expect(recorded!, closeTo((400 * scale + 60) / scale, 1));
  });
}