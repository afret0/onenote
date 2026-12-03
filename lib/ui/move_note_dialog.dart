import 'package:flutter/material.dart';

import '../data/app_db.dart';
import '../state/app_state.dart';
import 'theme.dart';
import 'widgets.dart';

class MoveNotesRequest {
  const MoveNotesRequest(this.noteIds, this.notebookId);

  final List<String> noteIds;
  final String notebookId;
}

Future<MoveNotesRequest?> showMoveNoteDialog(
  BuildContext context, {
  required AppState state,
  required Note note,
}) async {
  final notes = await state.db.listNotes(notebookId: note.notebookId);
  if (!context.mounted) {
    return null;
  }
  return showDialog<MoveNotesRequest>(
    context: context,
    builder: (context) =>
        _MoveNoteDialog(state: state, note: note, notes: notes),
  );
}

class _MoveNoteDialog extends StatefulWidget {
  const _MoveNoteDialog(
      {required this.state, required this.note, required this.notes});

  final AppState state;
  final Note note;
  final List<Note> notes;

  @override
  State<_MoveNoteDialog> createState() => _MoveNoteDialogState();
}

class _MoveNoteDialogState extends State<_MoveNoteDialog> {
  late final Set<String> _selected = {widget.note.id};
  String? _targetId;

  bool get _canMove =>
      _selected.isNotEmpty &&
      _targetId != null &&
      _targetId != widget.note.notebookId;

  void _submit() {
    if (!_canMove) {
      return;
    }
    final ids = widget.notes
        .where((n) => _selected.contains(n.id))
        .map((n) => n.id)
        .toList();
    Navigator.of(context).pop(MoveNotesRequest(ids, _targetId!));
  }

  @override
  Widget build(BuildContext context) {
    final t = inkOf(context);
    final sourceName = widget.state.notebookName(widget.note.notebookId);
    return Dialog(
      backgroundColor: t.surface,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460, maxHeight: 560),
        child: Padding(
          padding: const EdgeInsets.all(spaceMd),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('移动笔记',
                  style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: spaceXs),
              Text(
                '勾选「$sourceName」中要移动的笔记，再选择目标笔记本。',
                style: Theme.of(context)
                    .textTheme
                    .labelMedium
                    ?.copyWith(color: t.inkMuted),
              ),
              const SizedBox(height: spaceSm),
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _sectionLabel('选择笔记（已选 ${_selected.length} 篇）'),
                      const SizedBox(height: spaceXs),
                      Material(
                        color: t.surfaceAlt,
                        borderRadius: BorderRadius.circular(radiusMd),
                        clipBehavior: Clip.antiAlias,
                        child: Column(
                          children: [
                            for (final note in widget.notes)
                              _noteRow(note),
                          ],
                        ),
                      ),
                      const SizedBox(height: spaceMd),
                      _sectionLabel('移动到'),
                      const SizedBox(height: spaceXs),
                      for (final notebook in widget.state.notebooks)
                        _targetRow(notebook),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: spaceMd),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('取消'),
                  ),
                  const SizedBox(width: spaceSm),
                  FilledButton(
                    onPressed: _canMove ? _submit : null,
                    child: const Text('移动'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _sectionLabel(String text) {
    final t = inkOf(context);
    return Text(
      text,
      style: Theme.of(context)
          .textTheme
          .labelMedium
          ?.copyWith(color: t.inkMuted),
    );
  }

  Widget _noteRow(Note note) {
    final t = inkOf(context);
    final locked = widget.state.isNoteLocked(note.id);
    return CheckboxListTile(
      value: _selected.contains(note.id),
      onChanged: locked
          ? null
          : (checked) {
              setState(() {
                if (checked == true) {
                  _selected.add(note.id);
                } else {
                  _selected.remove(note.id);
                }
              });
            },
      dense: true,
      title: Row(
        children: [
          if (locked) ...[
            Icon(Icons.lock_outline, size: 14, color: t.inkMuted),
            const SizedBox(width: spaceXs),
          ],
          Expanded(
            child: Text(
              noteDisplayTitle(note),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context)
                  .textTheme
                  .bodyMedium
                  ?.copyWith(color: locked ? t.inkMuted : t.ink),
            ),
          ),
        ],
      ),
      controlAffinity: ListTileControlAffinity.trailing,
      contentPadding: const EdgeInsets.only(left: spaceMd, right: spaceSm),
    );
  }

  Widget _targetRow(Notebook notebook) {
    final t = inkOf(context);
    final isSource = notebook.id == widget.note.notebookId;
    final selected = _targetId == notebook.id;
    final locked = widget.state.isNotebookLocked(notebook.id);
    final dot = Color(notebook.color);
    return AnimatedContainer(
      duration: motionFast,
      curve: motionCurve,
      margin: const EdgeInsets.only(bottom: 2),
      decoration: BoxDecoration(
        color: selected ? t.surfaceAlt : Colors.transparent,
        borderRadius: BorderRadius.circular(radiusMd),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(radiusMd),
          mouseCursor: isSource
              ? SystemMouseCursors.basic
              : SystemMouseCursors.click,
          overlayColor:
              WidgetStatePropertyAll(t.ink.withValues(alpha: 0.05)),
          onTap: isSource
              ? null
              : () => setState(() => _targetId = notebook.id),
          child: Stack(
            children: [
              if (selected)
                Positioned(
                  left: 4,
                  top: 0,
                  bottom: 0,
                  child: Center(
                    child: Container(
                      width: 3,
                      height: 20,
                      decoration: BoxDecoration(
                        color: dot,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                child: Row(
                  children: [
                    Container(
                      width: 10,
                      height: 10,
                      margin: const EdgeInsets.symmetric(horizontal: 4),
                      decoration:
                          BoxDecoration(color: dot, shape: BoxShape.circle),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        notebook.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style:
                            Theme.of(context).textTheme.bodyMedium?.copyWith(
                                  fontWeight: selected
                                      ? FontWeight.w600
                                      : FontWeight.w400,
                                  color: isSource
                                      ? t.inkFaint
                                      : (selected ? t.ink : t.inkMuted),
                                ),
                      ),
                    ),
                    if (isSource) ...[
                      const SizedBox(width: spaceXs),
                      Text('当前',
                          style: Theme.of(context)
                              .textTheme
                              .labelSmall
                              ?.copyWith(color: t.inkFaint)),
                    ],
                    if (locked) ...[
                      const SizedBox(width: spaceXs),
                      Icon(Icons.lock_outline, size: 14, color: t.inkMuted),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}