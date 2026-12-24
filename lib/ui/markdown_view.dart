import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:markdown/markdown.dart' as md;

import '../data/attachment_refs.dart';
import '../data/attachment_store.dart';
import '../data/markdown_tasks.dart';
import 'asset_resize.dart';
import 'attachment_image.dart';
import 'attachment_link.dart';
import 'clip_page_view.dart';
import 'markdown_preview.dart';
import 'md_collapse.dart';
import 'pdf_collapse.dart';
import 'theme.dart';

class MarkdownView extends StatefulWidget {
  const MarkdownView({
    super.key,
    required this.content,
    this.attachments,
    this.onAttachmentLink,
    this.onAttachmentPdfTap,
    this.onAttachmentImageTap,
    this.onAttachmentContext,
    this.onToggleTask,
    this.browserLauncherOverride,
    this.highlightQuery,
    this.highlightActiveIndex = -1,
    this.highlightController,
    this.tocController,
    this.tint,
    this.gutter = 0,
    this.columnWidth,
    this.assetWidths,
    this.onAssetResize,
    this.pdfCollapsed,
    this.mdCollapsed,
  });

  final String content;
  final AttachmentStore? attachments;
  final void Function(String id)? onAttachmentLink;
  final void Function(String id, int ordinal)? onAttachmentPdfTap;
  final void Function(String id, int ordinal, Uint8List bytes)?
      onAttachmentImageTap;
  final void Function(String id, int ordinal, Offset position)?
      onAttachmentContext;
  final void Function(int ordinal)? onToggleTask;
  final Future<void> Function(String url)? browserLauncherOverride;
  final String? highlightQuery;
  final int highlightActiveIndex;
  final MarkdownHighlightController? highlightController;
  final MarkdownTocController? tocController;
  final Color? tint;
  final double gutter;
  final double? columnWidth;
  final Map<String, double>? assetWidths;
  final void Function(String id, double width)? onAssetResize;
  final Map<String, bool>? pdfCollapsed;
  final Map<String, bool>? mdCollapsed;

  @override
  State<MarkdownView> createState() => _MarkdownViewState();
}

class _MarkdownViewState extends State<MarkdownView> {
  TextAlign? _blockAlign(md.Element element) =>
      _centerResizedAssetBlock(element, widget.assetWidths ?? const {});

