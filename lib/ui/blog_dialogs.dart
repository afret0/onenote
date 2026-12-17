import 'package:flutter/material.dart';

import '../blog/blog_config.dart';
import '../blog/blog_markdown.dart';
import '../data/app_db.dart';
import 'theme.dart';

Future<String?> pickNotebookType(BuildContext context,
    {required String current}) {
  return showDialog<String>(
    context: context,
    builder: (context) => SimpleDialog(
      title: const Text('修改笔记本类型'),
      children: [
        for (final option in const [
          (AppDb.notebookTypeNormal, '普通笔记本', '日常笔记，不出现在博客发布入口'),
          (AppDb.notebookTypeBlog, '博客笔记本', '笔记可右键发布到博客，正文导出为文章'),
        ])
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, option.$1),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(option.$2,
                          style: Theme.of(context).textTheme.bodyMedium),
                      Text(option.$3,
                          style: Theme.of(context)
                              .textTheme
                              .bodySmall
                              ?.copyWith(color: inkOf(context).inkMuted)),
                    ],
                  ),
                ),
                if (current == option.$1)
                  Icon(Icons.check, size: 18, color: inkOf(context).accentText),
              ],
            ),
          ),
      ],
    ),
  );
}

Future<BlogPostMeta?> showBlogPublishDialog(
  BuildContext context, {
  required Note note,
  BlogPublishRecord? record,
}) {
  return showDialog<BlogPostMeta>(
    context: context,
    builder: (context) => _BlogPublishDialog(note: note, record: record),
  );
}

class _BlogPublishDialog extends StatefulWidget {
  const _BlogPublishDialog({required this.note, this.record});

  final Note note;
  final BlogPublishRecord? record;

  @override
  State<_BlogPublishDialog> createState() => _BlogPublishDialogState();
}

class _BlogPublishDialogState extends State<_BlogPublishDialog> {
  late final TextEditingController _title;
  late final TextEditingController _filename;
  late final TextEditingController _date;
  late final TextEditingController _tags;
  late bool _asAbout;

  @override
  void initState() {
    super.initState();
    final record = widget.record;
    _asAbout = record?.page == 'about';
    _title = TextEditingController(text: widget.note.title);
    _filename = TextEditingController(
        text: record?.filename.isNotEmpty == true
            ? record!.filename
            : BlogPostMeta.slugOf(widget.note.title));
    _date = TextEditingController(
        text: blogFormatDate(record?.dateMs ?? widget.note.createAt));
    _tags = TextEditingController(text: record?.tags.join(', ') ?? '');
  }

  @override
  void dispose() {
    for (final controller in [_title, _filename, _date, _tags]) {
      controller.dispose();
    }
    super.dispose();
  }

  String? get _filenameError {
    final name = _filename.text.trim();
    if (name.isEmpty) {
      return '文件名不能为空';
    }
    if (name.contains('/') || name.contains('\\') || name.endsWith('.md')) {
      return '文件名不含路径分隔符，也不带 .md 后缀';
    }
    return null;
  }

  bool get _valid =>
      _title.text.trim().isNotEmpty &&
      (_asAbout ||
          (_filenameError == null && blogParseDate(_date.text) != null));

  void _submit() {
    if (!_valid) {
      return;
    }
    if (_asAbout) {
      Navigator.pop(
          context,
          BlogPostMeta(
            title: _title.text.trim(),
            filename: 'about',
            dateMs: widget.record?.dateMs ?? widget.note.createAt,
            tags: const [],
            extraFront: widget.record?.extraFront ?? const [],
            page: 'about',
          ));
      return;
    }
    final tags = <String>[];
    for (final raw in _tags.text.split(RegExp('[,，]'))) {
      final tag = raw.trim();
      if (tag.isNotEmpty && !tags.contains(tag)) {
        tags.add(tag);
      }
    }
    Navigator.pop(
        context,
        BlogPostMeta(
          title: _title.text.trim(),
          filename: _filename.text.trim(),
          dateMs: blogParseDate(_date.text)!,
          tags: tags,
          extraFront: widget.record?.extraFront ?? const [],
        ));
  }

  @override
  Widget build(BuildContext context) {
    final record = widget.record;
    return AlertDialog(
      title: Text(record == null ? '发布到博客' : '更新博客文章'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: _title,
                autofocus: true,
                decoration: const InputDecoration(labelText: '文章标题'),
                onChanged: (_) => setState(() {}),
              ),
              CheckboxListTile(
                value: _asAbout,
                onChanged: (value) =>
                    setState(() => _asAbout = value ?? false),
                controlAffinity: ListTileControlAffinity.leading,
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: const Text('发布为关于页'),
                subtitle: const Text('发布到 /about/，不进首页列表；同一站点仅一篇'),
              ),
              if (!_asAbout) ...[
                TextField(
                  controller: _filename,
                  decoration: InputDecoration(
                    labelText: '文件名',
                    helperText: '决定文章链接，改名会改变链接',
                    errorText: _filenameError,
                  ),
                  onChanged: (_) => setState(() {}),
                ),
                const SizedBox(height: spaceSm),
                TextField(
                  controller: _date,
                  decoration: InputDecoration(
                    labelText: '发布日期',
                    helperText: '格式 2026-12-17 09:30:00，决定链接里的年月日',
                    errorText: blogParseDate(_date.text) == null
                        ? '日期格式无效'
                        : null,
                  ),
                  onChanged: (_) => setState(() {}),
                ),
                const SizedBox(height: spaceSm),
                TextField(
                  controller: _tags,
                  decoration: const InputDecoration(
                    labelText: '标签',
                    helperText: '逗号分隔，可留空',
                  ),
                  onChanged: (_) => setState(() {}),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _valid ? _submit : null,
          child: Text(record == null ? '发布' : '更新发布'),
        ),
      ],
    );
  }
}