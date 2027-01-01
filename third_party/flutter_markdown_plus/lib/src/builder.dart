// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:markdown/markdown.dart' as md;

import '_functions_io.dart' if (dart.library.js_interop) '_functions_web.dart';
import 'highlight.dart';
import 'soft_break_paragraphs.dart';
import 'style_sheet.dart';
import 'toc.dart';
import 'widget.dart';

final List<String> _kBlockTags = <String>[
  'p',
  'h1',
  'h2',
  'h3',
  'h4',
  'h5',
  'h6',
  'li',
  'blockquote',
  'pre',
  'ol',
  'ul',
  'hr',
  'table',
  'thead',
  'tbody',
  'tr',
  'section',
];

const List<String> _kListTags = <String>['ul', 'ol'];

bool _isBlockTag(String? tag) => _kBlockTags.contains(tag);

bool _isListTag(String tag) => _kListTags.contains(tag);

int? _tocHeadingLevel(String tag) {
  if (tag.length == 2 && tag.codeUnitAt(0) == 0x68) {
    final int level = tag.codeUnitAt(1) - 0x30;
    if (level >= 1 && level <= 6) {
      return level;
    }
  }
  return null;
}

class _BlockElement {
  _BlockElement(this.tag);

  final String? tag;
  final List<Widget> children = <Widget>[];

  int nextListIndex = 0;
}

class _TableElement {
  final List<TableRow> rows = <TableRow>[];
}

/// A collection of widgets that should be placed adjacent to (inline with)
/// other inline elements in the same parent block.
///
/// Inline elements can be textual (a/em/strong) represented by [Text.rich]
/// widgets or images (img) represented by [Image.network] widgets.
///
/// Inline elements can be nested within other inline elements, inheriting their
/// parent's style along with the style of the block they are in.
///
/// When laying out inline widgets, first, any adjacent Text.rich widgets are
/// merged, then, all inline widgets are enclosed in a parent [Wrap] widget.
class _InlineElement {
  _InlineElement(this.tag, {this.style});

  final String? tag;

  /// Created by merging the style defined for this element's [tag] in the
  /// delegate's [MarkdownStyleSheet] with the style of its parent.
  final TextStyle? style;

  final List<Widget> children = <Widget>[];
}

/// A delegate used by [MarkdownBuilder] to control the widgets it creates.
abstract class MarkdownBuilderDelegate {
  /// Returns the [BuildContext] of the [MarkdownWidget].
  ///
  /// The context will be passed down to the
  /// [MarkdownElementBuilder.visitElementBefore] method and allows elements to
  /// get information from the context.
  BuildContext get context;

  /// Returns a gesture recognizer to use for an `a` element with the given
  /// text, `href` attribute, and title.
  GestureRecognizer createLink(String text, String? href, String title);

  /// Returns formatted text to use to display the given contents of a `pre`
  /// element.
  ///
  /// The `styleSheet` is the value of [MarkdownBuilder.styleSheet].
  TextSpan formatText(MarkdownStyleSheet styleSheet, String code);

  GlobalKey paragraphKey(int ordinal);

  GlobalKey assetKey(String id);
}

/// A [TextSpan] for a markdown link that behaves as plain selectable text.
///
/// Carries [href] (and an optional attachment [refOrdinal]) so the host app can
/// implement modifier-click / right-click gestures without attaching a gesture
/// recognizer (which would steal taps from selection and force a click cursor).
class MarkdownLinkCursor extends ChangeNotifier {
  MarkdownLinkCursor([this._value]);

  MouseCursor? _value;

  MouseCursor? get value => _value;

  set value(MouseCursor? next) {
    if (next == _value) {
      return;
    }
    _value = next;
    notifyListeners();
  }
}

class MarkdownLinkSpan extends TextSpan {
  const MarkdownLinkSpan({
    this.href,
    this.refOrdinal = -1,
    this.cursorRef,
    super.text,
    super.children,
    super.style,
    super.recognizer,
    super.mouseCursor,
    super.semanticsLabel,
  });

  final String? href;
  final int refOrdinal;
  final MarkdownLinkCursor? cursorRef;

  @override
  MouseCursor get cursor => cursorRef != null
      ? (cursorRef!.value ?? MouseCursor.defer)
      : mouseCursor;

  MarkdownLinkSpan rebuild({
    String? text,
    List<InlineSpan>? children,
    TextStyle? style,
    GestureRecognizer? recognizer,
    MouseCursor? mouseCursor,
    String? semanticsLabel,
  }) =>
      MarkdownLinkSpan(
        href: href,
        refOrdinal: refOrdinal,
        cursorRef: cursorRef,
        text: children != null ? null : (text ?? this.text),
        children: children ?? this.children,
        style: style ?? this.style,
        recognizer: recognizer ?? this.recognizer,
        mouseCursor: mouseCursor ?? this.mouseCursor,
        semanticsLabel: semanticsLabel ?? this.semanticsLabel,
      );
}

/// Rebuilds [src] preserving link metadata when it is a [MarkdownLinkSpan].
TextSpan preserveLinkSpan(
  TextSpan src, {
  String? text,
  List<InlineSpan>? children,
  TextStyle? style,
  GestureRecognizer? recognizer,
  MouseCursor? mouseCursor,
  String? semanticsLabel,
}) {
  if (src is MarkdownLinkSpan) {
    return src.rebuild(
      text: text,
      children: children,
      style: style,
      recognizer: recognizer,
      mouseCursor: mouseCursor,
      semanticsLabel: semanticsLabel,
    );
  }
  // TextSpan renders text before children; keeping both would duplicate the
  // content, so explicit children always replace the original text.
  return TextSpan(
    text: children != null ? null : (text ?? src.text),
    children: children ?? src.children,
    style: style ?? src.style,
    recognizer: recognizer ?? src.recognizer,
    mouseCursor: mouseCursor ?? src.mouseCursor,
    semanticsLabel: semanticsLabel ?? src.semanticsLabel,
  );
}

/// Builds a [Widget] tree from parsed Markdown.
///
/// See also:
///
///  * [Markdown], which is a widget that parses and displays Markdown.
class MarkdownBuilder implements md.NodeVisitor {
  /// Creates an object that builds a [Widget] tree from parsed Markdown.
  MarkdownBuilder({
    required this.delegate,
    required this.selectable,
    required this.styleSheet,
    required this.imageDirectory,
    required this.imageBuilder,
    required this.checkboxBuilder,
    required this.bulletBuilder,
    required this.builders,
    required this.paddingBuilders,
    required this.listItemCrossAxisAlignment,
    this.fitContent = false,
    this.softLineBreak = false,
    this.highlightQuery,
    this.highlightColor,
    this.highlightActiveIndex = -1,
    this.highlightActiveColor,
    this.highlightActiveInk,
    this.highlightController,
    this.tocController,
    this.linkRefOrdinal,
    this.linkMouseCursor,
    this.linkCursorRef,
    this.gutter = 0,
    this.columnWidth,
    this.wideBlockPredicate,
    this.blockTextAlign,
  });

