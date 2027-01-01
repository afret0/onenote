import 'package:markdown/markdown.dart' as md;

const _inlineTags = {
  'a', 'em', 'strong', 'del', 'code', 'u', 'img', 'br', 'input', 'formula',
};

const blankGapBeforeAttribute = 'blankGapBefore';

List<md.Node> splitSoftBreakParagraphs(List<md.Node> nodes) {
  final result = <md.Node>[];
  var prevWasParagraph = false;
  for (final node in nodes) {
    final isParagraph = node is md.Element && node.tag == 'p';
    final transformed = _transformNode(node);
    if (isParagraph && prevWasParagraph) {
      for (final piece in transformed) {
        if (piece is md.Element) {
          piece.attributes[blankGapBeforeAttribute] = '1';
          break;
        }
      }
    }
    result.addAll(transformed);
    prevWasParagraph = isParagraph;
  }
  return result;
}

List<md.Node> _transformNode(md.Node node) {
  if (node is! md.Element) {
    return [node];
  }
  if (node.tag == 'p') {
    return _splitParagraph(node);
  }
  if (node.tag == 'pre' || _inlineTags.contains(node.tag)) {
    return [node];
  }
  final children = node.children;
  if (children == null || children.isEmpty) {
    return [node];
  }
  final rebuilt = md.Element(node.tag, splitSoftBreakParagraphs(children));
  rebuilt.attributes.addAll(node.attributes);
  return [rebuilt];
}

List<md.Node> _splitParagraph(md.Element paragraph) {
  final children = paragraph.children ?? const <md.Node>[];
  final groups = <List<md.Node>>[[]];
  var split = false;
  for (final child in children) {
    if (child is md.Text && child.text.contains('\n')) {
      final segments = child.text.split('\n');
      for (var i = 0; i < segments.length; i++) {
        if (i > 0) {
          groups.add([]);
          split = true;
        }
        if (segments[i].isNotEmpty) {
          groups.last.add(md.Text(segments[i]));
        }
      }
    } else {
      groups.last.add(child);
    }
  }
  if (!split) {
    return [paragraph];
  }
  final result = <md.Node>[];
  for (final group in groups) {
    if (group.isEmpty) {
      continue;
    }
    if (group.length == 1 && group.first is md.Text) {
      final text = (group.first as md.Text).text;
      if (text.trim().isEmpty) {
        continue;
      }
    }
    result.add(md.Element('p', group));
  }
  if (result.isEmpty) {
    return [paragraph];
  }
  return result;
}
