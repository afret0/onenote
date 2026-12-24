import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../data/app_db.dart';
import 'theme.dart';

String noteDisplayTitle(Note note) =>
    note.title.trim().isEmpty ? '无标题' : note.title.trim();

String formatDateTime(int ms) =>
    DateFormat('yyyy-MM-dd HH:mm')
        .format(DateTime.fromMillisecondsSinceEpoch(ms));

String formatRelative(int ms) {
  final diff = DateTime.now().millisecondsSinceEpoch - ms;
  if (diff < 60000) {
    return '刚刚';
  }
  if (diff < 3600000) {
    return '${diff ~/ 60000} 分钟前';
  }
  if (diff < 86400000) {
    return '${diff ~/ 3600000} 小时前';
  }
  if (diff < 7 * 86400000) {
    return '${diff ~/ 86400000} 天前';
  }
  return DateFormat('yyyy-MM-dd')
      .format(DateTime.fromMillisecondsSinceEpoch(ms));
}

String notePreview(String content) {
  final lines = content
      .split('\n')
      .map((l) => l.replaceFirst(RegExp(r'^\s*[#>*\-\d.]+\s*'), '').trim())
      .where((l) => l.isNotEmpty);
  return lines.take(3).join(' ');
}

class BrandMark extends StatelessWidget {
  const BrandMark({super.key, this.size = 32});

  final double size;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(size * 0.22),
      child: Image.asset(
        'assets/images/logo.png',
        width: size,
        height: size,
        filterQuality: FilterQuality.medium,
      ),
    );
  }
}

class NotebookColorBar extends StatelessWidget {
  const NotebookColorBar({
    super.key,
    required this.color,
    this.height = 14,
    this.emphasized = false,
  });

  final Color color;
  final double height;
  final bool emphasized;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final c = emphasized
        ? Color.lerp(color, dark ? Colors.white : Colors.black, 0.3)!
        : color;
    return Container(
      width: 3,
      height: height,
      decoration: BoxDecoration(
        color: c,
        borderRadius: BorderRadius.circular(1.5),
      ),
    );
  }
}

class ScopeTile extends StatelessWidget {
  const ScopeTile({
    super.key,
    this.icon,
    this.dotColor,
    required this.label,
    required this.selected,
    required this.onTap,
    this.onContext,
    this.locked = false,
  });

  final IconData? icon;
  final Color? dotColor;
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final void Function(Offset globalPosition)? onContext;
  final bool locked;

