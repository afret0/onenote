import 'dart:convert';

import 'package:markdown/markdown.dart';

const markdownSearchHeadingMaxLevel = 3;

int? markdownHeadingLevel(String tag) {
  if (tag.length != 2 || tag.codeUnitAt(0) != 0x68) {
    return null;
  }
  final level = tag.codeUnitAt(1) - 0x30;
  return level >= 1 && level <= 6 ? level : null;
}

String markdownHeadingSearchText(String content,
    {int maxLevel = markdownSearchHeadingMaxLevel}) {
  if (content.trim().isEmpty) {
    return '';
  }
  final nodes = Document(
    extensionSet: ExtensionSet.gitHubFlavored,
    encodeHtml: false,
  ).parseLines(const LineSplitter().convert(content));
  final texts = <String>[];
  void walk(Node node) {
    if (node is! Element) {
      return;
    }
    final level = markdownHeadingLevel(node.tag);
    if (level != null) {
      if (level <= maxLevel) {
        texts.add(node.textContent);
      }
      return;
    }
    for (final child in node.children ?? const <Node>[]) {
      walk(child);
    }
  }

  nodes.forEach(walk);
  return texts.join('\n');
}