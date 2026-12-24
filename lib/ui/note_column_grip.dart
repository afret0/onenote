import 'package:flutter/material.dart';

import 'theme.dart';

class NoteColumnGrip extends StatefulWidget {
  const NoteColumnGrip({
    super.key,
    required this.width,
    required this.minWidth,
    required this.onWidth,
    required this.onEnd,
  });

  final double width;
  final double minWidth;
  final void Function(double width) onWidth;
  final VoidCallback onEnd;

  @override
  State<NoteColumnGrip> createState() => _NoteColumnGripState();
}

class _NoteColumnGripState extends State<NoteColumnGrip> {
  bool _hoverLeft = false;
  bool _hoverRight = false;
  bool _dragging = false;
  bool _dragLeft = false;
  double _dragWidth = 0;
  double _dragLo = 0;
  double _dragHi = double.infinity;

  void _startDrag(bool left, double avail) {
    _dragLeft = left;
    _dragLo = widget.minWidth > avail ? avail : widget.minWidth;
    _dragHi = avail < _dragLo ? _dragLo : avail;
    setState(() {
      _dragging = true;
      _dragWidth = widget.width.clamp(_dragLo, _dragHi);
    });
  }

  void _endDrag() {
    setState(() => _dragging = false);
    widget.onEnd();
  }

  Widget _handle(double avail, double boxWidth, double left,
      {required bool isLeft}) {
    final t = inkOf(context);
    final active = isLeft
        ? (_dragging && _dragLeft) || _hoverLeft
        : (_dragging && !_dragLeft) || _hoverRight;
    return Positioned(
      left: isLeft ? left : left + boxWidth - 8,
      top: 0,
      bottom: 0,
      width: 8,
      child: MouseRegion(
        cursor: SystemMouseCursors.resizeColumn,
        onEnter: (_) => setState(() {
          if (isLeft) {
            _hoverLeft = true;
          } else {
            _hoverRight = true;
          }
        }),
        onExit: (_) => setState(() {
          if (isLeft) {
            _hoverLeft = false;
          } else {
            _hoverRight = false;
          }
        }),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onHorizontalDragStart: (_) => _startDrag(isLeft, avail),
          onHorizontalDragUpdate: (d) {
            final delta = isLeft ? -d.delta.dx : d.delta.dx;
            _dragWidth = (_dragWidth + delta).clamp(_dragLo, _dragHi);
            widget.onWidth(_dragWidth);
          },
          onHorizontalDragEnd: (_) => _endDrag(),
          onHorizontalDragCancel: () => setState(() => _dragging = false),
          child: Align(
            alignment: isLeft ? Alignment.centerLeft : Alignment.centerRight,
            child: Container(
              width: 3,
              height: double.infinity,
              decoration: BoxDecoration(
                color: t.accent.withValues(alpha: active ? 0.9 : 0),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      final avail = constraints.maxWidth;
      final boxWidth = widget.width > avail ? avail : widget.width;
      final left = (avail - boxWidth) / 2;
      return Stack(
        clipBehavior: Clip.none,
        children: [
          _handle(avail, boxWidth, left, isLeft: false),
          _handle(avail, boxWidth, left, isLeft: true),
        ],
      );
    });
  }
}