  MarkdownStyleSheet? _sheet;
  InkTokens? _sheetTokens;
  double _sheetScale = -1;
  Color? _sheetTint;
  String? _taskContent;
  List<bool> _taskStates = const [];
  String? _refContent;
  Map<String, int> _refTotals = const {};
  final GlobalKey _bodyKey = GlobalKey();
  int _pointerButtons = 0;
  Offset? _pointerDownPos;
  int _pointerDownMs = 0;
  bool _suppressContextMenu = false;
  final MarkdownLinkCursor _linkCursor = MarkdownLinkCursor();

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_syncOpenModifier);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_syncOpenModifier);
    _linkCursor.dispose();
    super.dispose();
  }

  bool _syncOpenModifier(KeyEvent event) {
    final mac = kIsWeb
        ? defaultTargetPlatform == TargetPlatform.macOS
        : Platform.isMacOS;
    final pressed = mac
        ? HardwareKeyboard.instance.isMetaPressed
        : HardwareKeyboard.instance.isControlPressed;
    _linkCursor.value = pressed ? SystemMouseCursors.click : null;
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final t = inkOf(context);
    final content = widget.content;
    if (content.trim().isEmpty) {
      final empty = Text('这篇笔记还没有内容，点「编辑」开始书写。',
          style: Theme.of(context)
              .textTheme
              .bodyMedium
              ?.copyWith(color: t.inkFaint));
      final cap = widget.columnWidth;
      return cap == null
          ? empty
          : Center(
              child: ConstrainedBox(
                  constraints:
                      BoxConstraints(maxWidth: cap + widget.gutter * 2),
                  child: empty));
    }
    final contentScale = t.noteFontSize * t.fontScale / 16;
    if (_sheet == null ||
        !identical(_sheetTokens, t) ||
        _sheetScale != contentScale ||
        _sheetTint != widget.tint) {
      final tint = widget.tint;
      final accentFill =
          tint == null ? t.accent : readableOn(tint, t.paper, ratio: 3);
      final accentInk =
          tint == null ? t.accentText : readableOn(tint, t.paper);
      final headingSerif = TextStyle(
        fontFamily: serifFamily,
        fontFamilyFallback: cjkSerifFallback,
        color: t.ink,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.3,
      );
      final body = TextStyle(
        fontFamily: t.sans,
        fontFamilyFallback: cjkSansFallback,
        fontSize: 16 * contentScale,
        height: 1.8,
        color: t.ink,
      );
      final mono = TextStyle(
        fontFamily: monoFamily,
        fontFamilyFallback: cjkMonoFallback,
        fontSize: 13.5 * contentScale,
        height: 1.6,
        color: t.ink,
      );
      _sheet = MarkdownStyleSheet(
        p: body,
        blockSpacing: 14,
        h1: headingSerif.copyWith(fontSize: 30 * contentScale, height: 1.3),
        h2: headingSerif.copyWith(fontSize: 24 * contentScale, height: 1.35),
        h3: headingSerif.copyWith(fontSize: 20 * contentScale, height: 1.4),
        h4: headingSerif.copyWith(fontSize: 17 * contentScale, height: 1.4),
        h1Padding: const EdgeInsets.only(top: spaceSm, bottom: spaceMd),
        h2Padding: const EdgeInsets.only(top: spaceMd, bottom: spaceSm),
        h3Padding: const EdgeInsets.only(top: spaceMd, bottom: spaceSm),
        strong: body.copyWith(fontWeight: FontWeight.w700),
        em: body.copyWith(fontStyle: FontStyle.italic),
        a: body.copyWith(
            color: accentInk, decoration: TextDecoration.underline),
        blockquote: body.copyWith(color: t.inkMuted),
        blockquoteDecoration: BoxDecoration(
          border: Border(left: BorderSide(color: accentFill, width: 3)),
          color: t.surfaceAlt.withValues(alpha: 0.5),
        ),
        blockquotePadding:
            const EdgeInsets.symmetric(horizontal: spaceMd, vertical: spaceSm),
        code: mono.copyWith(
            backgroundColor: t.surfaceAlt.withValues(alpha: 0.6),
            fontSize: 13 * contentScale),
        codeblockDecoration: BoxDecoration(
          color: t.surfaceAlt,
          borderRadius: BorderRadius.circular(radiusMd),
          border: Border.all(color: t.hairline),
        ),
        codeblockPadding: const EdgeInsets.all(spaceMd),
        codeblockAlign: WrapAlignment.start,
        listBullet: body.copyWith(color: accentFill),
        listIndent: 28,
        horizontalRuleDecoration: BoxDecoration(
          border: Border(top: BorderSide(color: t.hairline, width: 1)),
        ),
        tableHead: body.copyWith(fontWeight: FontWeight.w700),
        tableBody: body,
        tableBorder: TableBorder.all(color: t.hairline, width: 1),
        tableCellsPadding: const EdgeInsets.symmetric(
            horizontal: spaceSm + 4, vertical: spaceSm),
        tableCellsDecoration: BoxDecoration(color: t.surface),
        checkbox: body.copyWith(color: accentFill),
      );
      _sheetTokens = t;
      _sheetScale = contentScale;
      _sheetTint = tint;
    }
    final sheet = _sheet!;
    if (!identical(_taskContent, content)) {
      _taskStates = markdownTaskStates(content);
      _taskContent = content;
    }
    final store = widget.attachments;
    final MouseCursor? linkCursor = _linkCursor.value;
    int Function(String href, String text)? linkOrdinal;
    Map<String, MarkdownElementBuilder>? attachmentBuilders;
    if (store != null) {
      if (!identical(_refContent, content)) {
        _refTotals = content.contains('${AttachmentStore.scheme}://')
            ? renderedAttachmentRefTotals(content)
            : const {};
        _refContent = content;
      }
      final counter = AttachmentRefCounter(_refTotals);
      linkOrdinal = (href, text) {
        final m = AttachmentStore.refPattern.firstMatch(href);
        if (m == null ||
            isPdfLinkText(text) ||
            isMarkdownLinkText(text)) {
          return -1;
        }
        return counter.next(m.group(1)!);
      };
      final imageTap = widget.onAttachmentImageTap;
      final onContext = widget.onAttachmentContext;
      final pdfTap = widget.onAttachmentPdfTap;
      final widthScale =
          (widget.columnWidth ?? noteTextColumnWidth) / noteTextColumnWidth;
      final rawResize = widget.onAssetResize;
      final void Function(String, double)? resize = rawResize == null
          ? null
          : (id, w) => rawResize(id, w / widthScale);
      attachmentBuilders = {
        'img': AttachmentImageBuilder(store,
            refCounter: counter,
            onTap: imageTap,
            onContext: onContext,
            onResize: resize,
            widthScale: widthScale),
        'a': _ChainLinkBuilder([
          if (onContext != null && pdfTap != null)
            AttachmentLinkBuilder(
                store: store,
                refCounter: counter,
                mouseCursor: linkCursor,
                mouseCursorRef: _linkCursor,
                onResize: resize,
                widthScale: widthScale),
          ClipPageLinkBuilder(store,
              onOpenExternal: widget.onAttachmentLink,
              onResize: resize,
              widthScale: widthScale),
          MarkdownPreviewLinkBuilder(
              store: store,
              refCounter: counter,
              mouseCursor: linkCursor,
              mouseCursorRef: _linkCursor,
              onResize: resize,
              widthScale: widthScale,
              columnWidth: widget.columnWidth,
              tint: widget.tint),
        ]),
      };
    }
    final toggle = widget.onToggleTask;
    final taskCount = toggle == null ? 0 : _taskStates.length;
    final lineHeight = sheet.p!.fontSize! * sheet.p!.height!;
    final selTint = widget.tint;
    final selectionColor =
        (selTint == null ? t.accent : readableOn(selTint, t.paper, ratio: 3))
            .withValues(alpha: 0.4);
    var checkboxCalls = 0;
    return TextSelectionTheme(
      data: TextSelectionThemeData(selectionColor: selectionColor),
      child: AssetWidthScope(
        widths: widget.assetWidths ?? const {},
        child: PdfCollapseScope(
          collapsed: widget.pdfCollapsed ?? const {},
          child: MdCollapseScope(
            collapsed: widget.mdCollapsed ?? const {},
            child: Listener(
      onPointerDown: (e) {
        _pointerButtons = e.buttons;
        _pointerDownPos = e.position;
        _pointerDownMs = DateTime.now().millisecondsSinceEpoch;
      },
      onPointerUp: _onPointerUp,
      child: Actions(
        actions: {
          CopySelectionTextIntent: CallbackAction<CopySelectionTextIntent>(
              onInvoke: _onCopySelection),
        },
        child: KeyedSubtree(
        key: _bodyKey,
        child: MarkdownBody(
      data: content,
      selectable: true,
      fitContent: false,
      gutter: widget.gutter,
      columnWidth: widget.columnWidth,
      wideBlockPredicate:
          widget.columnWidth == null ? null : _wideAssetBlock,
      blockTextAlign: widget.columnWidth == null ? null : _blockAlign,
      blockTextAlignRevision: widget.assetWidths,
      linkRefOrdinal: linkOrdinal,
      linkMouseCursor: linkCursor,
      linkMouseCursorRef: _linkCursor,
      contextMenuBuilder: _contextMenu,
      highlightQuery: widget.highlightQuery,
      highlightColor: widget.highlightQuery == null ? null : t.searchMark,
      highlightActiveIndex: widget.highlightActiveIndex,
      highlightActiveColor:
          widget.highlightQuery == null ? null : t.searchActive,
      highlightActiveInk:
          widget.highlightQuery == null ? null : t.searchActiveInk,
      highlightController: widget.highlightController,
      tocController: widget.tocController,
      blockSyntaxes: markdownTaskBlockSyntaxes,
      listItemCrossAxisAlignment: MarkdownListItemCrossAxisAlignment.start,
      checkboxBuilder: (checked) {
        if (toggle == null || taskCount == 0) {
          return _TaskCheckbox(
              checked: checked, lineHeight: lineHeight, tint: widget.tint);
        }
        final ordinal = checkboxCalls++ % taskCount;
        return _TaskCheckbox(
          checked: checked,
          lineHeight: lineHeight,
          onTap: () => toggle(ordinal),
          tint: widget.tint,
        );
      },
      builders: attachmentBuilders ?? const {},
      styleSheet: sheet,
      onTapLink: (text, href, title) {
        if (href == null) {
          return;
        }
        final match = AttachmentStore.refPattern.firstMatch(href);
        if (match != null) {
          widget.onAttachmentLink?.call(match.group(1)!);
          return;
        }
        if (_openInBrowser(href)) {
          return;
        }
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(href)));
      },
        ),
      ),
      ),
      ),
      ),
      ),
      ),
    );
  }

  MultiSelectableSelectionContainerDelegate? _selectionDelegate() {
    final root = _bodyKey.currentContext;
    if (root is! Element) {
      return null;
    }
    MultiSelectableSelectionContainerDelegate? found;
    void visit(Element el) {
      if (found != null) {
        return;
      }
      final w = el.widget;
      if (w is SelectionContainer) {
        final d = w.delegate;
        if (d is MultiSelectableSelectionContainerDelegate) {
          found = d;
          return;
        }
      }
      el.visitChildren(visit);
    }

    visit(root);
    return found;
  }

  String? _selectedPlainText() {
    final delegate = _selectionDelegate();
    if (delegate == null) {
      return null;
    }
    final parts = <String>[];
    for (final selectable in delegate.selectables) {
      final data = selectable.getSelectedContent();
      if (data != null && data.plainText.isNotEmpty) {
        parts.add(data.plainText);
      }
    }
    return parts.isEmpty ? null : parts.join('\n');
  }

  Future<void> _copySelection() async {
    final text = _selectedPlainText();
    if (text == null) {
      return;
    }
    await Clipboard.setData(ClipboardData(text: text));
  }

  Object? _onCopySelection(CopySelectionTextIntent intent) {
    _copySelection();
    return null;
  }

  Widget _contextMenu(BuildContext context, SelectableRegionState state) {
    if (_suppressContextMenu) {
      return const SizedBox.shrink();
    }
    final items = state.contextMenuButtonItems.map((item) {
      if (item.type != ContextMenuButtonType.copy) {
        return item;
      }
      return ContextMenuButtonItem(
        type: item.type,
        label: item.label,
        onPressed: () {
          _copySelection();
          switch (defaultTargetPlatform) {
            case TargetPlatform.android:
            case TargetPlatform.fuchsia:
              state.clearSelection();
            case TargetPlatform.iOS:
              state.hideToolbar(false);
            case TargetPlatform.linux:
            case TargetPlatform.macOS:
            case TargetPlatform.windows:
              state.hideToolbar();
          }
        },
      );
    }).toList();
    return AdaptiveTextSelectionToolbar.buttonItems(
      anchors: state.contextMenuAnchors,
      buttonItems: items,
    );
  }

  void _releaseSuppress() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _suppressContextMenu = false;
        }
      });
    });
  }

  void _onPointerUp(PointerUpEvent e) {
    final buttons = _pointerButtons;
    final downPos = _pointerDownPos;
    final downMs = _pointerDownMs;
    _pointerButtons = 0;
    _pointerDownPos = null;
    final link = _linkAt(e.position);
    if (buttons == kSecondaryButton) {
      final href = link?.href;
      if (link == null || href == null) {
        return;
      }
      _suppressContextMenu = true;
      _releaseSuppress();
      final match = AttachmentStore.refPattern.firstMatch(href);
      if (match != null) {
        widget.onAttachmentContext
            ?.call(match.group(1)!, link.refOrdinal, e.position);
        return;
      }
      _showWebLinkMenu(href, e.position);
      return;
    }
    if (buttons == kPrimaryButton) {
      final pressed = Platform.isMacOS
          ? HardwareKeyboard.instance.isMetaPressed
          : HardwareKeyboard.instance.isControlPressed;
      final href = link?.href;
      if (!pressed &&
          !kIsWeb &&
          (defaultTargetPlatform == TargetPlatform.android ||
              defaultTargetPlatform == TargetPlatform.iOS) &&
          link != null &&
          href != null &&
          downPos != null &&
          (e.position - downPos).distance <= kTouchSlop &&
          DateTime.now().millisecondsSinceEpoch - downMs < 500) {
        final match = AttachmentStore.refPattern.firstMatch(href);
        if (match != null) {
          final plain = link
              .toPlainText()
              .replaceAll(RegExp(r'[\uFFFC]'), '')
              .trim();
          if (isPdfLinkText(plain)) {
            widget.onAttachmentPdfTap?.call(match.group(1)!, link.refOrdinal);
            return;
          }
          if (isMarkdownLinkText(plain)) {
            widget.onAttachmentContext
                ?.call(match.group(1)!, link.refOrdinal, e.position);
            return;
          }
        }
      }
      if (!pressed || link == null || href == null) {
        return;
      }
      final match = AttachmentStore.refPattern.firstMatch(href);
      if (match != null) {
        final id = match.group(1)!;
        if (isPdfLinkText(link.toPlainText().replaceAll(RegExp(r'[\uFFFC]'), ''))) {
          widget.onAttachmentPdfTap?.call(id, link.refOrdinal);
        } else {
          widget.onAttachmentLink?.call(id);
        }
        return;
      }
      if (!_launchBrowser(href)) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(href)));
      }
    }
  }

  Future<void> _showWebLinkMenu(String href, Offset pos) async {
    final value = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(pos.dx, pos.dy, pos.dx, pos.dy),
      items: const [
        PopupMenuItem(value: 'open', child: Text('打开')),
        PopupMenuItem(value: 'copy', child: Text('复制链接')),
      ],
    );
    if (!mounted || value == null) {
      return;
    }
    if (value == 'open') {
      if (!_launchBrowser(href)) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(href)));
      }
    } else if (value == 'copy') {
      await Clipboard.setData(ClipboardData(text: href));
    }
  }

  MarkdownLinkSpan? _linkAt(Offset global) {
    final root = _bodyKey.currentContext?.findRenderObject();
    if (root == null) {
      return null;
    }
    MarkdownLinkSpan? found;
    void visit(RenderObject node) {
      if (found != null) {
        return;
      }
      if (node is RenderParagraph) {
        final local = node.globalToLocal(global);
        if (local.dx >= 0 &&
            local.dy >= 0 &&
            local.dx <= node.size.width &&
            local.dy <= node.size.height) {
          final pos = node.getPositionForOffset(local);
          found = _findLinkSpan(node.text, pos.offset, 0, null);
        }
      } else if (node is RenderEditable) {
        final local = node.globalToLocal(global);
        if (local.dx >= 0 &&
            local.dy >= 0 &&
            local.dx <= node.size.width &&
            local.dy <= node.size.height) {
          final pos = node.getPositionForPoint(global);
          found = _findLinkSpan(node.text ?? const TextSpan(), pos.offset, 0, null);
        }
      }
      node.visitChildren(visit);
    }

    visit(root);
    return found;
  }

  MarkdownLinkSpan? _findLinkSpan(
      InlineSpan node, int offset, int base, MarkdownLinkSpan? link) {
    final nextLink = node is MarkdownLinkSpan ? node : link;
    if (node is TextSpan && node.children == null) {
      final text = node.text ?? '';
      if (offset >= base && offset < base + text.length) {
        return nextLink;
      }
      return null;
    }
    if (node is TextSpan) {
      var cur = base;
      for (final child in node.children!) {
        final hit = _findLinkSpan(child, offset, cur, nextLink);
        if (hit != null) {
          return hit;
        }
        cur += child.toPlainText().length;
      }
      return null;
    }
    if (offset >= base && offset < base + node.toPlainText().length) {
      return nextLink;
    }
    return null;
  }

  bool _launchBrowser(String href) {
    if (kIsWeb) {
      return false;
    }
    final uri = Uri.tryParse(href);
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
      return false;
    }
    final override = widget.browserLauncherOverride;
    if (override != null) {
      override(href);
    } else if (Platform.isMacOS) {
      Process.run('open', [href]);
    } else if (Platform.isLinux) {
      Process.run('xdg-open', [href]);
    } else if (Platform.isWindows) {
      Process.run('cmd', ['/c', 'start', '', href]);
    } else {
      return false;
    }
    return true;
  }

  bool _openInBrowser(String href) {
    if (kIsWeb) {
      return false;
    }
    final pressed = Platform.isMacOS
        ? HardwareKeyboard.instance.isMetaPressed
        : HardwareKeyboard.instance.isControlPressed;
    if (!pressed) {
      return false;
    }
    final uri = Uri.tryParse(href);
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
      return false;
    }
    final override = widget.browserLauncherOverride;
    if (override != null) {
      override(href);
    } else if (Platform.isMacOS) {
      Process.run('open', [href]);
    } else if (Platform.isLinux) {
      Process.run('xdg-open', [href]);
    } else if (Platform.isWindows) {
      Process.run('cmd', ['/c', 'start', '', href]);
    } else {
      return false;
    }
    return true;
  }
}

