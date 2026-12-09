import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:markdown/markdown.dart';

const markdownSearchHeadingMaxLevel = 3;

const _isolateThresholdChars = 32 * 1024;

Future<String> markdownHeadingSearchTextAsync(String content,
    {int maxLevel = markdownSearchHeadingMaxLevel}) {
  if (kIsWeb ||
      Platform.environment.containsKey('FLUTTER_TEST') ||
      content.length < _isolateThresholdChars) {
    return Future.value(markdownHeadingSearchText(content, maxLevel: maxLevel));
  }
  return Isolate.run(
      () => markdownHeadingSearchText(content, maxLevel: maxLevel));
}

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