  /// A delegate that controls how link and `pre` elements behave.
  final MarkdownBuilderDelegate delegate;

  /// Assigns an attachment occurrence ordinal to a link href, or -1.
  final int Function(String href, String text)? linkRefOrdinal;

  /// Cursor applied to link spans; null keeps the plain selectable-text cursor.
  final MouseCursor? linkMouseCursor;

  final MarkdownLinkCursor? linkCursorRef;

  /// Horizontal inset moved from an ancestor padding into each root block so
  /// clicks in the margin still start text selection.
  final double gutter;

  final double? columnWidth;

  final TextAlign? Function(md.Element element)? blockTextAlign;
  TextAlign? _blockTextAlignOverride;

  final bool Function(md.Element element)? wideBlockPredicate;

  final String? highlightQuery;

  final Color? highlightColor;

  final int highlightActiveIndex;

  final Color? highlightActiveColor;

  final Color? highlightActiveInk;

  final MarkdownHighlightController? highlightController;

  final MarkdownTocController? tocController;

  /// If true, the text is selectable.
  ///
  /// Defaults to false.
  final bool selectable;

  /// Defines which [TextStyle] objects to use for each type of element.
  final MarkdownStyleSheet styleSheet;

  /// The base directory holding images referenced by Img tags with local or network file paths.
  final String? imageDirectory;

  /// Call when build an image widget.
  final MarkdownImageBuilder? imageBuilder;

  /// Call when build a checkbox widget.
  final MarkdownCheckboxBuilder? checkboxBuilder;

  /// Called when building a custom bullet.
  final MarkdownBulletBuilder? bulletBuilder;

  /// Call when build a custom widget.
  final Map<String, MarkdownElementBuilder> builders;

  /// Call when build a padding for widget.
  final Map<String, MarkdownPaddingBuilder> paddingBuilders;

  /// Whether to allow the widget to fit the child content.
  final bool fitContent;

  /// Controls the cross axis alignment for the bullet and list item content
  /// in lists.
  ///
  /// Defaults to [MarkdownListItemCrossAxisAlignment.baseline], which
  /// does not allow for intrinsic height measurements.
  final MarkdownListItemCrossAxisAlignment listItemCrossAxisAlignment;

  /// The soft line break is used to identify the spaces at the end of aline of
  /// text and the leading spaces in the immediately following the line of text.
  ///
  /// Default these spaces are removed in accordance with the Markdown
  /// specification on soft line breaks when lines of text are joined.
  final bool softLineBreak;

  final List<String> _listIndents = <String>[];
  final List<_BlockElement> _blocks = <_BlockElement>[];
  final List<_TableElement> _tables = <_TableElement>[];
  final List<_InlineElement> _inlines = <_InlineElement>[];
  final List<GestureRecognizer> _linkHandlers = <GestureRecognizer>[];
  final List<String?> _linkHrefs = <String?>[];
  final List<int> _linkOrdinals = <int>[];
  int _highlightParagraphOrdinal = 0;
  int _paragraphOrdinal = 0;
  final Map<String, int> _assetOrdinals = <String, int>{};
  String? _currentBlockTag;
  String? _lastVisitedTag;
  bool _isInBlockquote = false;

  /// Returns widgets that display the given Markdown nodes.
  ///
  /// The returned widgets are typically used as children in a [ListView].
  List<Widget> build(List<md.Node> nodes) {
    _listIndents.clear();
    _blocks.clear();
    _tables.clear();
    _inlines.clear();
    _linkHandlers.clear();
    _isInBlockquote = false;
    _highlightParagraphOrdinal = 0;
    _paragraphOrdinal = 0;
    _assetOrdinals.clear();
    highlightController?.reset();
    tocController?.beginBuild();

    builders.forEach((String key, MarkdownElementBuilder value) {
      if (value.isBlockElement()) {
        _kBlockTags.add(key);
      }
    });

    _blocks.add(_BlockElement(null));

    for (final md.Node node in nodes) {
      assert(_blocks.length == 1);
      node.accept(this);
    }

    _addAnonymousBlockIfNeeded();

    assert(_tables.isEmpty);
    assert(_inlines.isEmpty);
    assert(!_isInBlockquote);
    highlightController?.recorded();
    tocController?.endBuild();
    return _blocks.single.children;
  }

  @override
  bool visitElementBefore(md.Element element) {
    final String tag = element.tag;
    _currentBlockTag ??= tag;
    _lastVisitedTag = tag;

    if (builders.containsKey(tag)) {
      builders[tag]!.visitElementBefore(element);
    }

    if (paddingBuilders.containsKey(tag)) {
      paddingBuilders[tag]!.visitElementBefore(element);
    }

    int? start;
    final bool isBlock = _isBlockTag(tag) || (builders.containsKey(tag) && builders[tag]!.isBlockElement());
    if (isBlock) {
      _addAnonymousBlockIfNeeded();
      if (_isListTag(tag)) {
        _listIndents.add(tag);
        if (element.attributes['start'] != null) {
          start = int.parse(element.attributes['start']!) - 1;
        }
      } else if (tag == 'blockquote') {
        _isInBlockquote = true;
      } else if (tag == 'table') {
        _tables.add(_TableElement());
      } else if (tag == 'tr') {
        final int length = _tables.single.rows.length;
        Decoration? decoration = styleSheet.tableCellsDecoration;

        if (length == 0) {
          decoration = styleSheet.tableHeadCellsDecoration ?? styleSheet.tableCellsDecoration;
        } else if (length.isEven) {
          decoration = styleSheet.tableCellsDecoration;
        } else {
          decoration = null;
        }
        _tables.single.rows.add(TableRow(
          decoration: decoration,
          // TODO(stuartmorgan): This should be fixed, not suppressed; enabling
          // this lint warning exposed that the builder is modifying the
          // children of TableRows, even though they are @immutable.
          // ignore: prefer_const_literals_to_create_immutables
          children: <Widget>[],
        ));
      }
      final _BlockElement bElement = _BlockElement(tag);
      if (start != null) {
        bElement.nextListIndex = start;
      }
      _blocks.add(bElement);
      _blockTextAlignOverride = blockTextAlign?.call(element);
    } else {
      if (tag == 'a') {
        final String? text = extractTextFromElement(element);
        // Don't add empty links
        if (text == null) {
          return false;
        }
        final String? destination = element.attributes['href'];
        final String title = element.attributes['title'] ?? '';

        _linkHandlers.add(
          delegate.createLink(text, destination, title),
        );
        _linkHrefs.add(destination);
        _linkOrdinals.add(destination == null
            ? -1
            : (linkRefOrdinal?.call(destination, text) ?? -1));
      }

      _addParentInlineIfNeeded(_blocks.last.tag);

      // The Markdown parser passes empty table data tags for blank
      // table cells. Insert a text node with an empty string in this
      // case for the table cell to get properly created.
      if (element.tag == 'td' && element.children != null && element.children!.isEmpty) {
        element.children!.add(md.Text(''));
      }

      final TextStyle? parentStyle = _inlines.last.style;
      final TextStyle? tagStyle = styleSheet.styles[tag];
      _inlines.add(_InlineElement(tag, style: parentStyle != null ? parentStyle.merge(tagStyle) : tagStyle));
    }

    return true;
  }

