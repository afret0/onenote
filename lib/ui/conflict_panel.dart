import 'dart:developer' as developer;

import 'package:diff_match_patch/diff_match_patch.dart' as dmp;
import 'package:flutter/material.dart';

import '../data/content_cipher.dart';
import '../state/app_state.dart';
import 'theme.dart';
import 'widgets.dart';

Future<void> showConflictPanel(BuildContext context,
    {required AppState state, required String noteId}) async {
  final payload = await state.conflictPayload(noteId);
  if (payload == null) {
    developer.log('skip, 冲突已被裁决无需打开面板, noteId: $noteId');
    return;
  }
  if (!context.mounted) {
    return;
  }
  await showDialog<void>(
    context: context,
    builder: (_) =>
        ConflictPanel(state: state, noteId: noteId, payload: payload),
  );
}

class ConflictPanel extends StatefulWidget {
  const ConflictPanel({
    super.key,
    required this.state,
    required this.noteId,
    required this.payload,
  });

  final AppState state;
  final String noteId;
  final Map<String, dynamic> payload;

  @override
  State<ConflictPanel> createState() => _ConflictPanelState();
}

class _BlockDiff {
  const _BlockDiff(this.local, this.remote, this.diffs);

  final String local;
  final String remote;
  final List<dmp.Diff> diffs;
}

class _ConflictPanelState extends State<ConflictPanel> {
  late final List<Map<String, dynamic>> _segments = [
    for (final raw in (widget.payload['segments'] as List))
      raw as Map<String, dynamic>,
  ];
  late final List<bool> _pickLocal = [
    for (final segment in _segments)
      if (segment['conflict'] == true) true,
  ];
  bool _resolving = false;
  final Map<int, _BlockDiff> _diffCache = {};

  AppState get state => widget.state;

  int get _conflictCount => _pickLocal.length;

  String? _displayOf(String text) => state.vault.plainOf(text);

  List<dmp.Diff> _diffsFor(int pickIndex, String local, String remote) {
    final cached = _diffCache[pickIndex];
    if (cached != null && cached.local == local && cached.remote == remote) {
      return cached.diffs;
    }
    final diffs = dmp.diff(local, remote);
    dmp.cleanupSemantic(diffs);
    _diffCache[pickIndex] = _BlockDiff(local, remote, diffs);
    return diffs;
  }

  List<InlineSpan> _sideSpans(List<dmp.Diff> diffs, InkTokens t,
      {required bool localSide}) {
    final own = localSide ? dmp.DIFF_DELETE : dmp.DIFF_INSERT;
    return [
      for (final d in diffs)
        if (d.operation == dmp.DIFF_EQUAL)
          TextSpan(text: d.text)
        else if (d.operation == own)
          TextSpan(
              text: d.text, style: TextStyle(backgroundColor: t.searchMark)),
    ];
  }

  bool get _blockedByEncryption {
    for (final segment in _segments) {
      final texts = segment['conflict'] == true
          ? [segment['local'] as String? ?? '', segment['remote'] as String? ?? '']
          : [segment['text'] as String? ?? ''];
      for (final text in texts) {
        if (ContentCipher.isEncrypted(text) && _displayOf(text) == null) {
          return true;
        }
      }
    }
    return false;
  }

