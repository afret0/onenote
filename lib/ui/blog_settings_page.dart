import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../blog/blog_config.dart';
import '../data/app_db.dart';
import '../state/app_state.dart';
import 'dialogs.dart';
import 'theme.dart';

class BlogSettingsPage extends StatefulWidget {
  const BlogSettingsPage({super.key, required this.state, this.notebookId});

  final AppState state;
  final String? notebookId;

  @override
  State<BlogSettingsPage> createState() => _BlogSettingsPageState();
}

class _BlogSettingsPageState extends State<BlogSettingsPage> {
  AppState get state => widget.state;

  bool get _isOverride => widget.notebookId != null;

  bool _loaded = false;
  bool _saving = false;
  bool _obscureSecret = true;
  bool _mirrorEnabled = true;
  BlogConfig _global = const BlogConfig();
  Map<String, BlogOverride?> _overrides = {};

  final _repo = TextEditingController();
  final _branch = TextEditingController();
  final _token = TextEditingController();
  final _postsDir = TextEditingController();
  final _imgDir = TextEditingController();
  final _siteUrl = TextEditingController();
  final _deployRepo = TextEditingController();
  final _deployBranch = TextEditingController();
  final _sftpHost = TextEditingController();
  final _sftpPort = TextEditingController();
  final _sftpUser = TextEditingController();
  final _sftpPass = TextEditingController();
  final _sftpKey = TextEditingController();
  final _sftpKeyPass = TextEditingController();
  final _sftpDir = TextEditingController();