  /// Returns the text, if any, from [element] and its descendants.
  String? extractTextFromElement(md.Node element) {
    return element is md.Element && (element.children?.isNotEmpty ?? false)
        ? element.children!.map((md.Node e) => e is md.Text ? e.text : extractTextFromElement(e)).join()
        : (element is md.Element && (element.attributes.isNotEmpty) ? element.attributes['alt'] : '');
  }

  @override
  void visitText(md.Text text) {
    // Don't allow text directly under the root.
    if (_blocks.last.tag == null) {
      return;
    }

    _addParentInlineIfNeeded(_blocks.last.tag);

    // Define trim text function to remove spaces from text elements in
    // accordance with Markdown specifications.
    String trimText(String text) {
      // The leading spaces pattern is used to identify spaces
      // at the beginning of a line of text.
      final RegExp leadingSpacesPattern = RegExp(r'^ *');

      // The soft line break is used to identify the spaces at the end of a line
      // of text and the leading spaces in the immediately following the line
      // of text. These spaces are removed in accordance with the Markdown
      // specification on soft line breaks when lines of text are joined.
      final RegExp softLineBreakPattern = RegExp(r' ?\n *');

      // Leading spaces following a hard line break are ignored.
      // https://github.github.com/gfm/#example-657
      // Leading spaces in paragraph or list item are ignored
      // https://github.github.com/gfm/#example-192
      // https://github.github.com/gfm/#example-236
      if (const <String>['ul', 'ol', 'li', 'p', 'br'].contains(_lastVisitedTag)) {
        text = text.replaceAll(leadingSpacesPattern, '');
      }

      if (softLineBreak) {
        return text;
      }
      return text.replaceAll(softLineBreakPattern, ' ');
    }

    Widget? child;
    if (_blocks.isNotEmpty && builders.containsKey(_blocks.last.tag)) {
      child = builders[_blocks.last.tag!]!.visitText(text, styleSheet.styles[_blocks.last.tag!]);
    } else if (_blocks.last.tag == 'pre') {
      final EdgeInsets basePadding =
          styleSheet.codeblockPadding ?? EdgeInsets.zero;
      final Widget rt = _finalizeWidget(_buildRichText(
          delegate.formatText(styleSheet, text.text),
          highlight: true));
      child = Padding(
        padding: basePadding.copyWith(
            right: math.max(basePadding.right, _kCodeCopyReservedWidth)),
        child: rt,
      );
    } else {
      child = _buildRichText(
        _linkHandlers.isNotEmpty
            ? MarkdownLinkSpan(
                href: _linkHrefs.last,
                refOrdinal: _linkOrdinals.last,
                cursorRef: linkCursorRef,
                style: _inlines.last.style,
                mouseCursor: linkMouseCursor,
                text: trimText(text.text),
              )
            : TextSpan(
                style: _inlines.last.style,
                text: trimText(text.text),
              ),
        textAlign:
            _blockTextAlignOverride ?? _textAlignForBlockTag(_currentBlockTag),
      );
    }
    if (child != null) {
      _inlines.last.children.add(child);
    }

    _lastVisitedTag = null;
  }

