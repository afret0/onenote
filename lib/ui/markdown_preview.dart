import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:markdown/markdown.dart' as md;

import '../data/attachment_refs.dart';
import '../data/attachment_store.dart';
import 'asset_resize.dart';
import 'markdown_view.dart';
import 'md_collapse.dart';
import 'theme.dart';

class MarkdownPreviewDepthScope extends InheritedWidget {
  const MarkdownPreviewDepthScope({super.key, required super.child});

  static bool insidePreview(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<MarkdownPreviewDepthScope>() !=
      null;

  @override
  bool updateShouldNotify(MarkdownPreviewDepthScope oldWidget) => false;
}

class MarkdownPreviewLinkBuilder extends MarkdownElementBuilder {
  MarkdownPreviewLinkBuilder({
    required this.store,
    this.refCounter,
    this.mouseCursor,
    this.mouseCursorRef,
    this.onResize,
    this.columnWidth,
    this.tint,
    this.widthScale = 1.0,
  });

  final AttachmentStore store;
  final AttachmentRefCounter? refCounter;
  final MouseCursor? mouseCursor;
  final MarkdownLinkCursor? mouseCursorRef;
  final void Function(String id, double width)? onResize;
  final double? columnWidth;
  final Color? tint;
  final double widthScale;

  @override
  Widget? visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    if (MarkdownPreviewDepthScope.insidePreview(context)) {
      return null;
    }
    final href = element.attributes['href'] ?? '';
    final match = AttachmentStore.refPattern.firstMatch(href);
    if (match == null) {
      return null;
    }
    final text = element.textContent;
    if (!isMarkdownLinkText(text)) {
      return null;
    }
    final id = match.group(1)!;
    final ordinal = refCounter?.next(id) ?? 0;
    final style = parentStyle?.merge(preferredStyle) ?? preferredStyle;
    Widget spanFor(double? width) => Text.rich(
          MarkdownLinkSpan(
            href: href,
            refOrdinal: ordinal,
            cursorRef: mouseCursorRef,
            mouseCursor: mouseCursor,
            children: [
              TextSpan(text: text, style: style),
              const TextSpan(text: '\n'),
              WidgetSpan(
                alignment: PlaceholderAlignment.top,
                child: MarkdownPreview(
                  store: store,
                  id: id,
                  columnWidth: width ?? columnWidth,
                  tint: tint,
                ),
              ),
            ],
          ),
        );
    if (onResize == null) {
      return spanFor(null);
    }
    return ResizableAssetBox(
      assetId: id,
      widthScale: widthScale,
      onResize: (w) => onResize!(id, w),
      hideHandleWhenCollapsed: true,
      collapseKind: AssetCollapseKind.md,
      builder: (context, width) => width == null
          ? spanFor(null)
          : SizedBox(width: width, child: spanFor(width)),
    );
  }
}

class MarkdownPreview extends StatefulWidget {
  const MarkdownPreview({
    super.key,
    required this.store,
    required this.id,
    this.columnWidth,
    this.tint,
  });

  final AttachmentStore store;
  final String id;
  final double? columnWidth;
  final Color? tint;

  @override
  State<MarkdownPreview> createState() => _MarkdownPreviewState();
}

class _MarkdownPreviewState extends State<MarkdownPreview> {
  String? _content;
  String? _error;
  bool _loading = false;
  int _seq = 0;

  @override
  void didUpdateWidget(MarkdownPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.id != widget.id || oldWidget.store != widget.store) {
      _seq++;
      _content = null;
      _error = null;
      _loading = false;
    }
  }

  Future<void> _load() async {
    if (_loading) {
      return;
    }
    final seq = ++_seq;
    _loading = true;
    try {
      final bytes = await widget.store.read(widget.id);
      if (!mounted || seq != _seq) {
        return;
      }
      setState(() {
        if (bytes == null) {
          _error = '附件不存在或已被清理';
        } else {
          _content = utf8.decode(bytes, allowMalformed: true);
        }
      });
    } catch (err) {
      if (mounted && seq == _seq) {
        setState(() => _error = '预览解析失败：$err');
      }
    } finally {
      if (seq == _seq) {
        _loading = false;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (mdCollapsedOf(context, widget.id)) {
      return const SizedBox.shrink();
    }
    final t = inkOf(context);
    final cap = widget.columnWidth;
    final error = _error;
    Widget body;
    if (error != null) {
      body = Padding(
        padding: const EdgeInsets.all(spaceSm),
        child: Text(error,
            style: TextStyle(color: t.inkMuted, fontSize: 14)),
      );
    } else if (_content == null) {
      _scheduleLoad();
      body = const SizedBox(
        height: 120,
        child: Center(child: CircularProgressIndicator()),
      );
    } else if (_content!.trim().isEmpty) {
      body = Padding(
        padding: const EdgeInsets.all(spaceSm),
        child: Text('（空文件）',
            style: TextStyle(color: t.inkMuted, fontSize: 14)),
      );
    } else {
      body = MarkdownPreviewDepthScope(
        child: MarkdownView(
          content: _content!,
          attachments: widget.store,
          gutter: spaceMd.toDouble(),
          tint: widget.tint,
        ),
      );
    }
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: cap ?? noteTextColumnWidth),
      child: Container(
        margin: const EdgeInsets.only(top: spaceSm),
        padding: const EdgeInsets.symmetric(vertical: spaceSm),
        decoration: BoxDecoration(
          border: Border.all(color: t.hairline),
          borderRadius: BorderRadius.circular(spaceSm),
        ),
        child: body,
      ),
    );
  }

  void _scheduleLoad() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _content != null || _error != null) {
        return;
      }
      final scope = context.getInheritedWidgetOfExactType<MdCollapseScope>();
      final collapsed = scope?.collapsed[widget.id] ?? true;
      if (!collapsed) {
        _load();
      }
    });
  }
}