import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:onenote/data/app_db.dart';
import 'package:onenote/richtext/markdown_codec.dart';

String _corpus(int targetBytes) {
  const block = '## 章节标题\n\n'
      '这是一段中文混排 English 的正文，包含 [链接](https://example.com) 与 `行内代码`。\n\n'
      '- [ ] 待办事项\n- [x] 已完成事项\n\n'
      '> 引用一段文字\n\n'
      '```dart\nvoid main() {\n  print(1);\n}\n```\n\n'
      '| 列一 | 列二 |\n| --- | --- |\n| a | b |\n\n';
  final buffer = StringBuffer();
  while (buffer.length < targetBytes) {
    buffer.write(block);
  }
  return buffer.toString();
}

void main() {
  test('1MB long note: parse / codec / search timings', () async {
    final source = _corpus(1024 * 1024);
    final sw = Stopwatch()..start();
    final nodes = md.Document(
            extensionSet: md.ExtensionSet.gitHubFlavored, encodeHtml: false)
        .parse(source);
    final parseMs = sw.elapsedMilliseconds;
    sw.reset();
    final document = richtextDecode(source);
    final decodeMs = sw.elapsedMilliseconds;
    sw.reset();
    final encoded = richtextEncode(document);
    final encodeMs = sw.elapsedMilliseconds;
    sw.reset();
    final normalized = richtextNormalize(encoded);
    final normalizeMs = sw.elapsedMilliseconds;
    expect(normalized, encoded);

    final db = AppDb(NativeDatabase.memory());
    addTearDown(db.close);
    final notebook = await db.createNotebook('bench');
    for (var i = 0; i < 20; i++) {
      await db.createNote(notebook.id, title: 'filler $i', content: '普通短笔记 $i');
    }
    await db.createNote(notebook.id, title: 'long', content: source);
    sw.reset();
    final hits = await db.searchNotes('行内代码', {});
    final searchMs = sw.elapsedMilliseconds;
    expect(hits, hasLength(1));

    // ignore: avoid_print
    print('bench 1MB note: bytes=${source.length} nodes=${nodes.length} '
        'parse=${parseMs}ms decode=${decodeMs}ms encode=${encodeMs}ms '
        'normalize=${normalizeMs}ms search=${searchMs}ms');
  }, timeout: const Timeout(Duration(minutes: 5)));
}