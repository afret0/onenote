import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:webview_flutter/webview_flutter.dart';

import '../clip/mhtml_html.dart';
import '../data/attachment_store.dart';
import 'asset_resize.dart';
import 'theme.dart';

bool get clipPageEmbedSupported =>
    !kIsWeb &&
    !Platform.environment.containsKey('FLUTTER_TEST') &&
    (Platform.isMacOS || Platform.isAndroid);

bool isClipPageLinkText(String text) {
  final lower = text.toLowerCase();
  return lower.endsWith('.mhtml') || lower.endsWith('.html');
}

class ClipPageLinkBuilder extends MarkdownElementBuilder {
  ClipPageLinkBuilder(this.store,
      {this.onOpenExternal, this.onResize, this.widthScale = 1.0});

  final AttachmentStore store;
  final void Function(String id)? onOpenExternal;
  final void Function(String id, double width)? onResize;
  final double widthScale;

  @override
  Widget? visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    if (!clipPageEmbedSupported) {
      return null;
    }
    final href = element.attributes['href'] ?? '';
    final match = AttachmentStore.refPattern.firstMatch(href);
    if (match == null) {
      return null;
    }
    final text = element.textContent;
    if (!isClipPageLinkText(text)) {
      return null;
    }
    final id = match.group(1)!;
    final embed = ClipPageEmbed(
      store: store,
      id: id,
      name: text,
      onOpenExternal: onOpenExternal,
      widthScale: widthScale,
    );
    if (onResize == null) {
      return embed;
    }
    return ResizableAssetBox(
      assetId: id,
      widthScale: widthScale,
      onResize: (w) => onResize!(id, w),
      builder: (context, width) =>
          width == null ? embed : SizedBox(width: width, child: embed),
    );
  }
}

class ClipPageEmbed extends StatefulWidget {
  const ClipPageEmbed({
    super.key,
    required this.store,
    required this.id,
    required this.name,
    this.onOpenExternal,
    this.widthScale = 1.0,
  });

  final AttachmentStore store;
  final String id;
  final String name;
  final void Function(String id)? onOpenExternal;
  final double widthScale;

  @override
  State<ClipPageEmbed> createState() => _ClipPageEmbedState();
}

class _ClipPageEmbedState extends State<ClipPageEmbed> {
  WebViewController? _controller;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(ClipPageEmbed oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.id != widget.id) {
      _controller = null;
      _error = null;
      _load();
    }
  }

  Future<void> _load() async {
    final id = widget.id;
    try {
      final bytes = await widget.store.read(id);
      if (!mounted || id != widget.id) {
        return;
      }
      if (bytes == null) {
        setState(() => _error = '附件不存在或已被清理');
        return;
      }
      final name = await widget.store.nameOf(id) ?? widget.name;
      final html = name.toLowerCase().endsWith('.mhtml')
          ? convertMhtmlToHtml(bytes)
          : utf8.decode(bytes, allowMalformed: true);
      if (!mounted || id != widget.id) {
        return;
      }
      var initialLoaded = false;
      final controller = WebViewController()
        ..setJavaScriptMode(JavaScriptMode.disabled)
        ..setNavigationDelegate(NavigationDelegate(
          onNavigationRequest: (request) {
            if (!initialLoaded &&
                request.isMainFrame &&
                request.url == 'about:blank') {
              initialLoaded = true;
              return NavigationDecision.navigate;
            }
            return NavigationDecision.prevent;
          },
        ));
      if (!Platform.isMacOS) {
        controller.setBackgroundColor(inkOf(context).paper);
      }
      await controller.loadHtmlString(html, baseUrl: 'about:blank');
      if (!mounted || id != widget.id) {
        return;
      }
      setState(() => _controller = controller);
    } catch (err) {
      if (mounted && id == widget.id) {
        setState(() => _error = '页面解析失败：$err');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = inkOf(context);
    final height = clampDouble(
        MediaQuery.sizeOf(context).height - 220, 320, double.infinity);
    Widget child;
    if (_error != null) {
      child = Center(
        child: Text(_error!, style: TextStyle(color: t.inkMuted, fontSize: 14)),
      );
    } else if (_controller == null) {
      child = const Center(child: CircularProgressIndicator());
    } else {
      child = WebViewWidget(controller: _controller!);
    }
    return ConstrainedBox(
      constraints:
          BoxConstraints(maxWidth: noteTextColumnWidth * widget.widthScale),
      child: Container(
        height: height,
        margin: const EdgeInsets.symmetric(vertical: spaceSm),
        decoration: BoxDecoration(
          border: Border.all(color: t.hairline),
          borderRadius: BorderRadius.circular(spaceSm),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          children: [
            SizedBox(
              height: 36,
              child: Row(
                children: [
                  const SizedBox(width: spaceSm),
                  Expanded(
                    child: Text(
                      widget.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: t.inkMuted, fontSize: 13),
                    ),
                  ),
                  if (widget.onOpenExternal != null)
                    SizedBox(
                      width: 28,
                      height: 28,
                      child: IconButton(
                        padding: EdgeInsets.zero,
                        iconSize: 16,
                        icon: const Icon(Icons.open_in_new),
                        onPressed: () => widget.onOpenExternal!(widget.id),
                      ),
                    ),
                  const SizedBox(width: spaceSm - 4),
                ],
              ),
            ),
            Expanded(child: child),
          ],
        ),
      ),
    );
  }
}