  @override
  void visitElementAfter(md.Element element) {
    final String tag = element.tag;

    final bool isBlock = _isBlockTag(tag) || (builders.containsKey(tag) && builders[tag]!.isBlockElement());
    if (isBlock) {
      _addAnonymousBlockIfNeeded();

      final _BlockElement current = _blocks.removeLast();
      final blockAlign = _blockTextAlignOverride;
      _blockTextAlignOverride = null;

      Widget defaultChild() {
        if (current.children.isNotEmpty) {
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: fitContent
                ? CrossAxisAlignment.start
                : blockAlign == TextAlign.center
                    ? CrossAxisAlignment.center
                    : CrossAxisAlignment.stretch,
            children: current.children,
          );
        } else {
          return const SizedBox();
        }
      }

      Widget child = builders[tag]?.visitElementAfterWithContext(
            delegate.context,
            element,
            styleSheet.styles[tag],
            _inlines.isNotEmpty ? _inlines.last.style : null,
          ) ??
          defaultChild();
      if (builders.containsKey(tag) && (tag == 'img' || tag == 'a')) {
        child = KeyedSubtree(key: _assetStateKey(element), child: child);
      }

      if (_isListTag(tag)) {
        assert(_listIndents.isNotEmpty);
        _listIndents.removeLast();
      } else if (tag == 'li') {
        if (_listIndents.isNotEmpty) {
          if (element.children!.isEmpty) {
            element.children!.add(md.Text(''));
          }
          Widget bullet;
          final dynamic el = element.children![0];
          if (el is md.Element && el.attributes['type'] == 'checkbox') {
            final bool val = el.attributes.containsKey('checked');
            bullet = _buildCheckbox(val);
          } else {
            bullet = _buildBullet(_listIndents.last);
          }
          child = Row(
            mainAxisSize: fitContent ? MainAxisSize.min : MainAxisSize.max,
            textBaseline:
                listItemCrossAxisAlignment == MarkdownListItemCrossAxisAlignment.start ? null : TextBaseline.alphabetic,
            crossAxisAlignment: listItemCrossAxisAlignment == MarkdownListItemCrossAxisAlignment.start
                ? CrossAxisAlignment.start
                : CrossAxisAlignment.baseline,
            children: <Widget>[
              SizedBox(
                width:
                    styleSheet.listIndent! + styleSheet.listBulletPadding!.left + styleSheet.listBulletPadding!.right,
                child: bullet,
              ),
              Flexible(
                fit: fitContent ? FlexFit.loose : FlexFit.tight,
                child: child,
              )
            ],
          );
        }
      } else if (tag == 'table') {
        if (styleSheet.tableColumnWidth is FixedColumnWidth || styleSheet.tableColumnWidth is IntrinsicColumnWidth) {
          child = _ScrollControllerBuilder(
            builder: (BuildContext context, ScrollController tableScrollController, Widget? child) {
              return Scrollbar(
                controller: tableScrollController,
                thumbVisibility: styleSheet.tableScrollbarThumbVisibility,
                child: SingleChildScrollView(
                  controller: tableScrollController,
                  scrollDirection: Axis.horizontal,
                  padding: styleSheet.tablePadding,
                  child: child,
                ),
              );
            },
            child: _buildTable(),
          );
        } else {
          child = _buildTable();
        }
      } else if (tag == 'blockquote') {
        _isInBlockquote = false;
        child = DecoratedBox(
          decoration: styleSheet.blockquoteDecoration!,
          child: Padding(
            padding: styleSheet.blockquotePadding!,
            child: child,
          ),
        );
      } else if (tag == 'pre') {
        final BoxDecoration? decoration =
            styleSheet.codeblockDecoration is BoxDecoration
                ? styleSheet.codeblockDecoration as BoxDecoration
                : null;
        String code = element.textContent;
        if (code.endsWith('\n')) {
          code = code.substring(0, code.length - 1);
        }
        child = Stack(
          children: <Widget>[
            Container(
              clipBehavior: Clip.hardEdge,
              decoration: styleSheet.codeblockDecoration,
              child: child,
            ),
            Positioned(
              top: 6,
              right: 6,
              child: _CodeCopyButton(
                text: code,
                backgroundColor: decoration?.color,
                foregroundColor: styleSheet.code?.color,
              ),
            ),
          ],
        );
      } else if (tag == 'hr') {
        if (!builders.containsKey(tag)) {
          child = Container(decoration: styleSheet.horizontalRuleDecoration);
        }
      }

      if (tag == 'hr' && paddingBuilders.containsKey(tag)) {
        child = Padding(
          padding: paddingBuilders[tag]!.getPadding(),
          child: child,
        );
      }

      final int? tocLevel = _tocHeadingLevel(tag);
      if (tocLevel != null && tocController != null) {
        child = KeyedSubtree(
          key: tocController!.recordHeading(tocLevel, element.textContent),
          child: child,
        );
      }

      final centerWide = columnWidth != null &&
          tag == 'p' &&
          (wideBlockPredicate?.call(element) ?? false) &&
          (blockTextAlign?.call(element) ?? TextAlign.start) ==
              TextAlign.center;
      if (gutter > 0 && _blocks.length == 1 && !centerWide) {
        child = _GutterBox(
          inset: gutter,
          clampHits: !_isListTag(tag) && tag != 'table',
          child: child,
        );
      }

      if (columnWidth != null && _blocks.length == 1) {
        final cap = columnWidth! + gutter * 2;
        if (tag == 'p' && (wideBlockPredicate?.call(element) ?? false)) {
          final built = child;
          if (centerWide) {
            child = SizedBox(
              width: double.infinity,
              child: Center(child: built),
            );
          } else {
            child = LayoutBuilder(builder: (context, constraints) {
              final left = (constraints.maxWidth - cap) / 2;
              return Padding(
                padding: EdgeInsets.only(left: left > 0 ? left : 0),
                child: built,
              );
            });
          }
        } else {
          child = Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: cap),
              child: child,
            ),
          );
        }
      }

      if (tag == 'p' &&
          element.attributes.containsKey(blankGapBeforeAttribute) &&
          _blocks.last.children.isNotEmpty) {
        final TextStyle? pStyle = styleSheet.p;
        final double gap =
            (pStyle?.fontSize ?? 16) * (pStyle?.height ?? 1);
        _blocks.last.children.add(SizedBox(height: gap));
      }
      _addBlockChild(child);
    } else {
      final _InlineElement current = _inlines.removeLast();
      final _InlineElement parent = _inlines.last;
      EdgeInsets padding = EdgeInsets.zero;

      if (paddingBuilders.containsKey(tag)) {
        padding = paddingBuilders[tag]!.getPadding();
      }

      if (builders.containsKey(tag)) {
        final Widget? child = builders[tag]!.visitElementAfterWithContext(
          delegate.context,
          element,
          styleSheet.styles[tag],
          parent.style,
        );
        // The link handler is always pushed in visitElementBefore; pop it here
        // whether the custom builder replaced the link or fell back to the
        // default link spans (child == null).
        if (tag == 'a') {
          _linkHandlers.removeLast();
          _linkHrefs.removeLast();
          _linkOrdinals.removeLast();
        }
        if (child != null) {
          // The returned widget represents the entire element, so discard all
          // existing inline children — replacing only children[0] leaves any
          // siblings (e.g. link text split on a `_`/`*` delimiter) to leak
          // through to the parent and render twice. See issue #132.
          final Widget keyed = (tag == 'img' || tag == 'a')
              ? KeyedSubtree(key: _assetStateKey(element), child: child)
              : child;
          current.children
            ..clear()
            ..add(keyed);
        }
      } else if (tag == 'img') {
        // create an image widget for this image
        current.children.add(_buildPadding(
          padding,
          _buildImage(
            element.attributes['src']!,
            element.attributes['title'],
            element.attributes['alt'],
          ),
        ));
      } else if (tag == 'br') {
        current.children.add(_buildRichText(const TextSpan(text: '\n')));
      } else if (tag == 'th' || tag == 'td') {
        final bool isHeaderCell = tag == 'th';
        TextAlign? align;
        final String? alignAttribute = element.attributes['align'];
        if (alignAttribute == null) {
          align = tag == 'th' ? styleSheet.tableHeadAlign : TextAlign.left;
        } else {
          switch (alignAttribute) {
            case 'left':
              align = TextAlign.left;
            case 'center':
              align = TextAlign.center;
            case 'right':
              align = TextAlign.right;
          }
        }
        final Widget child = _buildTableCell(
          _mergeInlineChildren(current.children, align),
          textAlign: align,
          isHeader: isHeaderCell,
        );
        _tables.single.rows.last.children.add(child);
      } else if (tag == 'a') {
        if (!builders.containsKey('a')) {
          _linkHandlers.removeLast();
        }
      } else if (tag == 'sup') {
        final Widget c = current.children.last;
        TextSpan? textSpan;
        if (c is Text && c.textSpan is TextSpan) {
          textSpan = c.textSpan! as TextSpan;
        } else if (c is SelectableText && c.textSpan is TextSpan) {
          textSpan = c.textSpan;
        }
        if (textSpan != null) {
          final Widget richText = _buildRichText(
            TextSpan(
              recognizer: textSpan.recognizer,
              mouseCursor: textSpan.mouseCursor,
              text: element.textContent,
              style: textSpan.style?.copyWith(
                fontFeatures: <FontFeature>[
                  const FontFeature.enable('sups'),
                  if (styleSheet.superscriptFontFeatureTag != null)
                    FontFeature.enable(styleSheet.superscriptFontFeatureTag!),
                ],
              ),
            ),
            highlight: true,
          );
          current.children.removeLast();
          current.children.add(_finalizeWidget(richText));
        }
      }

      if (current.children.isNotEmpty) {
        parent.children.addAll(current.children);
      }
    }
    if (_currentBlockTag == tag) {
      _currentBlockTag = null;
    }
    _lastVisitedTag = tag;
  }

  Widget _buildTable() {
    final Table table = Table(
      defaultColumnWidth: styleSheet.tableColumnWidth!,
      defaultVerticalAlignment: styleSheet.tableVerticalAlignment,
      border: styleSheet.tableBorder,
      children: _tables.removeLast().rows,
    );

    // Clip the table to the border radius if one is specified
    final BorderRadiusGeometry? borderRadius = styleSheet.tableBorder?.borderRadius;
    if (borderRadius != null) {
      return ClipRRect(
        borderRadius: borderRadius,
        child: table,
      );
    }

    return table;
  }

  Widget _buildImage(String src, String? title, String? alt) {
    final List<String> parts = src.split('#');
    if (parts.isEmpty) {
      return const SizedBox();
    }

    final String path = parts.first;
    double? width;
    double? height;
    if (parts.length == 2) {
      final List<String> dimensions = parts.last.split('x');
      if (dimensions.length == 2) {
        width = double.tryParse(dimensions[0]);
        height = double.tryParse(dimensions[1]);
      }
    }

    final Uri? uri = Uri.tryParse(path);

    if (uri == null) {
      return const SizedBox();
    }

    Widget child;
    if (imageBuilder != null) {
      child = imageBuilder!(uri, title, alt);
    } else {
      child = kDefaultImageBuilder(uri, imageDirectory, width, height);
    }

    if (_linkHandlers.isNotEmpty) {
      final TapGestureRecognizer recognizer = _linkHandlers.last as TapGestureRecognizer;
      return MouseRegion(
        cursor: SystemMouseCursors.text,
        child: GestureDetector(
          onTap: () {
            final bool opened = defaultTargetPlatform == TargetPlatform.macOS ||
                    defaultTargetPlatform == TargetPlatform.iOS
                ? HardwareKeyboard.instance.isMetaPressed
                : HardwareKeyboard.instance.isControlPressed;
            if (opened) {
              recognizer.onTap?.call();
            }
          },
          child: child,
        ),
      );
    } else {
      return child;
    }
  }

  Widget _buildCheckbox(bool checked) {
    if (checkboxBuilder != null) {
      return checkboxBuilder!(checked);
    }
    return Padding(
      padding: styleSheet.listBulletPadding!,
      child: Icon(
        checked ? Icons.check_box : Icons.check_box_outline_blank,
        size: styleSheet.checkbox!.fontSize,
        color: styleSheet.checkbox!.color,
      ),
    );
  }

  Widget _buildBullet(String listTag) {
    final int index = _blocks.last.nextListIndex;
    final bool isUnordered = listTag == 'ul';

    if (bulletBuilder != null) {
      return Padding(
        padding: styleSheet.listBulletPadding!,
        child: bulletBuilder!(
          MarkdownBulletParameters(
            index: index,
            style: isUnordered ? BulletStyle.unorderedList : BulletStyle.orderedList,
            nestLevel: _listIndents.length - 1,
          ),
        ),
      );
    }

    if (isUnordered) {
      return Padding(
        padding: styleSheet.listBulletPadding!,
        child: Text(
          '•',
          textAlign: TextAlign.center,
          style: styleSheet.listBullet,
        ),
      );
    }

    return Padding(
      padding: styleSheet.listBulletPadding!,
      child: Text(
        '${index + 1}.',
        textAlign: TextAlign.right,
        style: styleSheet.listBullet,
      ),
    );
  }

  Widget _buildTableCell(List<Widget?> children, {TextAlign? textAlign, bool isHeader = false}) {
    final EdgeInsets cellPadding = isHeader && styleSheet.tableHeadCellsPadding != null
        ? styleSheet.tableHeadCellsPadding!
        : styleSheet.tableCellsPadding!;

    final TextStyle cellStyle =
        isHeader && styleSheet.tableHead != null ? styleSheet.tableHead! : styleSheet.tableBody!;

    return TableCell(
      child: Padding(
        padding: cellPadding,
        child: DefaultTextStyle(
          style: cellStyle,
          textAlign: textAlign,
          child: Wrap(
            alignment: switch (textAlign) {
              TextAlign.left => WrapAlignment.start,
              TextAlign.center => WrapAlignment.center,
              TextAlign.right => WrapAlignment.end,
              _ => WrapAlignment.start,
            },
            children: children as List<Widget>,
          ),
        ),
      ),
    );
  }

  Widget _buildPadding(EdgeInsets padding, Widget child) {
    if (padding == EdgeInsets.zero) {
      return child;
    }

    return Padding(padding: padding, child: child);
  }

  void _addParentInlineIfNeeded(String? tag) {
    if (_inlines.isEmpty) {
      _inlines.add(_InlineElement(
        tag,
        style: _isInBlockquote ? styleSheet.blockquote : (tag != null ? styleSheet.styles[tag] : null),
      ));
    }
  }

  void _addBlockChild(Widget child) {
    final _BlockElement parent = _blocks.last;
    if (parent.children.isNotEmpty) {
      parent.children.add(SizedBox(height: styleSheet.blockSpacing));
    }
    parent.children.add(child);
    parent.nextListIndex += 1;
  }

  Alignment _blockHitAlignment(WrapAlignment alignment) {
    switch (alignment) {
      case WrapAlignment.center:
        return Alignment.center;
      case WrapAlignment.end:
        return Alignment.centerRight;
      default:
        return Alignment.centerLeft;
    }
  }

  void _addAnonymousBlockIfNeeded() {
    if (_inlines.isEmpty) {
      return;
    }

    WrapAlignment blockAlignment = WrapAlignment.start;
    TextAlign textAlign = TextAlign.start;
    EdgeInsets textPadding = EdgeInsets.zero;
    if (_isBlockTag(_currentBlockTag)) {
      blockAlignment = _wrapAlignmentForBlockTag(_currentBlockTag);
      textAlign =
          _blockTextAlignOverride ?? _textAlignForBlockTag(_currentBlockTag);
      textPadding = _textPaddingForBlockTag(_currentBlockTag);

      if (paddingBuilders.containsKey(_currentBlockTag)) {
        textPadding = paddingBuilders[_currentBlockTag]!.getPadding();
      }
    }

    final _InlineElement inline = _inlines.single;
    if (inline.children.isNotEmpty) {
      final List<Widget> mergedInlines = _mergeInlineChildren(
        inline.children,
        textAlign,
      );
      final Widget single = mergedInlines.length == 1
          ? mergedInlines.single
          : const SizedBox.shrink();
      final List<Widget> wrapChildren =
          mergedInlines.length == 1 && single is Text && single.textSpan != null
              ? <Widget>[
                  _TextHitSlack(
                    alignment: _blockHitAlignment(blockAlignment),
                    child: mergedInlines.single,
                  )
                ]
              : mergedInlines;
      final Wrap wrap = Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        alignment: blockAlignment,
        children: wrapChildren,
      );

      if (textPadding == EdgeInsets.zero) {
        _addBlockChild(wrap);
      } else {
        final Padding padding = Padding(padding: textPadding, child: wrap);
        _addBlockChild(padding);
      }
    }

    _inlines.clear();
  }

  /// Extracts all spans from an inline element and merges them into a single list
  Iterable<InlineSpan> _getInlineSpansFromSpan(InlineSpan span) {
    // If the span is not a TextSpan or it has no children, return the span
    if (span is! TextSpan || span.children == null) {
      return <InlineSpan>[span];
    }
    // Keep link spans intact so href/ordinal and inline children survive merging.
    if (span is MarkdownLinkSpan) {
      return <InlineSpan>[span];
    }

    // Merge the style of the parent with the style of the children
    final Iterable<InlineSpan> spans = span.children!.map((InlineSpan childSpan) {
      if (childSpan is TextSpan) {
        if (childSpan.children != null && childSpan.children!.isNotEmpty) {
          return childSpan;
        }
        return TextSpan(
          text: childSpan.text,
          recognizer: childSpan.recognizer,
          mouseCursor: childSpan.mouseCursor,
          semanticsLabel: childSpan.semanticsLabel,
          style: childSpan.style?.merge(span.style),
        );
      } else {
        return childSpan;
      }
    });

    return spans;
  }

  // Accesses the TextSpan property correctly depending on the widget type.
  // Returns null if not a valid (text) widget.
  InlineSpan? _getInlineSpanFromText(Widget widget) => switch (widget) {
        SelectableText() => widget.textSpan,
        Text() => widget.textSpan,
        RichText() => widget.text,
        _ => null
      };

  /// Merges adjacent [TextSpan] children.
  /// Also forces a specific [TextAlign] regardless of merging.
  /// This is essential for table column alignment, since desired column alignment
  /// is discovered after the text widgets have been created. This function is the
  /// last chance to enforce the desired column alignment in the texts.
  List<Widget> _mergeInlineChildren(
    List<Widget> children,
    TextAlign? textAlign,
  ) {
    // List of text widgets (merged) and non-text widgets (non-merged)
    final List<Widget> mergedWidgets = <Widget>[];

    bool lastIsText = false;
    for (final Widget child in children) {
      final InlineSpan? currentSpan = _getInlineSpanFromText(child);
      final bool currentIsText = currentSpan != null;

      if (!currentIsText) {
        // There is no merging to do, so just add and continue
        mergedWidgets.add(child);
        lastIsText = false;
        continue;
      }

      // Extracted spans from the last and the current widget
      List<InlineSpan> spans = <InlineSpan>[];

      if (lastIsText) {
        // Removes last widget from the list for merging and extracts its spans
        spans.addAll(_getInlineSpansFromSpan(_getInlineSpanFromText(mergedWidgets.removeLast())!));
      }

      spans.addAll(_getInlineSpansFromSpan(currentSpan));
      spans = _mergeSimilarTextSpans(spans);

      final Widget mergedWidget;

      if (spans.isEmpty) {
        // no spans found, just insert the current widget
        mergedWidget = child;
      } else {
        final InlineSpan first = spans.first;
        final TextSpan textSpan = (spans.length == 1 && first is TextSpan) ? first : TextSpan(children: spans);
        mergedWidget =
            _buildRichText(textSpan, textAlign: textAlign, highlight: true);
      }

      mergedWidgets.add(mergedWidget);
      lastIsText = true;
    }

    return mergedWidgets.map(_finalizeWidget).toList();
  }

  Widget _finalizeWidget(Widget widget) {
    final Key? key = widget.key;
    if (key is! GlobalKey) {
      return widget;
    }
    final InlineSpan? span = _getInlineSpanFromText(widget);
    if (span is! TextSpan ||
        highlightController == null ||
        highlightColor == null) {
      return widget;
    }
    final int base = highlightController!.matches.length;
    _recordSpanMatches(key, span);
    final int active = highlightActiveIndex;
    if (highlightActiveColor == null ||
        active < base ||
        active >= highlightController!.matches.length) {
      return widget;
    }
    final TextSpan? recolored = _recolorActive(
        span, highlightController!.matches[active].offset);
    if (recolored == null) {
      return widget;
    }
    if (widget is Text) {
      return _textWidget(recolored,
          textAlign: widget.textAlign, strutStyle: widget.strutStyle, key: key);
    }
    return widget;
  }

  void _recordSpanMatches(GlobalKey key, TextSpan span) {
    int offset = 0;
    void walk(InlineSpan node) {
      if (node is TextSpan) {
        final List<InlineSpan>? kids = node.children;
        if (kids != null && kids.isNotEmpty) {
          kids.forEach(walk);
          return;
        }
        final String txt = node.text ?? '';
        final Color? bg = node.style?.backgroundColor;
        if (txt.isNotEmpty &&
            (bg == highlightColor ||
                (highlightActiveColor != null && bg == highlightActiveColor))) {
          highlightController!.matches.add(MarkdownHighlightMatch(key, offset));
        }
        offset += txt.length;
      } else {
        offset += 1;
      }
    }

    walk(span);
  }

  TextSpan? _recolorActive(TextSpan root, int target) {
    int offset = 0;
    bool found = false;
    TextSpan rebuild(TextSpan span) {
      final List<InlineSpan>? kids = span.children;
      if (kids != null && kids.isNotEmpty) {
        final List<InlineSpan> rebuilt = <InlineSpan>[];
        for (final InlineSpan child in kids) {
          if (child is TextSpan) {
            rebuilt.add(rebuild(child));
          } else {
            offset += 1;
            rebuilt.add(child);
          }
        }
        return preserveLinkSpan(span, children: rebuilt);
      }
      final String? txt = span.text;
      if (txt == null || txt.isEmpty) {
        return span;
      }
      final int start = offset;
      offset += txt.length;
      if (!found &&
          start == target &&
          span.style?.backgroundColor == highlightColor) {
        found = true;
        return preserveLinkSpan(span,
            text: txt,
            style: span.style!.copyWith(
              backgroundColor: highlightActiveColor,
              color: highlightActiveInk,
            ));
      }
      return span;
    }

    final TextSpan out = rebuild(root);
    return found ? out : null;
  }

  TextAlign _textAlignForBlockTag(String? blockTag) {
    final WrapAlignment wrapAlignment = _wrapAlignmentForBlockTag(blockTag);
    switch (wrapAlignment) {
      case WrapAlignment.start:
        return TextAlign.start;
      case WrapAlignment.center:
        return TextAlign.center;
      case WrapAlignment.end:
        return TextAlign.end;
      case WrapAlignment.spaceAround:
        return TextAlign.justify;
      case WrapAlignment.spaceBetween:
        return TextAlign.justify;
      case WrapAlignment.spaceEvenly:
        return TextAlign.justify;
    }
  }

  WrapAlignment _wrapAlignmentForBlockTag(String? blockTag) {
    switch (blockTag) {
      case 'p':
        return styleSheet.textAlign;
      case 'h1':
        return styleSheet.h1Align;
      case 'h2':
        return styleSheet.h2Align;
      case 'h3':
        return styleSheet.h3Align;
      case 'h4':
        return styleSheet.h4Align;
      case 'h5':
        return styleSheet.h5Align;
      case 'h6':
        return styleSheet.h6Align;
      case 'ul':
        return styleSheet.unorderedListAlign;
      case 'ol':
        return styleSheet.orderedListAlign;
      case 'blockquote':
        return styleSheet.blockquoteAlign;
      case 'pre':
        return styleSheet.codeblockAlign;
      case 'hr':
        break;
      case 'li':
        break;
    }
    return WrapAlignment.start;
  }

  EdgeInsets _textPaddingForBlockTag(String? blockTag) {
    switch (blockTag) {
      case 'p':
        return styleSheet.pPadding!;
      case 'h1':
        return styleSheet.h1Padding!;
      case 'h2':
        return styleSheet.h2Padding!;
      case 'h3':
        return styleSheet.h3Padding!;
      case 'h4':
        return styleSheet.h4Padding!;
      case 'h5':
        return styleSheet.h5Padding!;
      case 'h6':
        return styleSheet.h6Padding!;
    }
    return EdgeInsets.zero;
  }

  /// Combine text spans with equivalent properties into a single span.
  List<InlineSpan> _mergeSimilarTextSpans(List<InlineSpan> textSpans) {
    if (textSpans.length < 2) {
      return textSpans;
    }

    final List<InlineSpan> mergedSpans = <InlineSpan>[];

    for (int index = 1; index < textSpans.length; index++) {
      final InlineSpan previous = mergedSpans.isEmpty ? textSpans.first : mergedSpans.removeLast();
      final InlineSpan nextChild = textSpans[index];

      final bool previousIsTextSpan = previous is TextSpan;
      final bool nextIsTextSpan = nextChild is TextSpan;
      if (!previousIsTextSpan || !nextIsTextSpan) {
        mergedSpans.addAll(<InlineSpan>[previous, nextChild]);
        continue;
      }

      final bool sameLink = (previous is MarkdownLinkSpan) ==
              (nextChild is MarkdownLinkSpan) &&
          (previous is! MarkdownLinkSpan ||
              (previous.href == (nextChild as MarkdownLinkSpan).href &&
                  previous.refOrdinal == nextChild.refOrdinal));
      final bool matchStyle = nextChild.recognizer == previous.recognizer &&
          nextChild.semanticsLabel == previous.semanticsLabel &&
          nextChild.style == previous.style &&
          sameLink &&
          (previous.children == null || previous.children!.isEmpty) &&
          (nextChild.children == null || nextChild.children!.isEmpty);

      if (matchStyle) {
        mergedSpans.add(preserveLinkSpan(previous,
            text: previous.toPlainText() + nextChild.toPlainText()));
      } else {
        mergedSpans.addAll(<InlineSpan>[previous, nextChild]);
      }
    }

    // When the mergered spans compress into a single TextSpan return just that
    // TextSpan, otherwise bundle the set of TextSpans under a single parent.
    return mergedSpans;
  }

  TextSpan _applyHighlight(TextSpan root) {
    final String needle = highlightQuery!.toLowerCase();
    final Color color = highlightColor!;
    final Color? activeColor = highlightActiveColor;
    TextSpan rebuild(TextSpan span) {
      final List<InlineSpan>? children = span.children;
      if (children != null && children.isNotEmpty) {
        final List<InlineSpan> rebuilt = <InlineSpan>[];
        for (final InlineSpan child in children) {
          if (child is TextSpan) {
            rebuilt.add(rebuild(child));
          } else {
            rebuilt.add(child);
          }
        }
        return preserveLinkSpan(span, children: rebuilt);
      }
      final String? txt = span.text;
      if (txt == null || txt.isEmpty) {
        return span;
      }
      final Color? bg = span.style?.backgroundColor;
      if (bg == color || (activeColor != null && bg == activeColor)) {
        return span;
      }
      final String lower = txt.toLowerCase();
      if (!lower.contains(needle)) {
        return span;
      }
      final List<InlineSpan> parts = <InlineSpan>[];
      int start = 0;
      while (true) {
        final int i = lower.indexOf(needle, start);
        if (i < 0) {
          parts.add(preserveLinkSpan(span, text: txt.substring(start)));
          break;
        }
        if (i > start) {
          parts.add(preserveLinkSpan(span, text: txt.substring(start, i)));
        }
        parts.add(preserveLinkSpan(span,
            text: txt.substring(i, i + needle.length),
            style: (span.style ?? const TextStyle())
                .copyWith(backgroundColor: color)));
        start = i + needle.length;
      }
      return preserveLinkSpan(span, children: parts);
    }

    return rebuild(root);
  }

  GlobalKey _nextParagraphKey() => delegate.paragraphKey(_paragraphOrdinal++);

  GlobalKey _assetStateKey(md.Element element) {
    final id = element.attributes['src'] ?? element.attributes['href'] ?? '';
    final n = _assetOrdinals[id] ?? 0;
    _assetOrdinals[id] = n + 1;
    return delegate.assetKey('$id#$n');
  }

  bool _containsWidgetSpan(InlineSpan span) {
    if (span is WidgetSpan) {
      return true;
    }
    if (span is TextSpan && span.children != null) {
      return span.children!.any(_containsWidgetSpan);
    }
    return false;
  }

  Widget _buildRichText(TextSpan text,
      {TextAlign? textAlign, String? key, bool highlight = false}) {
    //Adding a unique key prevents the problem of using the same link handler for text spans with the same text
    final bool doHighlight = highlight &&
        highlightQuery != null &&
        highlightQuery!.isNotEmpty &&
        highlightColor != null;
    final GlobalKey? highlightKey = doHighlight
        ? (highlightController == null
            ? GlobalKey()
            : highlightController!.paragraphKey(_highlightParagraphOrdinal++))
        : null;
    final Key k = highlightKey ?? (key == null ? _nextParagraphKey() : Key(key));
    if (doHighlight) {
      text = _applyHighlight(text);
    }
    // Force a consistent line height within each text block, derived from the
    // span's own base style so headers/blockquotes keep their correct height
    // while mixed font weights within a block no longer shift line height.
    final TextStyle? baseStyle = text.style ?? styleSheet.p;
    final StrutStyle? strutStyle =
        baseStyle != null && !_containsWidgetSpan(text)
        ? StrutStyle(
            fontFamily: baseStyle.fontFamily,
            fontSize: baseStyle.fontSize ?? styleSheet.p?.fontSize,
            height: baseStyle.height ?? styleSheet.p?.height,
            leading: 0,
            forceStrutHeight: true,
          )
        : null;
    return _textWidget(text, textAlign: textAlign, strutStyle: strutStyle, key: k);
  }

  // Single construction site for paragraph text widgets: selection is provided
  // by the SelectionArea wrapped around the whole body, so paragraphs are plain
  // Text.rich with no inner scrollable, focus node or selection owner. Every
  // rebuild path must go through here so properties can never drift apart.
  Widget _textWidget(TextSpan text,
      {TextAlign? textAlign, StrutStyle? strutStyle, Key? key}) {
    return Text.rich(
      text,
      textScaler: styleSheet.textScaler,
      textAlign: textAlign ?? TextAlign.start,
      strutStyle: strutStyle,
      key: key,
    );
  }
}

