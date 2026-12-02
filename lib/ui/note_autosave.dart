import 'dart:async';

class NoteAutosave {
  NoteAutosave(
    this._onSave, {
    this.debounce = const Duration(milliseconds: 800),
    this.maxWait = const Duration(seconds: 5),
  });

  final Future<void> Function() _onSave;
  final Duration debounce;
  final Duration maxWait;
  Timer? _debounceTimer;
  Timer? _deadlineTimer;

  void poke() {
    _debounceTimer?.cancel();
    _debounceTimer = Timer(debounce, _fire);
    _deadlineTimer ??= Timer(maxWait, _fire);
  }

  void cancel() {
    _debounceTimer?.cancel();
    _debounceTimer = null;
    _deadlineTimer?.cancel();
    _deadlineTimer = null;
  }

  void dispose() => cancel();

  void _fire() {
    cancel();
    _onSave();
  }
}