  List<TextEditingController> get _controllers => [
        _repo,
        _branch,
        _token,
        _postsDir,
        _imgDir,
        _siteUrl,
        _deployRepo,
        _deployBranch,
        _sftpHost,
        _sftpPort,
        _sftpUser,
        _sftpPass,
        _sftpKey,
        _sftpKeyPass,
        _sftpDir,
      ];

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    for (final controller in _controllers) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    final global = await state.blog.configFor(null);
    BlogOverride? override;
    final overrides = <String, BlogOverride?>{};
    if (_isOverride) {
      override = await state.blog.overrideOf(widget.notebookId!);
    } else {
      for (final notebook in state.notebooks) {
        if (notebook.type == AppDb.notebookTypeBlog) {
          overrides[notebook.id] = await state.blog.overrideOf(notebook.id);
        }
      }
    }
    if (!mounted) {
      return;
    }
    setState(() {
      _global = global;
      _overrides = overrides;
      if (_isOverride) {
        final o = override ?? const BlogOverride();
        _repo.text = o.repo;
        _branch.text = o.branch;
        _token.text = o.token;
        _postsDir.text = o.postsDir;
        _imgDir.text = o.imgDir;
        _siteUrl.text = o.siteUrl;
        _deployRepo.text = o.deployRepo;
        _deployBranch.text = o.deployBranch;
        _sftpHost.text = o.sftpHost;
        _sftpPort.text = o.sftpPort;
        _sftpUser.text = o.sftpUser;
        _sftpPass.text = o.sftpPass;
        _sftpKey.text = o.sftpKey;
        _sftpKeyPass.text = o.sftpKeyPass;
        _sftpDir.text = o.sftpDir;
        _mirrorEnabled = o.mirrorEnabled ?? global.mirrorEnabled;
      } else {
        _repo.text = global.repo;
        _branch.text = global.branch;
        _token.text = global.token;
        _postsDir.text = global.postsDir;
        _imgDir.text = global.imgDir;
        _siteUrl.text = global.siteUrl;
        _deployRepo.text = global.deployRepo;
        _deployBranch.text = global.deployBranch;
        _sftpHost.text = global.sftpHost;
        _sftpPort.text = global.sftpPort;
        _sftpUser.text = global.sftpUser;
        _sftpPass.text = global.sftpPass;
        _sftpKey.text = global.sftpKey;
        _sftpKeyPass.text = global.sftpKeyPass;
        _sftpDir.text = global.sftpDir;
        _mirrorEnabled = global.mirrorEnabled;
      }
      _loaded = true;
    });
  }

  BlogConfig _formConfig() => BlogConfig(
        repo: _repo.text.trim(),
        branch: _branch.text.trim(),
        token: _token.text.trim(),
        postsDir: _postsDir.text.trim(),
        imgDir: _imgDir.text.trim(),
        siteUrl: _siteUrl.text.trim(),
        deployRepo: _deployRepo.text.trim(),
        deployBranch: _deployBranch.text.trim(),
        sftpHost: _sftpHost.text.trim(),
        sftpPort: _sftpPort.text.trim(),
        sftpUser: _sftpUser.text.trim(),
        sftpPass: _sftpPass.text,
        sftpKey: _sftpKey.text,
        sftpKeyPass: _sftpKeyPass.text,
        sftpDir: _sftpDir.text.trim(),
        mirrorEnabled: _mirrorEnabled,
      );

  Future<void> _save() async {
    setState(() => _saving = true);
    final config = _formConfig();
    if (_isOverride) {
      await state.blog.saveOverride(
          widget.notebookId!,
          BlogOverride(
            enabled: true,
            repo: config.repo,
            branch: config.branch,
            token: config.token,
            postsDir: config.postsDir,
            imgDir: config.imgDir,
            siteUrl: config.siteUrl,
            deployRepo: config.deployRepo,
            deployBranch: config.deployBranch,
            sftpHost: config.sftpHost,
            sftpPort: config.sftpPort,
            sftpUser: config.sftpUser,
            sftpPass: config.sftpPass,
            sftpKey: config.sftpKey,
            sftpKeyPass: config.sftpKeyPass,
            sftpDir: config.sftpDir,
            mirrorEnabled: _mirrorEnabled,
          ));
    } else {
      await state.blog.saveGlobalConfig(config);
    }
    if (!mounted) {
      return;
    }
    setState(() => _saving = false);
    ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_isOverride ? '独立配置已保存' : '博客配置已保存')));
  }

  Future<void> _clearOverride() async {
    final ok = await confirm(context,
        title: '恢复使用全局配置',
        message: '将删除这本笔记本的独立博客配置（含已填写的字段），改回全局配置。',
        confirmLabel: '恢复全局',
        danger: true);
    if (!ok || !mounted) {
      return;
    }
    await state.blog.saveOverride(widget.notebookId!, null);
    if (mounted) {
      Navigator.maybePop(context);
    }
  }

  Future<void> _initWorkflow() async {
    final error = await state.blog.initWorkflow(notebookId: widget.notebookId);
    if (!mounted) {
      return;
    }
    final String message;
    if (error == null) {
      final config = await state.blog.configFor(widget.notebookId);
      message = '已写入构建 workflow。请到 ${config.effectiveRepo} 的 '
          'Settings → Secrets and variables → Actions 添加 DEPLOY_TOKEN'
          '（对 ${config.effectiveDeployRepo} 有 repo 权限的 PAT），'
          '之后每次发布都会云端构建并推送到博客仓库';
    } else if (error.contains('403')) {
      message = '$error；classic PAT 需勾选 workflow 权限，'
          'fine-grained PAT 需 Workflows 读写权限';
    } else {
      message = error;
    }
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<void> _mirrorNow() async {
    final outcome =
        await state.mirrorBlogNow(notebookId: widget.notebookId);
    if (!mounted) {
      return;
    }
    final message = outcome.ok
        ? '镜像完成 · 上传 ${outcome.uploaded} 个文件 · 删除 ${outcome.removed} 个'
        : outcome.error ?? '镜像失败';
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _resetFingerprint() async {
    final config = await state.blog.configFor(widget.notebookId);
    if (!mounted) {
      return;
    }
    if (config.sftpHost.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('先填写服务器主机并保存')));
      return;
    }
    final ok = await confirm(context,
        title: '重置主机指纹',
        message: '已记住 ${config.sftpHost.trim()} 的主机指纹。'
            '重置后下次连接会信任新指纹（仅在服务器重装 / 换机后使用）。',
        confirmLabel: '重置',
        danger: true);
    if (!ok || !mounted) {
      return;
    }
    await state.blog.resetSftpFingerprint(config);
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('主机指纹已重置')));
    }
  }

  Future<void> _toggleOverride(String notebookId, bool enabled) async {
    final existing = _overrides[notebookId] ?? const BlogOverride();
    await state.blog.saveOverride(
        notebookId,
        BlogOverride(
          enabled: enabled,
          repo: existing.repo,
          branch: existing.branch,
          token: existing.token,
          postsDir: existing.postsDir,
          imgDir: existing.imgDir,
          siteUrl: existing.siteUrl,
          deployRepo: existing.deployRepo,
          deployBranch: existing.deployBranch,
          sftpHost: existing.sftpHost,
          sftpPort: existing.sftpPort,
          sftpUser: existing.sftpUser,
          sftpPass: existing.sftpPass,
          sftpKey: existing.sftpKey,
          sftpKeyPass: existing.sftpKeyPass,
          sftpDir: existing.sftpDir,
          mirrorEnabled: existing.mirrorEnabled,
        ));
    final saved = await state.blog.overrideOf(notebookId);
    if (mounted) {
      setState(() => _overrides[notebookId] = saved);
    }
  }

  Future<void> _openOverride(String notebookId) async {
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) =>
          BlogSettingsPage(state: state, notebookId: notebookId),
    ));
    if (mounted) {
      await _load();
    }
  }

  String _hint(String own, String globalValue) {
    if (!_isOverride) {
      return own;
    }
    return globalValue.isEmpty ? '沿用全局（未设置）' : '沿用全局：$globalValue';
  }

  @override
  Widget build(BuildContext context) {
    final t = inkOf(context);
    final blogNotebooks = [
      for (final notebook in state.notebooks)
        if (notebook.type == AppDb.notebookTypeBlog) notebook,
    ];
    final notebookName = _isOverride
        ? state.notebooks
            .where((n) => n.id == widget.notebookId)
            .map((n) => n.name)
            .firstOrNull
        : null;
    return AnimatedBuilder(
      animation: state,
      builder: (context, _) => Scaffold(
        appBar: AppBar(
          backgroundColor: t.paper,
          title: Text(notebookName == null ? '博客' : '博客 · $notebookName'),
          leading: Transform.translate(
            offset: const Offset(spaceSm, spaceSm),
            child: IconButton(
              onPressed: () => Navigator.maybePop(context),
              icon: const Icon(Icons.arrow_back_ios),
            ),
          ),
        ),
        body: !_loaded
            ? const Center(child: CircularProgressIndicator())
            : Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 720),
                  child: ListView(
                    padding: const EdgeInsets.all(spaceLg),
                    children: [
                      if (_isOverride) ...[
                        Text(
                          '留空的字段沿用全局配置；保存后这本笔记本使用独立配置。',
                          style: Theme.of(context)
                              .textTheme
                              .bodySmall
                              ?.copyWith(color: t.inkMuted),
                        ),
                        const SizedBox(height: spaceLg),
                      ],
                      _card([
                        _field('源仓库（owner/repo）', _repo,
                            hint: _isOverride
                                ? _hint('', _global.effectiveRepo)
                                : 'afret0/myblog'),
                        _field('分支', _branch,
                            hint: _isOverride
                                ? _hint('', _global.effectiveBranch)
                                : '默认 master'),
                        _field('访问令牌（PAT）', _token,
                            secret: true,
                            hint: _isOverride
                                ? '沿用全局令牌'
                                : '需 repo 权限；初始化构建另需 workflow 权限'),
                        _field('文章目录', _postsDir,
                            hint: _isOverride
                                ? _hint('', _global.effectivePostsDir)
                                : '默认 source/_posts'),
                        _field('图片目录', _imgDir,
                            hint: _isOverride
                                ? _hint('', _global.effectiveImgDir)
                                : '默认 source/img'),
                        _field('博客地址', _siteUrl,
                            hint: _isOverride
                                ? _hint('', _global.effectiveSiteUrl)
                                : 'https://blog.afreto.top'),
                        _field('部署仓库（成品站）', _deployRepo,
                            hint: _isOverride
                                ? _hint('', _global.effectiveDeployRepo)
                                : '默认 owner/owner.github.io'),
                        _field('部署分支', _deployBranch,
                            hint: _isOverride
                                ? _hint('', _global.effectiveDeployBranch)
                                : '默认 master'),
                        _saveButton(),
                      ]),
                      const SizedBox(height: spaceLg),
                      _card([
                        _row(
                          icon: Icons.construction_outlined,
                          title: '初始化云端构建',
                          subtitle: '向源仓库写入 GitHub Actions workflow：'
                              '云端 hexo generate 后推送成品到部署仓库，'
                              '本机与服务器都不需要安装 hexo',
                          action: '',
                          onTap: _initWorkflow,
                        ),
                      ]),
                      const SizedBox(height: spaceLg),
                      _card([
                        _field('服务器主机', _sftpHost,
                            hint: _isOverride
                                ? _hint('', _global.sftpHost)
                                : ' example.com 或 IP'),
                        _field('端口', _sftpPort,
                            hint: _isOverride
                                ? _hint('', _global.effectiveSftpPort.toString())
                                : '默认 22'),
                        _field('用户名', _sftpUser,
                            hint: _isOverride ? _hint('', _global.sftpUser) : ''),
                        _field('密码', _sftpPass,
                            secret: true,
                            hint: _isOverride ? '沿用全局密码' : '与私钥二选一'),
                        _pemField(),
                        _field('私钥口令', _sftpKeyPass,
                            secret: true, hint: '私钥未加密则留空'),
                        _field('站点根目录（远程绝对路径）', _sftpDir,
                            hint: _isOverride
                                ? _hint('', _global.sftpDir)
                                : '/var/www/blog'),
                        Divider(height: 1, color: t.hairline),
                        _switchRow(
                          icon: Icons.auto_mode_outlined,
                          title: '发布后自动镜像',
                          subtitle: kIsWeb
                              ? 'web 端不支持 SFTP，请在桌面 / 移动端使用'
                              : '发布成功后等云端构建完成，自动增量搬运成品到服务器',
                          value: _mirrorEnabled,
                          onChanged: (value) =>
                              setState(() => _mirrorEnabled = value),
                        ),
                        _saveButton(),
                      ]),
                      const SizedBox(height: spaceLg),
                      _card([
                        _row(
                          icon: Icons.cloud_upload_outlined,
                          title: '立即镜像',
                          subtitle: state.blog.mirroring
                              ? '${state.blog.mirrorStage}'
                                  '${state.blog.mirrorTotal > 0 ? ' · ${state.blog.mirrorDone}/${state.blog.mirrorTotal}' : ''}'
                              : kIsWeb
                                  ? 'web 端不支持 SFTP 镜像'
                                  : '手动把部署仓库的最新成品增量搬到服务器',
                          action: '',
                          onTap: state.blog.mirroring || kIsWeb
                              ? () {}
                              : _mirrorNow,
                        ),
                        Divider(height: 1, color: t.hairline),
                        _row(
                          icon: Icons.fingerprint,
                          title: '重置主机指纹',
                          subtitle: '首次连接会记住服务器指纹，之后指纹变化将拒绝连接；'
                              '服务器重装后在这里重置',
                          action: '',
                          onTap: _resetFingerprint,
                        ),
                      ]),
                      if (!_isOverride) ...[
                        const SizedBox(height: spaceLg),
                        _card([
                          for (var i = 0; i < blogNotebooks.length; i++) ...[
                            if (i > 0) Divider(height: 1, color: t.hairline),
                            _notebookOverrideRow(blogNotebooks[i]),
                          ],
                          if (blogNotebooks.isEmpty)
                            Padding(
                              padding: const EdgeInsets.all(spaceMd),
                              child: Text(
                                '还没有博客笔记本：在侧栏右键笔记本 → 修改笔记本类型',
                                style: Theme.of(context)
                                    .textTheme
                                    .bodySmall
                                    ?.copyWith(color: t.inkFaint),
                              ),
                            ),
                        ]),
                      ],
                      if (_isOverride) ...[
                        const SizedBox(height: spaceLg),
                        _card([
                          _row(
                            icon: Icons.restore,
                            title: '恢复使用全局配置',
                            subtitle: '删除这本笔记本的独立配置',
                            action: '',
                            onTap: _clearOverride,
                            danger: true,
                          ),
                        ]),
                      ],
                      const SizedBox(height: spaceLg),
                      Text(
                        '发布管道：笔记右键「发布到博客」→ 正文与图片推送到源仓库 → '
                        'GitHub Actions 云端构建 → 成品推送到部署仓库（GitHub Pages）。'
                        '配置服务器后，成品会按提交差异增量镜像到服务器，直接由 '
                        'nginx / caddy 伺服。令牌与服务器凭据只存本机，不参与笔记同步。',
                        style: Theme.of(context)
                            .textTheme
                            .bodySmall
                            ?.copyWith(color: t.inkMuted),
                      ),
                      const SizedBox(height: spaceXxl),
                    ],
                  ),
                ),
              ),
      ),
    );
  }

  Widget _saveButton() => Padding(
        padding: const EdgeInsets.fromLTRB(spaceMd, spaceSm, spaceMd, spaceMd),
        child: Align(
          alignment: Alignment.centerRight,
          child: FilledButton(
            onPressed: _saving ? null : _save,
            child: Text(_saving ? '保存中…' : '保存配置'),
          ),
        ),
      );

  Widget _notebookOverrideRow(Notebook notebook) {
    final t = inkOf(context);
    final enabled = _overrides[notebook.id]?.enabled ?? false;
    return InkWell(
      mouseCursor: SystemMouseCursors.click,
      onTap: () => _openOverride(notebook.id),
      borderRadius: BorderRadius.circular(radiusLg),
      child: Padding(
        padding: const EdgeInsets.all(spaceMd),
        child: Row(
          children: [
            Container(
              width: 10,
              height: 10,
              decoration: BoxDecoration(
                color: Color(notebook.color),
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: spaceMd),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(notebook.name,
                      style: Theme.of(context).textTheme.bodyMedium),
                  const SizedBox(height: 2),
                  Text(enabled ? '独立配置（点击编辑）' : '使用全局配置（点击可单独配置）',
                      style: Theme.of(context)
                          .textTheme
                          .bodySmall
                          ?.copyWith(color: t.inkMuted)),
                ],
              ),
            ),
            const SizedBox(width: spaceSm),
            Switch(
              value: enabled,
              onChanged: (value) => _toggleOverride(notebook.id, value),
            ),
            Icon(Icons.chevron_right, size: 18, color: t.inkFaint),
          ],
        ),
      ),
    );
  }

  Widget _switchRow({
    required IconData icon,
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    final t = inkOf(context);
    return InkWell(
      mouseCursor: SystemMouseCursors.click,
      onTap: () => onChanged(!value),
      borderRadius: BorderRadius.circular(radiusLg),
      child: Padding(
        padding: const EdgeInsets.all(spaceMd),
        child: Row(
          children: [
            Icon(icon, size: 20, color: t.inkMuted),
            const SizedBox(width: spaceMd),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title,
                      style: Theme.of(context).textTheme.bodyMedium),
                  const SizedBox(height: 2),
                  Text(subtitle,
                      style: Theme.of(context)
                          .textTheme
                          .bodySmall
                          ?.copyWith(color: t.inkMuted)),
                ],
              ),
            ),
            const SizedBox(width: spaceSm),
            Switch(value: value, onChanged: onChanged),
          ],
        ),
      ),
    );
  }

  Widget _pemField() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(spaceMd, spaceSm, spaceMd, 0),
      child: TextField(
        controller: _sftpKey,
        maxLines: 4,
        minLines: 2,
        style: const TextStyle(fontSize: 13),
        decoration: InputDecoration(
          labelText: '私钥（PEM 全文，可选）',
          hintText: _isOverride
              ? '沿用全局私钥'
              : '-----BEGIN OPENSSH PRIVATE KEY-----',
          alignLabelWithHint: true,
        ),
      ),
    );
  }

  Widget _card(List<Widget> children) {
    final t = inkOf(context);
    return Container(
      decoration: BoxDecoration(
        color: t.surface,
        borderRadius: BorderRadius.circular(radiusLg),
        border: Border.all(color: t.hairline),
      ),
      child: Material(
        type: MaterialType.transparency,
        borderRadius: BorderRadius.circular(radiusLg),
        child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: children),
      ),
    );
  }

  Widget _field(String label, TextEditingController controller,
      {String hint = '', bool secret = false}) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(spaceMd, spaceSm, spaceMd, 0),
      child: TextField(
        controller: controller,
        obscureText: secret && _obscureSecret,
        decoration: InputDecoration(
          labelText: label,
          hintText: hint,
          suffixIcon: secret
              ? IconButton(
                  onPressed: () =>
                      setState(() => _obscureSecret = !_obscureSecret),
                  icon: Icon(
                    _obscureSecret
                        ? Icons.visibility_outlined
                        : Icons.visibility_off_outlined,
                    size: 18,
                  ),
                )
              : null,
        ),
      ),
    );
  }

  Widget _row({
    required IconData icon,
    required String title,
    required String subtitle,
    required String action,
    required VoidCallback onTap,
    bool danger = false,
  }) {
    final t = inkOf(context);
    return InkWell(
      mouseCursor: SystemMouseCursors.click,
      onTap: onTap,
      borderRadius: BorderRadius.circular(radiusLg),
      child: Padding(
        padding: const EdgeInsets.all(spaceMd),
        child: Row(
          children: [
            Icon(icon, size: 20, color: danger ? t.danger : t.inkMuted),
            const SizedBox(width: spaceMd),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title,
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: danger ? t.danger : null)),
                  const SizedBox(height: 2),
                  Text(subtitle,
                      style: Theme.of(context)
                          .textTheme
                          .bodySmall
                          ?.copyWith(color: t.inkMuted)),
                ],
              ),
            ),
            if (action.isNotEmpty) ...[
              const SizedBox(width: spaceSm),
              Text(action,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: t.accentText, fontWeight: FontWeight.w600)),
            ],
            Icon(Icons.chevron_right, size: 18, color: t.inkFaint),
          ],
        ),
      ),
    );
  }
}