class _TaskCheckbox extends StatefulWidget {
  const _TaskCheckbox({
    required this.checked,
    required this.lineHeight,
    this.onTap,
    this.tint,
  });

  final bool checked;
  final double lineHeight;
  final VoidCallback? onTap;
  final Color? tint;

  @override
  State<_TaskCheckbox> createState() => _TaskCheckboxState();
}

class _TaskCheckboxState extends State<_TaskCheckbox> {
  bool _hover = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final t = inkOf(context);
    final interactive = widget.onTap != null;
    final tint = widget.tint;
    final fill =
        tint == null ? t.accent : readableOn(tint, t.paper, ratio: 3);
    final hover =
        tint == null ? t.accentText : readableOn(tint, t.paper);
    return MouseRegion(
      cursor: interactive ? SystemMouseCursors.click : MouseCursor.defer,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() {
        _hover = false;
        _pressed = false;
      }),
      child: GestureDetector(
        onTap: widget.onTap,
        onTapDown: interactive ? (_) => setState(() => _pressed = true) : null,
        onTapUp: (_) => setState(() => _pressed = false),
        onTapCancel: () => setState(() => _pressed = false),
        behavior: HitTestBehavior.opaque,
        child: Padding(
          padding: const EdgeInsets.only(right: 4),
          child: SizedBox(
            width: 28,
            height: widget.lineHeight,
            child: Center(
              child: Opacity(
                opacity: _pressed ? 0.7 : 1,
                child: Icon(
                  widget.checked
                      ? Icons.check_box
                      : Icons.check_box_outline_blank,
                  size: 20,
                  color: interactive && _hover ? hover : fill,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
TextAlign? _centerResizedAssetBlock(
    md.Element element, Map<String, double> widths) {
  if (widths.isEmpty || !_hasResizedAsset(element, widths)) {
    return null;
  }
  return TextAlign.center;
}

bool _hasResizedAsset(md.Node node, Map<String, double> widths) {
  if (node is! md.Element) {
    return false;
  }
  final src = node.attributes['src'] ?? node.attributes['href'] ?? '';
  final m = AttachmentStore.refPattern.firstMatch(src);
  if (m != null && widths.containsKey(m.group(1))) {
    return true;
  }
  for (final child in node.children ?? const <md.Node>[]) {
    if (_hasResizedAsset(child, widths)) {
      return true;
    }
  }
  return false;
}

bool _wideAssetBlock(md.Element element) {
  if (element.tag == 'img' &&
      AttachmentStore.refPattern.hasMatch(element.attributes['src'] ?? '')) {
    return true;
  }
  if (element.tag == 'a' &&
      AttachmentStore.refPattern.hasMatch(element.attributes['href'] ?? '')) {
    final text = element.textContent;
    if (isPdfLinkText(text) ||
        isMarkdownLinkText(text) ||
        (clipPageEmbedSupported && isClipPageLinkText(text))) {
      return true;
    }
  }
  for (final child in element.children ?? const <md.Node>[]) {
    if (child is md.Element && _wideAssetBlock(child)) {
      return true;
    }
  }
  return false;
}

class _ChainLinkBuilder extends MarkdownElementBuilder {
  _ChainLinkBuilder(this._chain);

  final List<MarkdownElementBuilder> _chain;

  @override
  Widget? visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    for (final builder in _chain) {
      final built = builder.visitElementAfterWithContext(
          context, element, preferredStyle, parentStyle);
      if (built != null) {
        return built;
      }
    }
    return null;
  }
}