  Future<void> _resolve() async {
    setState(() => _resolving = true);
    await state.resolveConflict(widget.noteId, List<bool>.from(_pickLocal));
    if (!mounted) {
      return;
    }
    Navigator.of(context).pop();
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('冲突已合并保存')));
  }

  void _pickAll(bool local) {
    setState(() {
      for (var i = 0; i < _pickLocal.length; i++) {
        _pickLocal[i] = local;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = inkOf(context);
    final remoteMeta =
        widget.payload['remoteMeta'] as Map<String, dynamic>? ?? {};
    final remoteDevice =
        (remoteMeta['deviceName'] as String? ?? '').trim().isEmpty
            ? '其他设备'
            : remoteMeta['deviceName'] as String;
    final remoteAt = remoteMeta['updateAt'] as int? ?? 0;
    final localAt = widget.payload['localUpdateAt'] as int? ?? 0;
    var conflictIndex = 0;
    return Dialog(
      backgroundColor: t.surface,
      insetPadding: const EdgeInsets.all(spaceLg),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 880, maxHeight: 720),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(spaceLg, spaceLg, spaceLg, 0),
              child: Row(
                children: [
                  Icon(Icons.sync_problem, color: t.danger, size: 20),
                  const SizedBox(width: spaceSm),
                  Expanded(
                    child: Text('同步冲突裁决',
                        style: Theme.of(context).textTheme.titleMedium),
                  ),
                  Text('共 $_conflictCount 处，逐块选择保留哪一侧',
                      style: Theme.of(context).textTheme.labelMedium),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(spaceLg, spaceXs, spaceLg, 0),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Text(
                      '本机 ${formatDateTime(localAt)} · $remoteDevice ${remoteAt == 0 ? '' : formatDateTime(remoteAt)}',
                      style: Theme.of(context).textTheme.labelSmall,
                    ),
                  ),
                  if (_conflictCount > 0) ...[
                    const SizedBox(width: spaceSm),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 10,
                          height: 10,
                          decoration: BoxDecoration(
                            color: t.searchMark,
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                        const SizedBox(width: spaceXs),
                        Text('高亮 = 与另一侧不同',
                            style: Theme.of(context)
                                .textTheme
                                .labelSmall
                                ?.copyWith(color: t.inkMuted)),
                      ],
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: spaceSm),
            Flexible(
              child: ListView.separated(
                shrinkWrap: true,
                padding:
                    const EdgeInsets.fromLTRB(spaceLg, spaceSm, spaceLg, spaceSm),
                itemCount: _segments.length,
                separatorBuilder: (_, _) => const SizedBox(height: spaceSm),
                itemBuilder: (context, index) {
                  final segment = _segments[index];
                  if (segment['conflict'] != true) {
                    final text = segment['text'] as String? ?? '';
                    return _stablePreview(
                        t, _displayOf(text) ?? '（加密内容，输入密码解锁后再裁决）');
                  }
                  final pickIndex = conflictIndex++;
                  final local = segment['local'] as String? ?? '';
                  final remote = segment['remote'] as String? ?? '';
                  return _conflictBlock(
                    t,
                    pickIndex,
                    _displayOf(local),
                    _displayOf(remote),
                    remoteDevice,
                  );
                },
              ),
            ),
            Container(
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: t.hairline)),
              ),
              padding: const EdgeInsets.all(spaceMd),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final pickAllLocal = TextButton(
                    onPressed:
                        _resolving ? null : () => _pickAll(true),
                    child: const Text('全部用本机'),
                  );
                  final pickAllRemote = TextButton(
                    onPressed:
                        _resolving ? null : () => _pickAll(false),
                    child: const Text('全部用远端'),
                  );
                  final later = TextButton(
                    onPressed: _resolving
                        ? null
                        : () => Navigator.of(context).pop(),
                    child: const Text('稍后裁决'),
                  );
                  final confirm = FilledButton(
                    onPressed:
                        _resolving || _blockedByEncryption ? null : _resolve,
                    child: Text(_resolving ? '合并中…' : '确认合并'),
                  );
                  if (constraints.maxWidth >= 420 * t.fontScale) {
                    return Row(
                      children: [
                        pickAllLocal,
                        pickAllRemote,
                        const Spacer(),
                        later,
                        const SizedBox(width: spaceSm),
                        confirm,
                      ],
                    );
                  }
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Wrap(
                        spacing: spaceSm,
                        runSpacing: spaceXs,
                        children: [pickAllLocal, pickAllRemote, later],
                      ),
                      const SizedBox(height: spaceSm),
                      confirm,
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _stablePreview(InkTokens t, String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) {
      return const SizedBox.shrink();
    }
    final preview = trimmed.length <= 80
        ? trimmed
        : '${trimmed.substring(0, 40)} … ${trimmed.substring(trimmed.length - 30)}';
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(spaceSm),
      decoration: BoxDecoration(
        color: t.surfaceAlt,
        borderRadius: BorderRadius.circular(radiusSm),
      ),
      child: Text(
        '一致内容 · ${trimmed.length} 字 · $preview',
        style: Theme.of(context)
            .textTheme
            .labelMedium
            ?.copyWith(color: t.inkMuted),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
    );
  }

  Widget _conflictBlock(InkTokens t, int pickIndex, String? local,
      String? remote, String remoteDevice) {
    final localText = local ?? '（加密内容，输入密码解锁后再裁决）';
    final remoteText = remote ?? '（加密内容，输入密码解锁后再裁决）';
    final diffs = local == null || remote == null
        ? null
        : _diffsFor(pickIndex, local, remote);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: spaceXs),
          child: Text('冲突块 ${pickIndex + 1}/$_conflictCount',
              style: Theme.of(context)
                  .textTheme
                  .labelMedium
                  ?.copyWith(color: t.accentText)),
        ),
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: _sideCard(
                  t,
                  title: '本机',
                text: localText,
                  spans: diffs == null
                      ? null
                      : _sideSpans(diffs, t, localSide: true),
                  selected: _pickLocal[pickIndex],
                  onTap: () => setState(() => _pickLocal[pickIndex] = true),
                ),
              ),
              const SizedBox(width: spaceSm),
              Expanded(
                child: _sideCard(
                  t,
                  title: remoteDevice,
                  text: remoteText,
                  spans: diffs == null
                      ? null
                      : _sideSpans(diffs, t, localSide: false),
                  selected: !_pickLocal[pickIndex],
                  onTap: () => setState(() => _pickLocal[pickIndex] = false),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _sideCard(InkTokens t,
      {required String title,
      required String text,
      List<InlineSpan>? spans,
      required bool selected,
      required VoidCallback onTap}) {
    final baseStyle = TextStyle(
      fontSize: 16,
      height: 1.7,
      color: t.ink,
      fontFamily: 'JetBrainsMono',
    );
    return MouseRegion(
      cursor: _resolving ? MouseCursor.defer : SystemMouseCursors.click,
      child: GestureDetector(
        onTap: _resolving ? null : onTap,
        child: AnimatedContainer(
          duration: motionFast,
          padding: const EdgeInsets.all(spaceMd),
          decoration: BoxDecoration(
            color: selected ? t.accentSoft : t.surface,
            borderRadius: BorderRadius.circular(radiusMd),
            border: Border.all(
              color: selected ? t.accent : t.hairline,
              width: selected ? 1.6 : 1,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    selected
                        ? Icons.radio_button_checked
                        : Icons.radio_button_off,
                    size: 16,
                    color: selected ? t.accentText : t.inkMuted,
                  ),
                  const SizedBox(width: spaceXs),
                  Expanded(
                    child: Text(title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context)
                            .textTheme
                            .labelMedium
                            ?.copyWith(
                                color: selected ? t.accentText : t.inkMuted)),
                  ),
                ],
              ),
              const SizedBox(height: spaceSm),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 240),
                child: SingleChildScrollView(
                  child: text.isEmpty
                      ? SelectableText('（删除了这段内容）', style: baseStyle)
                      : spans == null
                          ? SelectableText(text, style: baseStyle)
                          : SelectableText.rich(TextSpan(children: spans),
                              style: baseStyle),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}