import 'dart:io';

// ignore: implementation_imports
import 'package:desktop_drop/src/native_transport.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onenote/data/app_db.dart';
import 'package:onenote/state/app_state.dart';
import 'package:onenote/ui/note_view.dart';
import 'package:onenote/ui/theme.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('editor selection highlight hugs text, not the whole line',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    NativeTransport.debugOverride = NativeTransport.testing()
      ..invokeHandler = (call) async {
        if (call.method == 'initialize') {
          return {'view': (call.arguments as Map)['view']};
        }
        return null;
      };
    addTearDown(() => NativeTransport.debugOverride = null);
    final supportDir =
        Directory.systemTemp.createTempSync('onenote_sel_width');
    addTearDown(() => supportDir.deleteSync(recursive: true));
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => supportDir.path,
    );
    final db = AppDb(NativeDatabase.memory());
    final state = AppState(db);
    addTearDown(() async {
      state.dispose();
      await tester.pump(const Duration(milliseconds: 20));
      await db.close();
    });

    const content =
        '## wall\nroot@wall.kekeyuyin.com\n0bHMtcnByeC12\n\n## wall-2\n';
    const word = '0bHMtcnByeC12';
    final start = content.indexOf(word);
    final end = start + word.length;
    late Note note;
    await tester.runAsync(() async {
      final notebook = await db.createNotebook('work');
      note = await db.createNote(notebook.id, title: 't', content: content);
      await state.init();
    });

    await tester.pumpWidget(MaterialApp(
      theme: buildInkTheme(Brightness.dark),
      home: Scaffold(
        body: NoteView(
          state: state,
          noteId: note.id,
          showBack: false,
          onBack: () {},
        ),
      ),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.edit_outlined));
    await tester.pumpAndSettle();

    final ed = tester.allRenderObjects
        .whereType<RenderEditable>()
        .firstWhere((r) => r.text?.toPlainText() == content);
    final rStart = ed.getLocalRectForCaret(TextPosition(offset: start));
    final rEnd = ed.getLocalRectForCaret(TextPosition(offset: end));
    final gStart = ed.localToGlobal(rStart.centerLeft);
    final gEnd = ed.localToGlobal(rEnd.centerLeft);
    final mid = Offset((gStart.dx + gEnd.dx) / 2, gStart.dy);

    await tester.tapAt(mid);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tapAt(mid);
    await tester.pump(const Duration(milliseconds: 350));

    final controller = tester
        .widgetList<TextField>(find.byType(TextField))
        .firstWhere((f) => f.expands)
        .controller!;
    expect(content.substring(
        controller.selection.start, controller.selection.end), word);
    final wordBoxes = ed.getBoxesForSelection(controller.selection);
    expect(wordBoxes.length, 1);
    expect(wordBoxes.single.right, lessThanOrEqualTo(rEnd.left + 4));

    await tester.tapAt(Offset(gStart.dx + 1, gStart.dy - 60));
    await tester.pump(const Duration(milliseconds: 350));
    final from = Offset(gStart.dx + 1, gStart.dy);
    final to = Offset(gEnd.dx - 1, gStart.dy + 22);
    final gesture = await tester.startGesture(from);
    await tester.pump(const Duration(milliseconds: 100));
    for (var i = 1; i <= 10; i++) {
      await gesture.moveTo(Offset.lerp(from, to, i / 10)!);
      await tester.pump(const Duration(milliseconds: 16));
    }
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 350));
    expect(content.substring(
        controller.selection.start, controller.selection.end), '$word\n');
    final lineBoxes = ed.getBoxesForSelection(controller.selection);
    expect(lineBoxes.length, 1);
    expect(lineBoxes.single.right, lessThanOrEqualTo(rEnd.left + 4));
    expect(lineBoxes.single.right, lessThan(ed.size.width / 2));
    debugDefaultTargetPlatformOverride = null;
  });
}