  @override
  Widget build(BuildContext context) {
    final t = inkOf(context);
    return AnimatedContainer(
      duration: motionFast,
      curve: motionCurve,
      margin: const EdgeInsets.only(bottom: 2),
      decoration: BoxDecoration(
        color: selected
            ? (dotColor == null ? t.accentSoft : t.surfaceAlt)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(radiusMd),
      ),
      child: GestureDetector(
        onLongPressStart: onContext == null
            ? null
            : (details) => onContext!(details.globalPosition),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(radiusMd),
            mouseCursor: SystemMouseCursors.click,
            overlayColor: dotColor == null
                ? null
                : WidgetStatePropertyAll(t.ink.withValues(alpha: 0.05)),
            onTap: onTap,
            onSecondaryTapUp: onContext == null
                ? null
                : (details) => onContext!(details.globalPosition),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
              child: Row(
                children: [
                  if (dotColor != null)
                    SizedBox(
                      width: 18,
                      child: Center(
                        child: NotebookColorBar(
                            color: dotColor!, emphasized: selected),
                      ),
                    )
                  else
                    Icon(
                      icon,
                      size: 18,
                      color: selected ? t.accent : t.inkMuted,
                    ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        fontWeight: selected
                            ? FontWeight.w600
                            : FontWeight.w400,
                        color: selected ? t.ink : t.inkMuted,
                      ),
                    ),
                  ),
                  if (locked) ...[
                    const SizedBox(width: spaceXs),
                    Icon(Icons.lock_outline, size: 14, color: t.inkMuted),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

int _boundPaletteIndex(String noteId) {
  var hash = 0x811c9dc5;
  for (final unit in noteId.codeUnits) {
    hash ^= unit;
    hash = (hash * 0x01000193) & 0xFFFFFFFF;
  }
  return hash % notebookPalette.length;
}

int noteBoundColor(String noteId) =>
    notebookPalette[_boundPaletteIndex(noteId)];

const noteAccentCloseDistance = 60.0;
const noteBracketMute = 0.35;

final List<List<double>> _paletteDistance = () {
  final hsl = notebookPalette
      .map((v) => HSLColor.fromColor(Color(v)))
      .toList(growable: false);
  return List.generate(
      hsl.length,
      (i) => List.generate(hsl.length, (j) {
            final dh = (hsl[i].hue - hsl[j].hue).abs();
            final hue = dh > 180 ? 360 - dh : dh;
            return hue + 180 * (hsl[i].lightness - hsl[j].lightness).abs();
          }, growable: false),
      growable: false);
}();

Map<String, int> noteAccentColors(Iterable<Note> notes) {
  final ordered = notes.toList()
    ..sort((a, b) {
      final byTime = a.createAt.compareTo(b.createAt);
      return byTime != 0 ? byTime : a.id.compareTo(b.id);
    });
  final used = <int>{};
  final result = <String, int>{};
  for (final note in ordered) {
    final base = _boundPaletteIndex(note.id);
    var chosen = base;
    if (used.any((u) => _paletteDistance[base][u] < noteAccentCloseDistance)) {
      var best = -1.0;
      for (var i = 0; i < notebookPalette.length; i++) {
        var nearest = double.infinity;
        for (final u in used) {
          final d = _paletteDistance[i][u];
          if (d < nearest) nearest = d;
          if (nearest <= best) break;
        }
        if (nearest > best) {
          best = nearest;
          chosen = i;
        }
      }
    }
    used.add(chosen);
    result[note.id] = notebookPalette[chosen];
  }
  return result;
}

class NoteCard extends StatelessWidget {
  const NoteCard({
    super.key,
    required this.note,
    required this.onTap,
    this.onContext,
    this.tintColor,
    this.highlight,
    this.selected = false,
    this.dense = false,
    this.recessed = false,
    this.conflicted = false,
    this.locked = false,
    this.suppressLongPress = false,
  });

  final Note note;
  final VoidCallback onTap;
  final void Function(Offset globalPosition)? onContext;
  final Color? tintColor;
  final String? highlight;
  final bool selected;
  final bool dense;
  final bool recessed;
  final bool conflicted;
  final bool locked;
  final bool suppressLongPress;

  @override
  Widget build(BuildContext context) {
    final t = inkOf(context);
    final title = note.title.trim().isEmpty ? '无标题' : note.title.trim();
    return GestureDetector(
      onLongPressStart: onContext == null || suppressLongPress
          ? null
          : (details) => onContext!(details.globalPosition),
      child: Material(
        color: selected
            ? t.surfaceAlt
            : (recessed ? Color.lerp(t.surface, t.paper, 0.5)! : t.surface),
        borderRadius: BorderRadius.circular(radiusMd),
        child: InkWell(
          borderRadius: BorderRadius.circular(radiusMd),
          mouseCursor: SystemMouseCursors.click,
          overlayColor: WidgetStatePropertyAll(t.ink.withValues(alpha: 0.05)),
          onTap: onTap,
          onSecondaryTapUp: onContext == null
              ? null
              : (details) => onContext!(details.globalPosition),
          child: CustomPaint(
            foregroundPainter: tintColor == null
                ? null
                : _NoteCardBracketPainter(
                    accent: Color.lerp(tintColor!, t.surface, noteBracketMute)!,
                    outline: selected ? tintColor! : t.hairline,
                  ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(radiusMd - 1),
              child: Padding(
                padding: dense
                    ? const EdgeInsets.fromLTRB(
                        spaceMd, spaceSm, spaceMd, spaceSm)
                    : const EdgeInsets.all(spaceMd),
                child: Row(
                  children: [
                    Expanded(
                      child: HighlightText(
                        text: title,
                        needle: highlight,
                        style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(letterSpacing: -0.1),
                        maxLines: 1,
                      ),
                    ),
                    if (locked) ...[
                      const SizedBox(width: spaceXs),
                      Icon(Icons.lock_outline,
                          size: 16, color: t.inkMuted),
                    ],
                    if (conflicted) ...[
                      const SizedBox(width: spaceXs),
                      Icon(Icons.sync_problem, size: 16, color: t.danger),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

Path noteCardBracketPath(Size size) {
  const radius = radiusMd;
  const inset = 1.5;
  final mid = Offset(
    radius - (radius - inset) * 0.70710678,
    radius - (radius - inset) * 0.70710678,
  );
  return Path()
    ..moveTo(mid.dx, mid.dy)
    ..arcToPoint(Offset(inset, radius),
        radius: Radius.circular(radius - inset), clockwise: false)
    ..lineTo(inset, size.height - radius)
    ..arcToPoint(Offset(mid.dx, size.height - mid.dy),
        radius: Radius.circular(radius - inset), clockwise: false);
}

class _NoteCardBracketPainter extends CustomPainter {
  _NoteCardBracketPainter({required this.accent, required this.outline});

  final Color accent;
  final Color outline;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        (Offset.zero & size).deflate(0.5),
        Radius.circular(radiusMd - 0.5),
      ),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = outline,
    );
    canvas.drawPath(
      noteCardBracketPath(size),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..strokeCap = StrokeCap.round
        ..color = accent,
    );
  }

  @override
  bool shouldRepaint(_NoteCardBracketPainter oldDelegate) =>
      oldDelegate.accent != accent || oldDelegate.outline != outline;
}

class HighlightText extends StatelessWidget {
  const HighlightText({
    super.key,
    required this.text,
    required this.style,
    required this.maxLines,
    this.needle,
  });

  final String text;
  final String? needle;
  final TextStyle? style;
  final int maxLines;

  @override
  Widget build(BuildContext context) {
    final t = inkOf(context);
    final query = needle?.toLowerCase() ?? '';
    if (query.isEmpty) {
      return Text(
        text,
        maxLines: maxLines,
        overflow: TextOverflow.ellipsis,
        style: style,
      );
    }
    final spans = <TextSpan>[];
    final lower = text.toLowerCase();
    var start = 0;
    while (true) {
      final index = lower.indexOf(query, start);
      if (index < 0) {
        spans.add(TextSpan(text: text.substring(start)));
        break;
      }
      if (index > start) {
        spans.add(TextSpan(text: text.substring(start, index)));
      }
      spans.add(
        TextSpan(
          text: text.substring(index, index + query.length),
          style: TextStyle(
            color: t.accentText,
            fontWeight: FontWeight.w700,
            backgroundColor: t.accentSoft,
          ),
        ),
      );
      start = index + query.length;
    }
    return Text.rich(
      TextSpan(children: spans),
      maxLines: maxLines,
      overflow: TextOverflow.ellipsis,
      style: style,
    );
  }
}

class EmptyState extends StatelessWidget {
  const EmptyState({
    super.key,
    required this.searching,
    required this.isTrash,
    required this.onNew,
  });

  final bool searching;
  final bool isTrash;
  final VoidCallback onNew;

  @override
  Widget build(BuildContext context) {
    final t = inkOf(context);
    final message = searching
        ? '没有匹配的笔记'
        : isTrash
        ? '回收站是空的'
        : '还没有笔记，写下第一条吧';
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Opacity(
            opacity: 0.9,
            child: Image.asset(
              'assets/images/logo.png',
              width: 72,
              height: 72,
              filterQuality: FilterQuality.medium,
            ),
          ),
          const SizedBox(height: spaceMd),
          Text(
            message,
            style: Theme.of(context).textTheme.bodyMedium
                ?.copyWith(color: t.inkMuted),
          ),
          if (searching) ...[
            const SizedBox(height: spaceXs),
            Text(
              '试试更换关键词，或在设置中扩大搜索范围',
              style: Theme.of(context)
                  .textTheme
                  .bodySmall
                  ?.copyWith(color: t.inkFaint),
            ),
          ],
          if (!searching && !isTrash) ...[
            const SizedBox(height: spaceMd),
            FilledButton.icon(
              onPressed: onNew,
              icon: const Icon(Icons.edit_note, size: 18),
              label: const Text('新建笔记'),
            ),
          ],
        ],
      ),
    );
  }
}
