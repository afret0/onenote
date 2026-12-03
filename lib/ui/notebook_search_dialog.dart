import 'dart:async';

import 'package:flutter/material.dart';

import '../data/app_db.dart';
import '../state/app_state.dart';
import 'theme.dart';
import 'widgets.dart';

Future<Note?> showNotebookSearch(
  BuildContext context, {
  required AppState state,
  required Notebook notebook,
}) {
  return showDialog<Note>(
    context: context,
    builder: (context) =>
        _NotebookSearchDialog(state: state, notebook: notebook),
  );
}

class _NotebookSearchDialog extends StatefulWidget {
  const _NotebookSearchDialog({required this.state, required this.notebook});

  final AppState state;
  final Notebook notebook;

  @override
  State<_NotebookSearchDialog> createState() => _NotebookSearchDialogState();
}

class _NotebookSearchDialogState extends State<_NotebookSearchDialog> {
  final TextEditingController _controller = TextEditingController();
  final FocusNode _focus = FocusNode();
  Timer? _debounce;
  int _seq = 0;
  List<Note> _hits = [];
  bool _searched = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _focus.requestFocus();
      }
    });
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _onChanged(String value) {
    _debounce?.cancel();
    final query = value.trim();
    if (query.isEmpty) {
      setState(() {
        _hits = [];
        _searched = false;
      });
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 200), () => _run(query));
  }

  Future<void> _run(String query) async {
    final seq = ++_seq;
    final hits =
        await widget.state.search(query, notebookId: widget.notebook.id);
    if (!mounted || seq != _seq) {
      return;
    }
    setState(() {
      _hits = hits;
      _searched = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = inkOf(context);
    return Dialog(
      backgroundColor: t.surface,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460, maxHeight: 480),
        child: Padding(
          padding: const EdgeInsets.all(spaceMd),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                        color: Color(widget.notebook.color),
                        shape: BoxShape.circle),
                  ),
                  const SizedBox(width: spaceSm),
                  Expanded(
                    child: Text(
                      '搜索「${widget.notebook.name}」',
                      style: Theme.of(context).textTheme.titleMedium,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  Semantics(
                    button: true,
                    label: '关闭',
                    child: IconButton(
                      onPressed: () => Navigator.of(context).pop(),
                      icon: Icon(Icons.close, size: 18, color: t.inkMuted),
                      visualDensity: VisualDensity.compact,
                      style: ButtonStyle(
                        mouseCursor: const WidgetStatePropertyAll(
                            SystemMouseCursors.click),
                        overlayColor: WidgetStatePropertyAll(
                            t.ink.withValues(alpha: 0.05)),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: spaceSm),
              TextSelectionTheme(
                data: TextSelectionThemeData(
                  cursorColor: readableOn(
                      Color(widget.notebook.color), t.surface),
                  selectionColor: readableOn(
                          Color(widget.notebook.color), t.surface,
                          ratio: 3)
                      .withValues(alpha: 0.4),
                ),
                child: TextField(
                  controller: _controller,
                  focusNode: _focus,
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: '搜索笔记标题与正文',
                    prefixIcon: const Icon(Icons.search, size: 18),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(radiusMd),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(radiusMd),
                      borderSide: BorderSide(
                        color: readableOn(
                            Color(widget.notebook.color), t.surface),
                        width: 1.5,
                      ),
                    ),
                  ),
                  onChanged: _onChanged,
                  onSubmitted: (value) {
                    final query = value.trim();
                    if (query.isNotEmpty) {
                      _debounce?.cancel();
                      _run(query);
                    }
                  },
                ),
              ),
              const SizedBox(height: spaceSm),
              Flexible(
                child: !_searched
                    ? Padding(
                        padding: const EdgeInsets.all(spaceMd),
                        child: Text(
                          '输入关键词搜索该笔记本；上锁笔记可搜标题，解锁后可搜正文。',
                          style: Theme.of(context)
                              .textTheme
                              .labelMedium
                              ?.copyWith(color: t.inkMuted),
                        ),
                      )
                    : _hits.isEmpty
                        ? Padding(
                            padding: const EdgeInsets.all(spaceMd),
                            child: Text(
                              '没有匹配的笔记',
                              style: Theme.of(context)
                                  .textTheme
                                  .labelMedium
                                  ?.copyWith(color: t.inkMuted),
                            ),
                          )
                        : ListView.separated(
                            shrinkWrap: true,
                            itemCount: _hits.length,
                            separatorBuilder: (_, _) =>
                                const SizedBox(height: spaceXs),
                            itemBuilder: (context, index) {
                              final note = _hits[index];
                              final locked =
                                  widget.state.isNoteLocked(note.id);
                              return Material(
                                color: t.paper,
                                borderRadius: BorderRadius.circular(radiusMd),
                                child: InkWell(
                                  borderRadius:
                                      BorderRadius.circular(radiusMd),
                                  mouseCursor: SystemMouseCursors.click,
                                  onTap: () =>
                                      Navigator.of(context).pop(note),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: spaceMd,
                                        vertical: spaceSm),
                                    child: Row(
                                      children: [
                                        if (locked) ...[
                                          Icon(Icons.lock_outline,
                                              size: 14, color: t.inkMuted),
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
                                                ?.copyWith(color: t.ink),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}