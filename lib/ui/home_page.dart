import 'dart:developer' as developer;
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../blog/blog_config.dart';
import '../data/app_db.dart';
import '../lock/app_focus.dart';
import '../lock/bio_binding.dart';
import '../lock/biometrics.dart';
import '../richtext/markdown_codec.dart';
import '../state/app_state.dart';
import '../sync/sync_engine.dart';
import '../window_setup.dart';
import 'blog_dialogs.dart';
import 'dialogs.dart';
import 'move_note_dialog.dart';
import 'note_view.dart';
import 'notebook_search_dialog.dart';
import 'notebook_color_picker.dart';
import 'password_prompts.dart';
import 'settings_page.dart';
import 'shell_background.dart';
import 'theme.dart';
import 'widgets.dart';

String syncResultMessage(SyncOutcome outcome, int remoteNotes) {
  if (!outcome.ran) {
    return '未配置同步，去设置页开启';
  }
  if (outcome.error != null) {
    return '同步失败：${outcome.error}';
  }
  final changed = outcome.uploadedNotes +
      outcome.downloadedNotes +
      outcome.uploadedAssets +
      outcome.downloadedAssets;
  final base = changed == 0
      ? '同步完成 · 无增量变化 · 远端 $remoteNotes 篇笔记与本地一致'
      : '同步完成 · 上传 ${outcome.uploadedNotes} · 下载 ${outcome.downloadedNotes}';
  return outcome.conflicts > 0
      ? '$base · ${outcome.conflicts} 处冲突待裁决'
      : base;
}

String formatSyncCaption(int ms) {
  final dt = DateTime.fromMillisecondsSinceEpoch(ms);
  final now = DateTime.now();
  final hm = formatHm(ms);
  if (dt.year == now.year && dt.month == now.month && dt.day == now.day) {
    return hm;
  }
  String two(int v) => v.toString().padLeft(2, '0');
  return '${two(dt.month)}-${two(dt.day)} $hm';
}

class HomePage extends StatefulWidget {
  const HomePage({super.key, required this.state});

  final AppState state;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final _scaffoldKey = GlobalKey<ScaffoldState>();
  final _searchController = TextEditingController();
  final _searchFocus = FocusNode();
  final _homeFocus = FocusNode();
  GlobalKey<NoteViewState> _noteViewKey = GlobalKey<NoteViewState>();
  String? _noteViewKeyId;
  List<Note>? _searchHits;
  int _searchSeq = 0;
  bool _refreshingHits = false;
  bool _creatingNote = false;
  ForegroundWait? _clipNoticeWait;
  ForegroundWait? _blogNoticeWait;

  AppState get state => widget.state;

  @override
  void initState() {
    super.initState();
    state.onAppLocking = _flushOpenEdits;
    state.onClipSaved = _onClipSaved;
    state.onBlogResult = _onBlogResult;
    state.menuCommandHandler = _handleMenuCommand;
    state.addListener(_refreshSearchHits);
    HardwareKeyboard.instance.addHandler(_renewAppLeaseOnKey);
    GestureBinding.instance.pointerRouter
        .addGlobalRoute(_renewAppLeaseOnPointer);
    _drainClipNotices();
    _drainBlogNotices();
  }

  bool _renewAppLeaseOnKey(KeyEvent event) {
    if (event is KeyDownEvent || event is KeyRepeatEvent) {
      state.touchAppActivity();
    }
    return false;
  }

  void _renewAppLeaseOnPointer(PointerEvent event) {
    if (event is PointerSignalEvent) {
      state.touchAppActivity();
    }
  }

  Future<void> _flushOpenEdits() async {
    await _noteViewKey.currentState?.flushEdits();
  }

  void _onClipSaved(String message) {
    if (!mounted) {
      return;
    }
    if (AppFocus.inForeground) {
      _showClipNotice(message);
      return;
    }
    _clipNoticeWait?.cancel();
    final wait = AppFocus.waitUntilForeground();
    _clipNoticeWait = wait;
    wait.done.then((_) {
      if (!mounted || !identical(_clipNoticeWait, wait)) {
        return;
      }
      _clipNoticeWait = null;
      _showClipNotice(message);
    });
  }

  void _drainClipNotices() {
    final pending = state.takePendingClipNotices();
    for (final message in pending) {
      _onClipSaved(message);
    }
  }

  void _showClipNotice(String message) {
    final messenger = ScaffoldMessenger.of(context);
    messenger.removeCurrentSnackBar();
    messenger.showSnackBar(SnackBar(
      content: Text(message),
      duration: const Duration(seconds: 10),
    ));
  }

  void _onBlogResult(BlogLastResult result) {
    if (!mounted) {
      return;
    }
    if (AppFocus.inForeground) {
      _showBlogNotice(result);
      return;
    }
    _blogNoticeWait?.cancel();
    final wait = AppFocus.waitUntilForeground();
    _blogNoticeWait = wait;
    wait.done.then((_) {
      if (!mounted || !identical(_blogNoticeWait, wait)) {
        return;
      }
      _blogNoticeWait = null;
      _showBlogNotice(result);
    });
  }

  void _drainBlogNotices() {
    for (final result in state.takePendingBlogNotices()) {
      _onBlogResult(result);
    }
  }

  void _showBlogNotice(BlogLastResult result) {
    final messenger = ScaffoldMessenger.of(context);
    final link = result.link;
    messenger.removeCurrentSnackBar();
    messenger.showSnackBar(SnackBar(
      content: Text(result.notice),
      duration: const Duration(seconds: 10),
      persist: false,
      action: result.ok &&
              result.kind == BlogLastResult.kindPublish &&
              link != null
          ? SnackBarAction(
              label: '复制链接',
              onPressed: () =>
                  Clipboard.setData(ClipboardData(text: link)),
            )
          : null,
    ));
  }

  @override
  void dispose() {
    _clipNoticeWait?.cancel();
    _clipNoticeWait = null;
    _blogNoticeWait?.cancel();
    _blogNoticeWait = null;
    GestureBinding.instance.pointerRouter
        .removeGlobalRoute(_renewAppLeaseOnPointer);
    HardwareKeyboard.instance.removeHandler(_renewAppLeaseOnKey);
    if (state.onAppLocking == _flushOpenEdits) {
      state.onAppLocking = null;
    }
    if (state.onClipSaved == _onClipSaved) {
      state.onClipSaved = null;
    }
    if (state.onBlogResult == _onBlogResult) {
      state.onBlogResult = null;
    }
    if (state.menuCommandHandler == _handleMenuCommand) {
      state.menuCommandHandler = null;
    }
    state.removeListener(_refreshSearchHits);
    _searchController.dispose();
    _searchFocus.dispose();
    _homeFocus.dispose();
    super.dispose();
  }

