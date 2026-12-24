import 'package:flutter/material.dart';

import 'md_collapse.dart';
import 'pdf_collapse.dart';
import 'theme.dart';

const assetResizeMinWidth = 320.0;

enum AssetCollapseKind { pdf, md }

typedef ResizableAssetBuilder = Widget Function(
    BuildContext context, double? width);

class AssetWidthScope extends InheritedWidget {
  const AssetWidthScope({
    super.key,
    required this.widths,
    required super.child,
  });

  final Map<String, double> widths;

  static AssetWidthScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AssetWidthScope>();

  @override
  bool updateShouldNotify(AssetWidthScope oldWidget) =>
      !identical(widths, oldWidget.widths);
}

class ResizableAssetBox extends StatefulWidget {
  const ResizableAssetBox({
    super.key,
    required this.assetId,
    required this.builder,
    this.onResize,
    this.hideHandleWhenCollapsed = false,
    this.collapseKind = AssetCollapseKind.pdf,
    this.widthScale = 1.0,
  });

  final String assetId;
  final ResizableAssetBuilder builder;
  final void Function(double width)? onResize;
  final bool hideHandleWhenCollapsed;
  final AssetCollapseKind collapseKind;
  final double widthScale;

  @override
  State<ResizableAssetBox> createState() => _ResizableAssetBoxState();
}

class _ResizableAssetBoxState extends State<ResizableAssetBox> {
  final GlobalKey _stackKey = GlobalKey();
  double? _dragWidth;
  double _dragLo = assetResizeMinWidth;
  double _dragHi = double.infinity;
  bool _hoverRight = false;
  bool _hoverLeft = false;
  bool _dragging = false;
  bool _dragLeft = false;

  @override
  void didUpdateWidget(ResizableAssetBox oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.assetId != widget.assetId) {
      _dragWidth = null;
      _dragging = false;
    }
  }

  void _startDrag(double avail) {
    final base = _stackKey.currentContext?.size?.width ?? avail;
    final minW = assetResizeMinWidth * widget.widthScale;
    _dragLo = base < minW ? base : minW;
    _dragHi = avail < _dragLo ? _dragLo : avail;
    setState(() {
      _dragging = true;
      _dragWidth = base.clamp(_dragLo, _dragHi);
    });
  }

  void _endDrag() {
    final w = _dragWidth;
    setState(() {
      _dragging = false;
      _dragWidth = null;
    });
    if (w != null && widget.onResize != null) {
      widget.onResize!(w);
    }
  }

  Widget _edgeHandle(double avail, {required bool left}) {
    final t = inkOf(context);
    final active = left
        ? (_dragging && _dragLeft) || _hoverLeft
        : (_dragging && !_dragLeft) || _hoverRight;
    return Positioned(
      left: left ? 0 : null,
      right: left ? null : 0,
      top: 0,
      bottom: 0,
      width: 8,
      child: MouseRegion(
        cursor: SystemMouseCursors.resizeColumn,
        onEnter: (_) => setState(() {
          if (left) {
            _hoverLeft = true;
          } else {
            _hoverRight = true;
          }
        }),
        onExit: (_) => setState(() {
          if (left) {
            _hoverLeft = false;
          } else {
            _hoverRight = false;
          }
        }),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onHorizontalDragStart: (_) {
            _dragLeft = left;
            _startDrag(avail);
          },
          onHorizontalDragUpdate: (d) => setState(() {
            final delta = left ? -d.delta.dx : d.delta.dx;
            _dragWidth = (_dragWidth! + delta).clamp(_dragLo, _dragHi);
          }),
          onHorizontalDragEnd: (_) => _endDrag(),
          onHorizontalDragCancel: () => setState(() {
            _dragging = false;
            _dragWidth = null;
          }),
          child: Align(
            alignment: left ? Alignment.centerLeft : Alignment.centerRight,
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
    final onResize = widget.onResize;
    return LayoutBuilder(builder: (context, constraints) {
      final avail = constraints.maxWidth;
      final storedBase =
          AssetWidthScope.maybeOf(context)?.widths[widget.assetId];
      final stored =
          storedBase == null ? null : storedBase * widget.widthScale;
      final fixed = _dragWidth ?? stored;
      final minW = assetResizeMinWidth * widget.widthScale;
      final lo = avail < minW ? avail : minW;
      final width = fixed?.clamp(lo, avail);
      final collapsed = widget.hideHandleWhenCollapsed &&
          (widget.collapseKind == AssetCollapseKind.md
              ? mdCollapsedOf(context, widget.assetId)
              : pdfCollapsedOf(context, widget.assetId));
      final content = widget.builder(context, collapsed ? null : width);
      final narrow = MediaQuery.sizeOf(context).width < 900;
      if (onResize == null || collapsed || narrow) {
        return content;
      }
      return Stack(
        key: _stackKey,
        clipBehavior: Clip.none,
        children: [
          content,
          _edgeHandle(avail, left: false),
          _edgeHandle(avail, left: true),
        ],
      );
    });
  }
}