const double _kCodeCopyButtonSize = 28;
const double _kCodeCopyReservedWidth = 42;

class _CodeCopyButton extends StatelessWidget {
  const _CodeCopyButton({
    required this.text,
    this.backgroundColor,
    this.foregroundColor,
  });

  final String text;
  final Color? backgroundColor;
  final Color? foregroundColor;

  Future<void> _copy(BuildContext context) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!context.mounted) {
      return;
    }
    final ScaffoldMessengerState? messenger =
        ScaffoldMessenger.maybeOf(context);
    messenger?.removeCurrentSnackBar();
    messenger?.showSnackBar(const SnackBar(content: Text('代码已复制')));
  }

  @override
  Widget build(BuildContext context) {
    final Color foreground =
        foregroundColor ?? Theme.of(context).colorScheme.onSurface;
    return Semantics(
      button: true,
      label: '复制代码',
      child: SizedBox(
        width: _kCodeCopyButtonSize,
        height: _kCodeCopyButtonSize,
        child: IconButton(
          padding: EdgeInsets.zero,
          iconSize: 16,
          visualDensity: VisualDensity.compact,
          onPressed: () => _copy(context),
          icon: Icon(Icons.copy_outlined, color: foreground),
          style: ButtonStyle(
            backgroundColor: WidgetStatePropertyAll(backgroundColor),
            mouseCursor:
                const WidgetStatePropertyAll(SystemMouseCursors.click),
            overlayColor:
                WidgetStatePropertyAll(foreground.withValues(alpha: 0.08)),
            shape: WidgetStatePropertyAll(
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(6))),
          ),
        ),
      ),
    );
  }
}

