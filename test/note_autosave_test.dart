import 'package:flutter_test/flutter_test.dart';
import 'package:onenote/ui/note_autosave.dart';

void main() {
  testWidgets('quiet typing saves after the debounce window', (tester) async {
    var saves = 0;
    final autosave = NoteAutosave(() async => saves++);
    addTearDown(autosave.dispose);
    autosave.poke();
    await tester.pump(const Duration(milliseconds: 799));
    expect(saves, 0);
    await tester.pump(const Duration(milliseconds: 1));
    expect(saves, 1);
  });

  testWidgets('continuous typing cannot postpone the save past maxWait',
      (tester) async {
    var saves = 0;
    final autosave = NoteAutosave(() async => saves++);
    addTearDown(autosave.dispose);
    autosave.poke();
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 600));
      autosave.poke();
      expect(saves, 0);
    }
    await tester.pump(const Duration(milliseconds: 200));
    expect(saves, 1);
  });

  testWidgets('deadline re-arms after a maxWait save', (tester) async {
    var saves = 0;
    final autosave = NoteAutosave(() async => saves++);
    addTearDown(autosave.dispose);
    for (var i = 0; i < 18; i++) {
      autosave.poke();
      await tester.pump(const Duration(milliseconds: 600));
    }
    expect(saves, 2);
  });

  testWidgets('cancel stops both pending timers', (tester) async {
    var saves = 0;
    final autosave = NoteAutosave(() async => saves++);
    addTearDown(autosave.dispose);
    autosave.poke();
    await tester.pump(const Duration(milliseconds: 400));
    autosave.cancel();
    await tester.pump(const Duration(seconds: 10));
    expect(saves, 0);
    autosave.poke();
    await tester.pump(const Duration(milliseconds: 800));
    expect(saves, 1);
  });
}