  void _snack(String message) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _handleMenuCommand(String command) async {
    switch (command) {
      case 'settings':
        await _openSettings();
      case 'newNote':
        await _newNote();
      case 'newNotebook':
        await _newNotebook();
      case 'sync':
        await _manualSync();
      case 'find':
        await _activateSearch();
      case 'toggleSidebar':
        if (MediaQuery.sizeOf(context).width >= 900) {
          await state.toggleSidebarHidden();
        } else {
          developer.log('skip, 窄屏无固定侧栏忽略切换命令, command: $command');
        }
      default:
        developer.log('skip, 未知菜单命令, command: $command');
    }
  }

  Future<void> _newNotebook() async {
    final name = await promptText(
      context,
      title: '新建笔记本',
      label: '名称',
      hint: '例如：工作随笔',
    );
    if (name != null && name.isNotEmpty) {
      await state.createNotebook(name);
    }
  }

  Future<void> _notebookContext(Notebook notebook, Offset position) async {
    final index = state.notebooks.indexWhere((n) => n.id == notebook.id);
    final locked = state.isNotebookLocked(notebook.id);
    final hasPassword = state.notebookLock(notebook.id)?.active == true;
    final value = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(
        position & Size.zero,
        Offset.zero & MediaQuery.sizeOf(context),
      ),
      items: [
        const PopupMenuItem(value: 'search', child: Text('搜索')),
        if (locked)
          const PopupMenuItem(value: 'unlock', child: Text('输入密码解锁')),
        const PopupMenuDivider(),
        PopupMenuItem(
            value: 'up',
            enabled: !locked && index > 0,
            child: const Text('上移')),
        PopupMenuItem(
            value: 'down',
            enabled:
                !locked && index >= 0 && index < state.notebooks.length - 1,
            child: const Text('下移')),
        PopupMenuItem(
            value: 'rename',
            enabled: !locked,
            child: const Text('重命名')),
        PopupMenuItem(
            value: 'color',
            enabled: !locked,
            child: const Text('自定义背景色')),
        PopupMenuItem(
            value: 'type',
            enabled: !locked,
            child: const Text('修改笔记本类型')),
        if (state.isBlogNotebook(notebook.id))
          PopupMenuItem(
              value: 'publishSite',
              enabled: !locked && !state.blog.siteWorking,
              child: const Text('发布博客')),
        const PopupMenuDivider(),
        PopupMenuItem(
            value: 'password',
            child: Text(hasPassword ? '修改密码' : '设置密码')),
        if (hasPassword)
          const PopupMenuItem(value: 'removePassword', child: Text('移除密码')),
        const PopupMenuDivider(),
        PopupMenuItem(
            value: 'delete',
            enabled: !locked,
            child: const Text('删除')),
      ],
    );
    if (!mounted || value == null) {
      return;
    }
    if (value == 'search') {
      final hit = await showNotebookSearch(context,
          state: state, notebook: notebook);
      if (hit != null && mounted) {
        await _openHit(hit);
      }
    } else if (value == 'unlock') {
      await unlockNotebookDialog(context, state, notebook.id);
    } else if (value == 'up') {
      await state.moveNotebook(notebook.id, -1);
    } else if (value == 'down') {
      await state.moveNotebook(notebook.id, 1);
    } else if (value == 'rename') {
      await _renameNotebook(notebook);
    } else if (value == 'color') {
      await _customizeNotebookColor(notebook);
    } else if (value == 'type') {
      await _changeNotebookType(notebook);
    } else if (value == 'publishSite') {
      await _publishSiteFromNotebook(notebook);
    } else if (value == 'password') {
      await setNotebookPasswordFlow(context, state, notebook.id);
    } else if (value == 'removePassword') {
      await removeNotebookPasswordFlow(context, state, notebook.id);
    } else if (value == 'delete') {
      await _deleteNotebook(notebook);
    }
  }

  Future<void> _publishSiteFromNotebook(Notebook notebook) async {
    final config = await state.blog.configFor(notebook.id);
    if (!mounted) {
      return;
    }
    if (!config.publishConfigured) {
      _snack('未配置博客部署仓库与令牌，先在设置 → 博客里填写');
      await _openSettings();
      return;
    }
    if (state.blog.siteWorking) {
      _snack('已有发布或重建任务进行中');
      return;
    }
    final postCount =
        await state.blog.publishablePostCount(notebookId: notebook.id);
    if (!mounted) {
      return;
    }
    if (postCount == 0) {
      final ok = await confirm(context,
          title: '没有可发布的文章',
          message: '这个站点当前没有已发布的文章，重建会把线上站点的现有文章全部清空。确认继续重建？',
          confirmLabel: '清空并重建',
          danger: true);
      if (!ok || !mounted) {
        return;
      }
    }
    final navigator = Navigator.of(context);
    final progressRoute = DialogRoute<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => PopScope(
        canPop: false,
        child: AlertDialog(
          content: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(strokeWidth: 2.5)),
              const SizedBox(width: 16),
              const Text('正在发布博客全站…'),
            ],
          ),
        ),
      ),
    );
    navigator.push(progressRoute);
    try {
      await state.blog.rebuildNow(notebookId: notebook.id);
    } finally {
      if (progressRoute.isActive) {
        navigator.removeRoute(progressRoute);
      }
    }
  }

  Future<void> _customizeNotebookColor(Notebook notebook) async {
    final color = await pickNotebookColor(context, initial: notebook.color);
    if (color != null) {
      await state.setNotebookColor(notebook.id, color);
    }
  }

  Future<void> _changeNotebookType(Notebook notebook) async {
    final picked =
        await pickNotebookType(context, current: notebook.type);
    if (picked == null || picked == notebook.type || !mounted) {
      return;
    }
    await state.setNotebookType(notebook.id, picked);
    if (!mounted) {
      return;
    }
    if (picked == AppDb.notebookTypeBlog) {
      final config = await state.blog.configFor(notebook.id);
      if (!mounted) {
        return;
      }
      _snack(config.publishConfigured
          ? '已设为博客笔记本，笔记右键可发布到博客'
          : '已设为博客笔记本，去设置 → 博客填写仓库与令牌后即可发布');
    } else {
      _snack('已改回普通笔记本');
    }
  }

  Future<void> _renameNotebook(Notebook notebook) async {
    final name = await promptText(
      context,
      title: '重命名笔记本',
      label: '名称',
      initial: notebook.name,
    );
    if (name != null && name.isNotEmpty) {
      await state.renameNotebook(notebook.id, name);
    }
  }

  Future<void> _deleteNotebook(Notebook notebook) async {
    final ok = await confirm(
      context,
      title: '删除笔记本',
      message: '删除「${notebook.name}」？',
      confirmLabel: '删除',
      danger: true,
    );
    if (!ok) {
      return;
    }
    try {
      await state.deleteNotebook(notebook.id);
    } on NotebookNotEmptyException catch (err) {
      _snack('Notebook is not empty (${err.noteCount} notes, trash included).');
    }
  }

  Future<void> _newNote() async {
    if (_creatingNote) {
      developer.log('skip, 新建笔记进行中忽略重复点击');
      return;
    }
    _creatingNote = true;
    try {
      if (state.notebooks.isEmpty) {
        _snack('请先创建一个笔记本');
        return;
      }
      final target = state.scope.kind == NoteScopeKind.notebook
          ? state.scope.notebookId!
          : state.notebooks.first.id;
      if (state.isNotebookLocked(target)) {
        final ok = await unlockNotebookDialog(context, state, target);
        if (!ok || !mounted) {
          return;
        }
      }
      final note = await state.createNote();
      if (note == null && mounted) {
        _snack('请先创建一个笔记本');
      }
    } finally {
      _creatingNote = false;
    }
  }

  Future<void> _noteContext(Note note, Offset position,
      {bool canReorder = false}) async {
    final index = state.notes.indexWhere((n) => n.id == note.id);
    final locked = state.isNoteLocked(note.id);
    final hasPassword = state.noteLock(note.id)?.active == true;
    final isBlog = state.isBlogNotebook(note.notebookId) &&
        note.deletedAt == null;
    final blogRecord = state.blogRecords[note.id];
    final value = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(
        position & Size.zero,
        Offset.zero & MediaQuery.sizeOf(context),
      ),
      items: [
        if (locked)
          const PopupMenuItem(value: 'unlock', child: Text('输入密码解锁')),
        PopupMenuItem(
            value: 'up',
            enabled: !locked && canReorder && index > 0,
            child: const Text('上移')),
        PopupMenuItem(
            value: 'down',
            enabled: !locked &&
                canReorder &&
                index >= 0 &&
                index < state.notes.length - 1,
            child: const Text('下移')),
        PopupMenuItem(
            value: 'history',
            enabled: !locked,
            child: const Text('版本历史')),
        PopupMenuItem(
            value: 'format',
            enabled: !locked,
            child: Text(note.format == AppDb.noteFormatRichtext
                ? '转为 Markdown'
                : '转为富文本')),
        PopupMenuItem(
            value: 'move',
            enabled: !locked,
            child: const Text('移动到…')),
        if (isBlog)
          PopupMenuItem(
              value: 'publish',
              enabled: !locked,
              child: Text(blogRecord == null ? '发布到博客' : '更新博客文章')),
        if (isBlog && blogRecord != null)
          PopupMenuItem(
              value: 'unpublish',
              enabled: !locked,
              child: const Text('撤回博客文章')),
        PopupMenuItem(
            value: 'password',
            child: Text(hasPassword ? '修改密码' : '设置密码')),
        if (hasPassword)
          const PopupMenuItem(value: 'removePassword', child: Text('移除密码')),
        PopupMenuItem(
            value: 'trash',
            enabled: !locked,
            child: const Text('删除')),
      ],
    );
    if (!mounted || value == null) {
      return;
    }
    if (value == 'unlock') {
      await unlockNoteDialog(context, state, note.id);
    } else if (value == 'up') {
      await state.moveNote(note.id, -1);
    } else if (value == 'down') {
      await state.moveNote(note.id, 1);
    } else if (value == 'history') {
      await showNoteHistory(context, state: state, noteId: note.id);
    } else if (value == 'format') {
      await _switchNoteFormat(note);
    } else if (value == 'move') {
      await _moveNotesFromList(note);
    } else if (value == 'publish') {
      await _publishNoteFromList(note);
    } else if (value == 'unpublish') {
      await _unpublishNoteFromList(note);
    } else if (value == 'password') {
      await setNotePasswordFlow(context, state, note.id);
    } else if (value == 'removePassword') {
      await removeNotePasswordFlow(context, state, note.id);
    } else if (value == 'trash') {
      await _trashFromList(note);
    }
  }

  Future<void> _switchNoteFormat(Note note) async {
    final toRichtext = note.format != AppDb.noteFormatRichtext;
    final target =
        toRichtext ? AppDb.noteFormatRichtext : AppDb.noteFormatMarkdown;
    if (state.openNoteId == note.id) {
      await _noteViewKey.currentState?.flushEdits();
      if (!mounted) {
        return;
      }
    }
    if (toRichtext) {
      final fresh = await state.db.getNote(note.id);
      final lossy = richtextLossyParts(fresh.content);
      if (lossy.isNotEmpty) {
        if (!mounted) {
          return;
        }
        final ok = await confirm(context,
            title: '转为富文本',
            message: '以下内容无法在富文本中完整保留，转换后可能丢失：\n'
                '${lossy.join('、')}\n仍要转换吗？',
            confirmLabel: '仍要转换',
            danger: true);
        if (!ok || !mounted) {
          return;
        }
      }
    }
    final ok = await state.setNoteFormat(note.id, target);
    if (!ok && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('转换失败：内容规范化不稳定，已保持原格式')));
    }
  }

  Future<void> _publishNoteFromList(Note note) async {
    final fresh = await state.db.getNote(note.id);
    if (!mounted) {
      return;
    }
    final config = await state.blog.configFor(fresh.notebookId);
    if (!mounted) {
      return;
    }
    if (!config.publishConfigured) {
      _snack('未配置博客部署仓库与令牌，先在设置 → 博客里填写');
      await _openSettings();
      return;
    }
    final record = state.blogRecords[fresh.id];
    final meta =
        await showBlogPublishDialog(context, note: fresh, record: record);
    if (meta == null || !mounted) {
      return;
    }
    final navigator = Navigator.of(context);
    final progressRoute = DialogRoute<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => PopScope(
        canPop: false,
        child: AlertDialog(
          content: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(strokeWidth: 2.5)),
              const SizedBox(width: 16),
              Text(record == null ? '正在发布到博客…' : '正在更新博客文章…'),
            ],
          ),
        ),
      ),
    );
    navigator.push(progressRoute);
    try {
      await state.publishBlogNote(fresh, meta);
    } finally {
      if (progressRoute.isActive) {
        navigator.removeRoute(progressRoute);
      }
    }
  }

  Future<void> _unpublishNoteFromList(Note note) async {
    final record = state.blogRecords[note.id];
    if (record == null) {
      return;
    }
    final ok = await confirm(context,
        title: '撤回博客文章',
        message: '将从博客删除「${record.title}」并重建站点。\n'
            '已上传的图片会保留，笔记本身不受影响。',
        confirmLabel: '撤回',
        danger: true);
    if (!ok || !mounted) {
      return;
    }
    final navigator = Navigator.of(context);
    final progressRoute = DialogRoute<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => PopScope(
        canPop: false,
        child: AlertDialog(
          content: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(strokeWidth: 2.5)),
              const SizedBox(width: 16),
              const Text('正在撤回…'),
            ],
          ),
        ),
      ),
    );
    navigator.push(progressRoute);
    try {
      await state.unpublishBlogNote(note.id);
    } finally {
      if (progressRoute.isActive) {
        navigator.removeRoute(progressRoute);
      }
    }
  }

  Future<void> _moveNotesFromList(Note note) async {
    final request = await showMoveNoteDialog(context, state: state, note: note);
    if (request == null || !mounted) {
      return;
    }
    if (state.isNotebookLocked(request.notebookId)) {
      final ok = await unlockNotebookDialog(context, state, request.notebookId);
      if (!ok || !mounted) {
        return;
      }
    }
    if (state.isNotebookLocked(note.notebookId)) {
      final ok = await unlockNotebookDialog(context, state, note.notebookId);
      if (!ok || !mounted) {
        return;
      }
    }
    final navigator = Navigator.of(context);
    final progressRoute = DialogRoute<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => PopScope(
        canPop: false,
        child: AlertDialog(
          content: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(strokeWidth: 2.5)),
              const SizedBox(width: 16),
              const Text('正在移动…'),
            ],
          ),
        ),
      ),
    );
    navigator.push(progressRoute);
    final int moved;
    try {
      moved =
          await state.moveNotesToNotebook(request.noteIds, request.notebookId);
    } finally {
      if (progressRoute.isActive) {
        navigator.removeRoute(progressRoute);
      }
    }
    if (!mounted) {
      return;
    }
    if (moved == 0) {
      _snack('没有笔记被移动：可能已上锁或缺少内容密钥');
    } else if (moved < request.noteIds.length) {
      _snack('已移动 $moved 篇，其余 ${request.noteIds.length - moved} 篇因锁定或缺少密钥未移动');
    } else {
      _snack('已移动 $moved 篇到「${state.notebookName(request.notebookId)}」');
    }
  }

  Future<void> _trashFromList(Note note) async {
    final title = noteDisplayTitle(note);
    await state.trashNote(note.id);
    if (!mounted) {
      return;
    }
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(SnackBar(
      persist: false,
      content: Text('已移入回收站「$title」'),
      action: SnackBarAction(
        label: '撤销',
        onPressed: () => state.restoreNote(note.id),
      ),
    ));
  }

  Future<void> _activateSearch() async {
    if (_scaffoldKey.currentState?.isDrawerOpen ?? false) {
      Navigator.of(context).pop();
    }
    final width = MediaQuery.sizeOf(context).width;
    if (width < 900 && state.openNoteId != null) {
      await _noteViewKey.currentState?.flushEdits();
      if (!mounted) {
        return;
      }
      await state.closeNote();
    }
    if (!mounted) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _searchFocus.requestFocus();
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> _openSettings() async {
    final lock = state.appLock;
    if (!state.systemLockTrusted && lock != null && lock.active) {
      final bindKey = BioBinding.appKey(state.spaceId);
      final bindState = await BioBinding.stateOf(state.globalDb, bindKey, lock);
      final bioAllowed = state.lockBio && bindState == BioBindState.bound;
      if (!mounted) {
        return;
      }
      var bioUnlocked = false;
      final password = await promptPassword(
        context,
        title: '验证应用密码',
        subtitle: '进入设置前验证',
        notice: state.lockBio && bindState == BioBindState.expired
            ? BioBinding.expiredHint
            : null,
        attempts: state.attempts,
        lock: lock,
        confirmLabel: '验证',
        onBiometric: bioAllowed
            ? () async {
                final ok = await Biometrics.authenticate('进入设置');
                if (ok) {
                  await state.attempts.succeed();
                  bioUnlocked = true;
                }
                return ok;
              }
            : null,
      );
      if (!mounted || (!bioUnlocked && password == null)) {
        developer.log('skip, 设置页密码验证未通过不进入');
        return;
      }
      if (!bioUnlocked) {
        await BioBinding.bind(state.globalDb, bindKey, lock);
      }
      if (!mounted) {
        return;
      }
    }
    if (!mounted) {
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => SettingsPage(state: state)),
    );
  }

  Future<void> _backToList() async {
    developer.log('hit, 系统返回拦截, 笔记页回列表, noteId: ${state.openNoteId}');
    await _flushOpenEdits();
    if (!mounted) {
      return;
    }
    await state.closeNote();
  }

  void _exitSearch() {
    if (_searchHits != null || _searchController.text.isNotEmpty) {
      developer.log('hit, Esc 退出搜索模式');
      _searchSeq++;
      _searchController.clear();
      _searchFocus.unfocus();
      if (_homeFocus.context != null) {
        _homeFocus.requestFocus();
      }
      setState(() => _searchHits = null);
      return;
    }
    if (_noteViewKey.currentState?.dismissSearchOverlays() ?? false) return;
    if (_searchFocus.hasFocus) {
      _searchFocus.unfocus();
      if (_homeFocus.context != null) {
        _homeFocus.requestFocus();
      }
    }
  }

  Future<void> _searchChanged(String value) async {
    final query = value.trim();
    final seq = ++_searchSeq;
    final hits = query.isEmpty ? null : await state.search(query);
    if (!mounted || seq != _searchSeq) {
      return;
    }
    setState(() => _searchHits = hits);
  }

  void _refreshSearchHits() {
    if (_searchHits == null || _refreshingHits) {
      return;
    }
    final query = _searchController.text.trim();
    if (query.isEmpty) {
      return;
    }
    final seq = _searchSeq;
    _refreshingHits = true;
    state.search(query).then((hits) {
      _refreshingHits = false;
      if (!mounted || seq != _searchSeq || _searchHits == null) {
        return;
      }
      if (_sameHits(_searchHits!, hits)) {
        return;
      }
      developer.log(
          'done, 数据变化后重建搜索结果, query: $query, ${_searchHits!.length} -> ${hits.length}');
      setState(() => _searchHits = hits);
    });
  }

  bool _sameHits(List<Note> a, List<Note> b) {
    if (a.length != b.length) {
      return false;
    }
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) {
        return false;
      }
    }
    return true;
  }

  Future<void> _openHit(Note hit) async {
    if (state.isNoteLocked(hit.id)) {
      final ok = await unlockNoteDialog(context, state, hit.id);
      if (!ok || !mounted) {
        return;
      }
    }
    final scope = state.scope;
    if (scope.kind == NoteScopeKind.trash ||
        (scope.kind == NoteScopeKind.notebook &&
            scope.notebookId != hit.notebookId)) {
      await state.selectScope(const NoteScope.all());
      if (!mounted) {
        return;
      }
    }
    await state.openNote(hit.id);
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: state,
      builder: (context, _) {
        final openId = state.openNoteId;
        if (openId != _noteViewKeyId) {
          _noteViewKey = GlobalKey<NoteViewState>();
          _noteViewKeyId = openId;
        }
        final windowWidth = MediaQuery.sizeOf(context).width;
        final isWide = windowWidth >= 900;
        final panes = isWide ? _paneWidths(windowWidth) : (0.0, 0.0);
        final drawerNeeded = !isWide && openId != null;
        final searching = _searchHits != null;
        if (state.startupRestorePending) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) {
              state.resolveStartupRestore(isWide: isWide);
            }
          });
        } else if (isWide &&
            openId == null &&
            !searching &&
            state.scope.kind != NoteScopeKind.trash &&
            state.notes.isNotEmpty) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) {
              state.autoOpenCurrentScope();
            }
          });
        }
        final scaffold = Scaffold(
          key: _scaffoldKey,
          drawer: isWide
              ? null
              : Drawer(
                  backgroundColor: inkOf(context).surface,
                  child: SafeArea(child: _sidebar(compact: true)),
                ),
          floatingActionButton:
              !isWide &&
                  openId == null &&
                  !searching &&
                  state.scope.kind != NoteScopeKind.trash
              ? FloatingActionButton(
                  backgroundColor: inkOf(context).accent,
                  foregroundColor: inkOf(context).onAccent,
                  onPressed: _newNote,
                  child: const Icon(Icons.edit_note),
                )
              : null,
          body: _withBackground(SafeArea(
            child: _syncOverlay(Row(
              children: [
                if (isWide && !state.sidebarHidden)
                  SizedBox(
                      width: panes.$1,
                      child: _paneFill(
                          _sidebar(compact: false),
                          state.bgScope == AppState.bgScopeEmpty)),
                if (isWide && !state.sidebarHidden)
                  _PaneDivider(
                    key: const Key('paneDivider:sidebar'),
                    onDelta: (delta) => state.updateSidebarWidth(
                      (panes.$1 + delta).clamp(
                        AppState.sidebarMinWidth,
                        math.min(
                          AppState.sidebarMaxWidth,
                          windowWidth -
                              _PaneDivider.hitWidth * 2 -
                              AppState.contentMinWidth -
                              panes.$2,
                        ),
                      ),
                    ),
                    onDragEnd: state.persistPaneWidths,
                  ),
                if (isWide)
                  SizedBox(
                      width: panes.$2,
                      child: _paneFill(_listPane(dense: true),
                          state.bgScope == AppState.bgScopeEmpty))
                else if (openId == null)
                  Expanded(
                      child: _paneFill(_listPane(),
                          state.bgScope == AppState.bgScopeEmpty)),
                if (isWide)
                  _PaneDivider(
                    key: const Key('paneDivider:list'),
                    onDelta: (delta) => state.updateListWidth(
                      (panes.$2 + delta).clamp(
                        AppState.listMinWidth,
                        math.min(
                          AppState.listMaxWidth,
                          windowWidth -
                              _PaneDivider.hitWidth * 2 -
                              AppState.contentMinWidth -
                              panes.$1,
                        ),
                      ),
                    ),
                    onDragEnd: state.persistPaneWidths,
                  ),
                if (isWide || openId != null)
                  Expanded(
                    child: openId != null
                        ? _paneFill(
                            NoteView(
                              key: _noteViewKey,
                              state: state,
                              noteId: openId,
                              showBack: drawerNeeded,
                              onBack: state.closeNote,
                              highlightQuery: searching
                                  ? _searchController.text.trim()
                                  : null,
                              onHomeFocus: () {
                                if (_homeFocus.context != null) {
                                  _homeFocus.requestFocus();
                                }
                              },
                            ),
                            state.bgScope != AppState.bgScopeFull)
                        : _contentPlaceholder(),
                  ),
              ],
            )),
          )),
        );
        final guarded = PopScope(
          canPop: isWide || openId == null,
          onPopInvokedWithResult: (didPop, _) {
            if (didPop) {
              return;
            }
            if (_scaffoldKey.currentState?.isDrawerOpen ?? false) {
              Navigator.of(context).pop();
              return;
            }
            _backToList();
          },
          child: scaffold,
        );
        Widget wrapped = guarded;
        if (isDesktopWindow) {
          wrapped = CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.keyF, meta: true):
                  _activateSearch,
              const SingleActivator(LogicalKeyboardKey.keyF, control: true):
                  _activateSearch,
              const SingleActivator(LogicalKeyboardKey.comma, meta: true):
                  _openSettings,
              const SingleActivator(LogicalKeyboardKey.comma, control: true):
                  _openSettings,
            },
            child: Focus(autofocus: true, focusNode: _homeFocus, child: wrapped),
          );
        }
        // Esc 必须挂在 _homeFocus 外层：焦点交回 home 节点后，
        // 挂在其内层的绑定不在派发链上，Esc 会全灭
        wrapped = CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.escape): _exitSearch,
          },
          child: wrapped,
        );
        // 滚轮 PointerSignal 派发到最深的 Scrollable 即被 resolve，外层 Listener
        // 永远收不到；续租必须挂在 GestureBinding 的派发源头观测（不消费事件）
        return Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: (_) => state.touchAppActivity(),
          child: wrapped,
        );
      },
    );
  }

  Widget _syncOverlay(Widget child) {
    return Stack(
      fit: StackFit.expand,
      children: [
        child,
        if (state.sync.syncing)
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: IgnorePointer(
              child: LinearProgressIndicator(
                minHeight: 3,
                color: inkOf(context).accent,
                backgroundColor: inkOf(context).accentSoft,
              ),
            ),
          ),
      ],
    );
  }

  Widget _withBackground(Widget child) {
    return Stack(
      fit: StackFit.expand,
      children: [
        Positioned.fill(
            child: ShellBackground(
                theme: state.bgThemeData, enabled: state.bgShapes)),
        child,
      ],
    );
  }

  Widget _paneFill(Widget child, bool opaque) {
    if (!opaque) {
      return child;
    }
    return ColoredBox(color: inkOf(context).paper, child: child);
  }

  (double, double) _paneWidths(double windowWidth) {
    if (state.sidebarHidden) {
      final available =
          windowWidth - _PaneDivider.hitWidth - AppState.contentMinWidth;
      final list = state.listWidth.clamp(
        AppState.listMinWidth,
        math.min(AppState.listMaxWidth, available),
      );
      return (0.0, list.toDouble());
    }
    final available =
        windowWidth - _PaneDivider.hitWidth * 2 - AppState.contentMinWidth;
    final sidebar = state.sidebarWidth.clamp(
      AppState.sidebarMinWidth,
      math.min(AppState.sidebarMaxWidth, available - AppState.listMinWidth),
    );
    final list = state.listWidth.clamp(
      AppState.listMinWidth,
      math.min(AppState.listMaxWidth, available - sidebar),
    );
    return (sidebar.toDouble(), list.toDouble());
  }

  Widget _syncButton() {
    final engine = state.sync;
    final hasError = engine.lastError != null;
    return SizedBox(
      width: 28,
      height: 28,
      child: Semantics(
        container: true,
        button: true,
        label: hasError ? '同步失败，点击重试' : '立即同步',
        child: IconButton(
          padding: EdgeInsets.zero,
          iconSize: 18,
          onPressed: engine.syncing ? null : _manualSync,
          icon: engine.syncing
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Icon(hasError ? Icons.sync_problem : Icons.sync,
                  color: hasError ? inkOf(context).danger : null),
        ),
      ),
    );
  }

  Future<void> _manualSync() async {
    final outcome = await state.syncNow('manual');
    if (!mounted) {
      return;
    }
    final message = syncResultMessage(outcome, state.sync.remoteNoteCount);
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  Widget _sidebar({required bool compact}) {
    final scope = state.scope;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            spaceMd,
            spaceMd,
            spaceMd,
            spaceSm,
          ),
          child: Row(
            children: [
              const BrandMark(),
              const SizedBox(width: 10),
              Text(
                'onenote',
                style: Theme.of(context).textTheme.titleMedium
                    ?.copyWith(letterSpacing: -0.2),
              ),
            ],
          ),
        ),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.symmetric(horizontal: spaceSm),
            children: [
              ScopeTile(
                icon: Icons.notes,
                label: '全部',
                selected: scope.kind == NoteScopeKind.all,
                onTap: () {
                  state.selectScope(const NoteScope.all());
                  if (compact) Navigator.of(context).pop();
                },
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  spaceMd,
                  spaceMd,
                  spaceSm,
                  spaceXs,
                ),
                child: Row(
                  children: [
                    Text('笔记本', style: Theme.of(context).textTheme.labelSmall),
                    const Spacer(),
                    SizedBox(
                      width: 28,
                      height: 28,
                      child: Semantics(
                        container: true,
                        button: true,
                        label: '新建笔记本',
                        child: IconButton(
                          padding: EdgeInsets.zero,
                          iconSize: 16,
                          onPressed: _newNotebook,
                          icon: const Icon(Icons.add),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              for (final notebook in state.notebooks)
                ScopeTile(
                  dotColor: Color(notebook.color),
                  label: notebook.name,
                  locked: state.isNotebookLocked(notebook.id),
                  selected:
                      scope.kind == NoteScopeKind.notebook &&
                      scope.notebookId == notebook.id,
                  onTap: () async {
                    if (state.isNotebookLocked(notebook.id)) {
                      final ok = await unlockNotebookDialog(
                          context, state, notebook.id);
                      if (!ok || !mounted) {
                        return;
                      }
                    }
                    await state.selectScope(NoteScope.notebook(notebook.id));
                    if (compact && mounted) Navigator.of(context).pop();
                  },
                  onContext: (position) => _notebookContext(notebook, position),
                ),
              const SizedBox(height: spaceSm),
              ScopeTile(
                icon: Icons.delete_outline,
                label: '回收站',
                selected: scope.kind == NoteScopeKind.trash,
                onTap: () {
                  state.selectScope(const NoteScope.trash());
                  if (compact) Navigator.of(context).pop();
                },
              ),
            ],
          ),
        ),
        Container(
          decoration: BoxDecoration(
            border: Border(
              top: BorderSide(color: inkOf(context).hairline),
            ),
          ),
          padding: const EdgeInsets.fromLTRB(spaceMd, spaceSm, spaceMd, spaceMd),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (state.sync.syncing ||
                  state.sync.lastError != null ||
                  state.sync.lastSyncAt != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: spaceXs),
                  child: Text(
                    state.sync.syncing
                        ? '正在同步…'
                        : state.sync.lastError != null
                            ? '同步失败，点击同步重试'
                            : '上次同步 ${formatSyncCaption(state.sync.lastSyncAt!)}',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: state.sync.lastError != null &&
                                  !state.sync.syncing
                              ? inkOf(context).danger
                              : inkOf(context).inkMuted,
                        ),
                  ),
                ),
              Row(
                children: [
                  _syncButton(),
                  const SizedBox(width: 4),
                  SizedBox(
                    width: 28,
                    height: 28,
                    child: Semantics(
                      container: true,
                      button: true,
                      label: '设置',
                      child: IconButton(
                        padding: EdgeInsets.zero,
                        iconSize: 18,
                        onPressed: _openSettings,
                        icon: const Icon(Icons.tune),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _contentPlaceholder() {
    final t = inkOf(context);
    final isTrash = state.scope.kind == NoteScopeKind.trash;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Opacity(
            opacity: 0.9,
            child: Image.asset(
              'assets/images/logo.png',
              width: 72,
              height: 72,
              filterQuality: FilterQuality.medium,
            ),
          ),
          const SizedBox(height: spaceMd),
          Text(
            isTrash ? '回收站中的笔记可恢复或彻底删除' : '没有可显示的笔记',
            style: Theme.of(context).textTheme.bodyMedium
                ?.copyWith(color: t.inkMuted),
          ),
          if (!isTrash && _searchHits == null) ...[
            const SizedBox(height: spaceMd),
            FilledButton.icon(
              onPressed: _newNote,
              icon: const Icon(Icons.edit_note, size: 18),
              label: const Text('新建笔记'),
            ),
          ],
        ],
      ),
    );
  }

  Widget _listPane({bool dense = false}) {
    final t = inkOf(context);
    final isTrash = state.scope.kind == NoteScopeKind.trash;
    final searching = _searchHits != null;
    final list = searching ? _searchHits! : state.notes;
    final noteAccents =
        !searching && state.scope.kind == NoteScopeKind.notebook
            ? noteAccentColors(list)
            : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            spaceMd,
            spaceMd,
            spaceMd,
            spaceSm,
          ),
          child: Row(
            children: [
              if (!dense && MediaQuery.sizeOf(context).width < 900)
                Semantics(
                  container: true,
                  button: true,
                  label: '打开侧栏',
                  child: IconButton(
                    onPressed: () => _scaffoldKey.currentState?.openDrawer(),
                    icon: const Icon(Icons.menu),
                  ),
                ),
              if (dense) ...[
                SizedBox(
                  width: 28,
                  height: 28,
                  child: Semantics(
                    container: true,
                    button: true,
                    label: state.sidebarHidden ? '显示侧栏' : '隐藏侧栏',
                    child: IconButton(
                      padding: EdgeInsets.zero,
                      iconSize: 18,
                      onPressed: state.toggleSidebarHidden,
                      icon: Icon(state.sidebarHidden
                          ? Icons.view_sidebar
                          : Icons.view_sidebar_outlined),
                    ),
                  ),
                ),
                const SizedBox(width: spaceSm),
              ],
              Expanded(
                child: ValueListenableBuilder<TextEditingValue>(
                  valueListenable: _searchController,
                  builder: (context, value, _) => TextField(
                    controller: _searchController,
                    focusNode: _searchFocus,
                    onChanged: _searchChanged,
                    decoration: InputDecoration(
                      hintText: state.searchScope.isEmpty
                          ? '搜索全部笔记'
                          : '搜索 ${state.searchScope.length} 本笔记本',
                      prefixIcon:
                          Icon(Icons.search, color: t.inkFaint, size: 20),
                      suffixIcon: value.text.isEmpty
                          ? null
                          : Semantics(
                              container: true,
                              button: true,
                              label: '清除搜索',
                              child: IconButton(
                                onPressed: () {
                                  _searchSeq++;
                                  _searchController.clear();
                                  setState(() => _searchHits = null);
                                },
                                icon: const Icon(Icons.close, size: 18),
                              ),
                            ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(
            spaceLg,
            spaceXs,
            spaceMd,
            spaceSm,
          ),
          child: Row(
            children: [
              Flexible(
                child: Text(
                  searching ? '搜索结果' : _scopeTitle(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleLarge
                      ?.copyWith(letterSpacing: -0.3),
                ),
              ),
              const SizedBox(width: spaceSm),
              Text(
                state.sync.syncing ? '同步中…' : '${list.length}',
                style: Theme.of(context).textTheme.labelSmall,
              ),
              if (!searching && !isTrash) ...[
                const Spacer(),
                SizedBox(
                  width: 28,
                  height: 28,
                  child: Semantics(
                    container: true,
                    button: true,
                    label: '新建笔记',
                    child: IconButton(
                      padding: EdgeInsets.zero,
                      iconSize: 16,
                      onPressed: _newNote,
                      icon: const Icon(Icons.add),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
        Expanded(
          child: list.isEmpty
              ? EmptyState(
                  searching: searching,
                  isTrash: isTrash,
                  onNew: _newNote,
                )
              : searching
                  ? _searchList(list, dense: dense)
                  : ListView.separated(
                  padding: const EdgeInsets.fromLTRB(spaceMd, 0, spaceMd, 96),
                  itemCount: list.length + (isTrash ? 0 : 1),
                  separatorBuilder: (_, _) => const SizedBox(height: spaceSm),
                  itemBuilder: (context, index) {
                    if (index == list.length) {
                      return Tooltip(
                        message: '新建笔记',
                        child: OutlinedButton(
                        onPressed: _newNote,
                        style: ButtonStyle(
                          mouseCursor: const WidgetStatePropertyAll(
                            SystemMouseCursors.click,
                          ),
                          foregroundColor: WidgetStatePropertyAll(
                            t.accentText,
                          ),
                          overlayColor: WidgetStatePropertyAll(t.accentSoft),
                          side: WidgetStatePropertyAll(
                            BorderSide(color: t.hairline),
                          ),
                          minimumSize: const WidgetStatePropertyAll(
                            Size(0, 44),
                          ),
                          shape: WidgetStatePropertyAll(
                            RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(radiusMd),
                            ),
                          ),
                        ),
                        child: const Icon(Icons.add, size: 18),
                        ),
                      );
                    }
                    final note = list[index];
                    if (isTrash) {
                      return _trashCard(note);
                    }
                    return NoteCard(
                      note: note,
                      conflicted: state.sync.conflictIds.contains(note.id),
                      locked: state.isNoteLocked(note.id),
                      tintColor: Color(noteAccents?[note.id] ??
                          state.notebookColor(note.notebookId)),
                      highlight: searching
                          ? _searchController.text.trim()
                          : null,
                      selected: dense && note.id == state.openNoteId,
                      dense: dense,
                      recessed: dense && state.openNoteId != null,
                      onTap: () async {
                        if (searching) {
                          await _openHit(note);
                          return;
                        }
                        if (state.isNoteLocked(note.id)) {
                          final ok =
                              await unlockNoteDialog(context, state, note.id);
                          if (!ok || !mounted) {
                            return;
                          }
                        }
                        await state.openNote(note.id);
                      },
                      onContext: (position) => _noteContext(note, position,
                          canReorder:
                              state.scope.kind == NoteScopeKind.notebook),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _searchList(List<Note> hits, {required bool dense}) {
    final t = inkOf(context);
    final entries = <_SearchEntry>[];
    for (final notebook in state.notebooks) {
      final group = hits.where((n) => n.notebookId == notebook.id).toList();
      if (group.isEmpty) {
        continue;
      }
      entries.add(_SearchEntry.header(notebook, group.length));
      for (final note in group) {
        entries.add(_SearchEntry.note(note));
      }
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(spaceMd, 0, spaceMd, 96),
      itemCount: entries.length,
      separatorBuilder: (_, _) => const SizedBox(height: spaceSm),
      itemBuilder: (context, index) {
        final entry = entries[index];
        final notebook = entry.notebook;
        if (notebook != null) {
          return Padding(
            key: ValueKey('searchGroup:${notebook.id}'),
            padding: EdgeInsets.only(top: index == 0 ? 0 : spaceMd),
            child: Row(
              children: [
                SizedBox(
                  width: 18,
                  child: Center(
                    child: NotebookColorBar(color: Color(notebook.color)),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    notebook.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                      color: t.inkMuted,
                    ),
                  ),
                ),
                Text(
                  '${entry.count}',
                  style: Theme.of(context).textTheme.labelSmall,
                ),
              ],
            ),
          );
        }
        final note = entry.note!;
        return NoteCard(
          note: note,
          conflicted: state.sync.conflictIds.contains(note.id),
          locked: state.isNoteLocked(note.id),
          tintColor: Color(state.notebookColor(note.notebookId)),
          highlight: _searchController.text.trim(),
          selected: dense && note.id == state.openNoteId,
          dense: dense,
          recessed: dense && state.openNoteId != null,
          onTap: () => _openHit(note),
          onContext: (position) => _noteContext(note, position),
        );
      },
    );
  }

  String _scopeTitle() => switch (state.scope.kind) {
    NoteScopeKind.all => '全部',
    NoteScopeKind.trash => '回收站',
    NoteScopeKind.notebook => state.notebookName(state.scope.notebookId!),
  };

  Widget _trashCard(Note note) {
    final t = inkOf(context);
    final locked = state.isNoteLocked(note.id);
    return Container(
      decoration: BoxDecoration(
        color: t.surface,
        borderRadius: BorderRadius.circular(radiusMd),
        border: Border.all(color: t.hairline),
      ),
      padding: const EdgeInsets.fromLTRB(spaceMd, spaceMd, spaceSm, spaceMd),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        noteDisplayTitle(note),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(color: t.inkMuted),
                      ),
                    ),
                    if (locked) ...[
                      const SizedBox(width: spaceXs),
                      Icon(Icons.lock_outline, size: 16, color: t.inkMuted),
                    ],
                  ],
                ),
                const SizedBox(height: spaceXs),
                Text(
                  '${state.notebookName(note.notebookId)} · ${note.deletedAt == null ? '' : formatDateTime(note.deletedAt!)}',
                  style: Theme.of(context).textTheme.labelSmall,
                ),
              ],
            ),
          ),
          TextButton(
            onPressed: () async {
              if (locked) {
                final ok = await unlockNoteDialog(context, state, note.id);
                if (!ok || !mounted) {
                  return;
                }
              }
              await state.restoreNote(note.id);
            },
            child: const Text('恢复'),
          ),
          TextButton(
            onPressed: () async {
              if (locked) {
                final unlocked =
                    await unlockNoteDialog(context, state, note.id);
                if (!unlocked || !mounted) {
                  return;
                }
              }
              final ok = await confirm(
                context,
                title: '彻底删除',
                message: '「${noteDisplayTitle(note)}」及其全部版本将被删除，不可恢复。',
                confirmLabel: '彻底删除',
                danger: true,
              );
              if (ok) {
                await state.hardDeleteNote(note.id);
              }
            },
            style: TextButton.styleFrom(foregroundColor: t.danger),
            child: const Text('删除'),
          ),
        ],
      ),
    );
  }
}

class _SearchEntry {
  const _SearchEntry.header(this.notebook, this.count) : note = null;
  const _SearchEntry.note(this.note)
    : notebook = null,
      count = 0;

  final Notebook? notebook;
  final Note? note;
  final int count;
}

class _PaneDivider extends StatefulWidget {
  const _PaneDivider({
    super.key,
    required this.onDelta,
    required this.onDragEnd,
  });

  static const hitWidth = 8.0;

  final void Function(double delta) onDelta;
  final Future<void> Function() onDragEnd;

  @override
  State<_PaneDivider> createState() => _PaneDividerState();
}

class _PaneDividerState extends State<_PaneDivider> {
  bool _hovering = false;
  bool _dragging = false;

  void _endDrag() {
    setState(() => _dragging = false);
    widget.onDragEnd();
  }

  @override
  Widget build(BuildContext context) {
    final t = inkOf(context);
    final active = _hovering || _dragging;
    return MouseRegion(
      cursor: SystemMouseCursors.resizeColumn,
      onEnter: (_) => setState(() => _hovering = true),
      onExit: (_) => setState(() => _hovering = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onHorizontalDragStart: (_) => setState(() => _dragging = true),
        onHorizontalDragUpdate: (details) => widget.onDelta(details.delta.dx),
        onHorizontalDragEnd: (_) => _endDrag(),
        onHorizontalDragCancel: _endDrag,
        child: SizedBox(
          width: _PaneDivider.hitWidth,
          child: Center(
            child: Container(width: 1, color: active ? t.accent : t.hairline),
          ),
        ),
      ),
    );
  }
}