class _ScrollControllerBuilder extends StatefulWidget {
  const _ScrollControllerBuilder({
    required this.builder,
    this.child,
  });

  final ValueWidgetBuilder<ScrollController> builder;

  final Widget? child;

  @override
  State<_ScrollControllerBuilder> createState() => _ScrollControllerBuilderState();
}

class _ScrollControllerBuilderState extends State<_ScrollControllerBuilder> {
  final ScrollController _controller = ScrollController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return widget.builder(context, _controller, widget.child);
  }
}

class _TextHitSlack extends SingleChildRenderObjectWidget {
  const _TextHitSlack({required this.alignment, required super.child});

  final Alignment alignment;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderTextHitSlack(alignment);

  @override
  void updateRenderObject(BuildContext context, _RenderTextHitSlack renderObject) {
    renderObject.alignment = alignment;
  }
}

class _RenderTextHitSlack extends RenderShiftedBox {
  _RenderTextHitSlack(this._alignment) : super(null);

  Alignment _alignment;
  Alignment get alignment => _alignment;
  set alignment(Alignment value) {
    if (_alignment == value) {
      return;
    }
    _alignment = value;
    markNeedsLayout();
  }

  @override
  void performLayout() {
    final RenderBox? child = this.child;
    if (child == null) {
      size = constraints.smallest;
      return;
    }
    child.layout(constraints.loosen(), parentUsesSize: true);
    final double width =
        constraints.hasBoundedWidth ? constraints.maxWidth : child.size.width;
    size = constraints.constrain(Size(width, child.size.height));
    final BoxParentData childParentData = child.parentData! as BoxParentData;
    childParentData.offset = alignment
        .inscribe(child.size, Offset.zero & size)
        .topLeft;
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    final RenderBox? child = this.child;
    if (child == null) {
      return false;
    }
    final BoxParentData childParentData = child.parentData! as BoxParentData;
    final Offset local = position - childParentData.offset;
    final Offset clamped = Offset(
      local.dx.clamp(0.0, math.max(0.0, child.size.width - precisionErrorTolerance)),
      local.dy.clamp(0.0, math.max(0.0, child.size.height - precisionErrorTolerance)),
    );
    return result.addWithPaintOffset(
      offset: childParentData.offset,
      position: clamped,
      hitTest: (BoxHitTestResult result, Offset transformed) =>
          child.hitTest(result, position: clamped),
    );
  }
}

class _GutterBox extends SingleChildRenderObjectWidget {
  const _GutterBox({
    required this.inset,
    required this.clampHits,
    required super.child,
  });

  final double inset;
  final bool clampHits;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderGutterBox(inset, clampHits);

  @override
  void updateRenderObject(BuildContext context, _RenderGutterBox renderObject) {
    renderObject
      ..inset = inset
      ..clampHits = clampHits;
  }
}

class _RenderGutterBox extends RenderShiftedBox {
  _RenderGutterBox(this._inset, this.clampHits) : super(null);

  double _inset;
  double get inset => _inset;
  set inset(double value) {
    if (_inset == value) {
      return;
    }
    _inset = value;
    markNeedsLayout();
  }

  bool clampHits;

  @override
  void performLayout() {
    final RenderBox? child = this.child;
    if (child == null) {
      size = constraints.smallest;
      return;
    }
    if (!constraints.hasBoundedWidth) {
      child.layout(constraints, parentUsesSize: true);
      size = constraints.constrain(child.size);
      (child.parentData! as BoxParentData).offset = Offset.zero;
      return;
    }
    final double width = math.max(0.0, constraints.maxWidth - inset * 2);
    child.layout(
      constraints.copyWith(minWidth: width, maxWidth: width),
      parentUsesSize: true,
    );
    size = constraints.constrain(Size(width + inset * 2, child.size.height));
    final BoxParentData childParentData = child.parentData! as BoxParentData;
    childParentData.offset = Offset(inset, 0);
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    final RenderBox? child = this.child;
    if (child == null) {
      return false;
    }
    final BoxParentData childParentData = child.parentData! as BoxParentData;
    if (!clampHits) {
      return super.hitTestChildren(result, position: position);
    }
    final Offset local = Offset(
      (position.dx - childParentData.offset.dx)
          .clamp(0.0, math.max(0.0, child.size.width - precisionErrorTolerance)),
      (position.dy - childParentData.offset.dy)
          .clamp(0.0, math.max(0.0, child.size.height - precisionErrorTolerance)),
    );
    return result.addWithPaintOffset(
      offset: childParentData.offset,
      position: local,
      hitTest: (BoxHitTestResult result, Offset transformed) =>
          child.hitTest(result, position: local),
    );
  }
}
