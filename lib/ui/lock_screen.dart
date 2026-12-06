import 'dart:async';
import 'dart:developer' as developer;

import 'package:flutter/material.dart';

import '../data/app_db.dart';
import '../data/password_lock.dart';
import '../lock/app_focus.dart';
import '../lock/bio_binding.dart';
import '../lock/biometrics.dart';
import '../lock/silent_verify.dart';
import '../state/lock_attempts.dart';
import '../sync/sync_engine.dart';
import 'password_field.dart';
import 'theme.dart';
import 'widgets.dart';

class LockGate extends StatefulWidget {
  const LockGate(
      {super.key,
      required this.globalDb,
      required this.onUnlocked,
      this.forcePassword = false});

  final AppDb globalDb;
  final void Function(AppDb db, String? spaceId) onUnlocked;
  final bool forcePassword;

  static const markerSyncBudget = Duration(seconds: 3);

  @override
  State<LockGate> createState() => _LockGateState();
}

class _LockGateState extends State<LockGate> {
  final _controller = MaskedPasswordController();
  final _focus = FocusNode();
  bool _preparing = true;
  bool _entered = false;
  bool _obscure = true;
  bool _busy = false;
  bool _bioAvailable = false;
  bool _bioExpired = false;
  String? _error;
  int _cooldownMs = 0;
  List<PasswordLock> _autoLocks = [];
  Timer? _cooldownTimer;
  Timer? _autoTimer;
  ForegroundWait? _bioWait;
  late final LockAttempts _rootAttempts;

  @override
  void initState() {
    super.initState();
    _rootAttempts = LockAttempts(widget.globalDb);
    _prepare();
  }

  @override
  void dispose() {
    _cooldownTimer?.cancel();
    _autoTimer?.cancel();
    _bioWait?.cancel();
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _prepare() async {
    final lock =
        PasswordLock.parse(await widget.globalDb.getSetting(AppDb.appLockKey));
    if (!mounted) {
      return;
    }
    if (lock != null && lock.active) {
      await _readyLocal();
      unawaited(_reconcileMarkers());
      return;
    }
    final protocol = await widget.globalDb.getSetting(AppDb.syncProtocolKey);
    if (!mounted) {
      return;
    }
    if (protocol == null || protocol == AppDb.syncProtocolOff) {
      developer.log('hit, 未设置 App 密码且未配置同步直接进入');
      setState(() {
        _preparing = false;
        _entered = true;
      });
      widget.onUnlocked(widget.globalDb, null);
      return;
    }
    developer.log('hit, 本地无 App 密码先等远端锁标记, protocol: $protocol');
    await _syncMarkers();
    if (!mounted) {
      return;
    }
    final refreshed =
        PasswordLock.parse(await widget.globalDb.getSetting(AppDb.appLockKey));
    if (!mounted) {
      return;
    }
    if (refreshed != null && refreshed.active) {
      developer.log('hit, 远端下发了 App 密码展示锁屏');
      await _readyLocal();
      return;
    }
    developer.log('hit, 远端确认无 App 密码直接进入');
    setState(() {
      _preparing = false;
      _entered = true;
    });
    widget.onUnlocked(widget.globalDb, null);
  }

  Future<void> _syncMarkers() async {
    final engine = SyncEngine(widget.globalDb);
    final markers = engine.syncLockMarkers();
    unawaited(markers.then((_) {
      engine.dispose();
    }).catchError((Object err) {
      developer.log('fail, 锁标记后台拉取异常, err: $err');
      engine.dispose();
    }));
    try {
      await markers.timeout(LockGate.markerSyncBudget);
    } on TimeoutException {
      developer.log(
          'skip, 云端锁标记超预算走本地, budgetMs: ${LockGate.markerSyncBudget.inMilliseconds}');
    } catch (err) {
      developer.log('skip, 拉取远端锁标记失败回退本地, err: $err');
    }
  }

  Future<void> _reconcileMarkers() async {
    try {
      final beforeLock = await widget.globalDb.getSetting(AppDb.appLockKey);
      final beforePrivacy =
          await widget.globalDb.getSetting(AppDb.privacySpaceKey);
      await _syncMarkers();
      if (!mounted || _busy) {
        return;
      }
      final afterLock = await widget.globalDb.getSetting(AppDb.appLockKey);
      final afterPrivacy =
          await widget.globalDb.getSetting(AppDb.privacySpaceKey);
      if (!mounted) {
        return;
      }
      if (beforeLock == afterLock && beforePrivacy == afterPrivacy) {
        developer.log('skip, 后台锁标记无变化保持锁屏');
        return;
      }
      final lock = PasswordLock.parse(afterLock);
      if (lock == null || !lock.active) {
        if (widget.forcePassword || _controller.text.isNotEmpty) {
          developer.log('skip, 远端清除了 App 密码但强制密码或用户已输入不自动进入');
          return;
        }
        developer.log('hit, 远端已清除 App 密码直接进入');
        widget.onUnlocked(widget.globalDb, null);
        return;
      }
      final autoLocks = await _collectAutoLocks();
      if (!mounted) {
        return;
      }
      setState(() => _autoLocks = autoLocks);
      developer.log('done, 后台对齐远端锁标记已刷新候选锁');
    } catch (err) {
      developer.log('skip, 后台锁标记对齐失败保持本地锁屏, err: $err');
    }
  }

  Future<void> _readyLocal() async {
    if (!widget.forcePassword &&
        Biometrics.systemAppLockSupported &&
        await widget.globalDb.getSetting(AppDb.trustSystemLockKey) == '1') {
      await _enterTrustedSpace();
      return;
    }
    final bioEnabled =
        await widget.globalDb.getSetting(AppDb.lockBioKey) != '0';
    final bioReady = bioEnabled && await Biometrics.available();
    final targetState =
        bioReady ? await _bioTargetState() : BioBindState.unbound;
    final bio = bioReady && targetState == BioBindState.bound;
    final autoBio =
        !widget.forcePassword && bio && await Biometrics.hasEnrolledBiometrics();
    final cooling = await _rootAttempts.cooldownRemainingMs();
    final autoLocks = await _collectAutoLocks();
    if (!mounted) {
      return;
    }
    setState(() {
      _preparing = false;
      _autoLocks = autoLocks;
      _bioAvailable = bio;
      _bioExpired = bioReady && targetState == BioBindState.expired;
      if (cooling > 0) {
        _startCooldown(cooling);
      }
    });
    developer.log(
        'done, 锁屏就绪, bioAvailable: $bio, bioExpired: $_bioExpired, autoBio: $autoBio, cooldownMs: $cooling');
    if (autoBio) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _autoBioPrompt();
        }
      });
    }
  }

  Future<void> _autoBioPrompt() async {
    if (_busy || _preparing || _cooldownMs > 0) {
      return;
    }
    if (!AppFocus.inForeground) {
      developer.log('skip, 应用不在前台暂不自动弹生物识别, 等回到前台再弹');
      final wait = AppFocus.waitUntilForeground();
      _bioWait = wait;
      await wait.done;
      if (!mounted || _bioWait != wait) {
        return;
      }
      _bioWait = null;
      if (_busy || _cooldownMs > 0 || _controller.text.isNotEmpty) {
        developer.log('skip, 回到前台时已忙/冷却/用户已输入, 不再自动弹');
        return;
      }
    }
    developer.log('hit, 已录入生物识别自动弹出认证');
    await _bioUnlock();
  }

  Future<BioBindState> _bioTargetState() async {
    final remembered =
        await widget.globalDb.getSetting(AppDb.lockBioSpaceKey) ?? '';
    var db = widget.globalDb;
    if (remembered.isNotEmpty) {
      db = AppDb(AppDb.openExecutor(name: AppDb.spaceDbName(remembered)));
    }
    try {
      final lock = PasswordLock.parse(await db.getSetting(AppDb.appLockKey));
      if (lock == null || !lock.active) {
        developer.log('skip, 指纹目标空间无有效锁, spaceId: $remembered');
        return BioBindState.unbound;
      }
      return await BioBinding.stateOf(
          widget.globalDb, BioBinding.appKey(remembered), lock);
    } finally {
      if (db != widget.globalDb) {
        await db.close();
      }
    }
  }

  Future<List<PasswordLock>> _collectAutoLocks() async {
    final locks = <PasswordLock>[];
    final root =
        PasswordLock.parse(await widget.globalDb.getSetting(AppDb.appLockKey));
    if (root != null && root.active) {
      locks.add(root);
    }
    final ref = PrivacySpaceRef.parse(
        await widget.globalDb.getSetting(AppDb.privacySpaceKey));
    if (ref != null && ref.active) {
      locks.add(ref.lock);
    }
    developer.log('done, 自动解锁候选锁数: ${locks.length}');
    return locks;
  }

  void _autoSubmit(String value) {
    _autoTimer?.cancel();
    if (_busy || _preparing || _cooldownMs > 0 || value.isEmpty) {
      return;
    }
    final matched =
        _autoLocks.where((lock) => lock.len == value.length).toList();
    for (final lock in matched) {
      if (lock.verify(value)) {
        developer.log('hit, 静默校验通过自动提交, len: ${value.length}');
        _submit();
        return;
      }
    }
    if (matched.isNotEmpty) {
      developer.log('skip, 长度达标静默校验未通过, len: ${value.length}');
    }
    final rest =
        _autoLocks.where((lock) => lock.len != value.length).toList();
    if (rest.isEmpty) {
      return;
    }
    _autoTimer = Timer(silentVerifyDebounce, () => _autoFallback(value, rest));
  }

  Future<void> _autoFallback(
      String value, List<PasswordLock> locks) async {
    if (_busy || _preparing || _cooldownMs > 0 || value != _controller.text) {
      return;
    }
    for (final lock in locks) {
      final ok = await silentVerify(lock, value);
      if (!mounted ||
          _busy ||
          _cooldownMs > 0 ||
          value != _controller.text) {
        return;
      }
      if (ok) {
        developer.log('hit, 停笔兜底静默校验通过自动提交, len: ${value.length}');
        _submit();
        return;
      }
    }
    developer.log('skip, 停笔兜底静默校验未通过, len: ${value.length}');
  }

  Future<void> _backfillLen(
      AppDb db, AppDb? parent, PasswordLock lock, String password) async {
    final filled = PasswordLock(
        salt: lock.salt,
        hash: lock.hash,
        updateAt: db.clock(),
        len: password.length,
        bioAllowed: lock.bioAllowed);
    await db.setSetting(AppDb.appLockKey, filled.encode());
    if (parent != null) {
      final ref = PrivacySpaceRef.parse(
          await parent.getSetting(AppDb.privacySpaceKey));
      if (ref != null && ref.active) {
        await parent.setSetting(
            AppDb.privacySpaceKey,
            PrivacySpaceRef(
                    id: ref.id, lock: filled, createAt: ref.createAt)
                .encode());
      }
    }
    developer.log('done, 旧锁缺长度已补记, len: ${password.length}');
  }

  void _startCooldown(int ms) {
    _cooldownTimer?.cancel();
    setState(() {
      _cooldownMs = ms;
      _error = null;
    });
    _cooldownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      setState(() {
        _cooldownMs -= 1000;
        if (_cooldownMs <= 0) {
          _cooldownMs = 0;
          timer.cancel();
          _focus.requestFocus();
        }
      });
    });
  }

  Future<void> _submit() async {
    if (_busy || _cooldownMs > 0 || _preparing) {
      return;
    }
    final password = _controller.text;
    if (password.isEmpty) {
      setState(() => _error = '请输入密码');
      _focus.requestFocus();
      return;
    }
    final cooling = await _rootAttempts.cooldownRemainingMs();
    if (cooling > 0) {
      developer.log('skip, 冷却期内拒绝提交, cooldownMs: $cooling');
      if (mounted) {
        _startCooldown(cooling);
      }
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final opened = <AppDb>[];
    try {
      var db = widget.globalDb;
      String? spaceId;
      AppDb? parent;
      for (var depth = 0; depth < 16; depth++) {
        final lock =
            PasswordLock.parse(await db.getSetting(AppDb.appLockKey));
        final matched =
            lock != null && lock.active && lock.verify(password);
        if (lock == null || !lock.active || matched) {
          if (matched && lock.len == 0) {
            try {
              await _backfillLen(db, parent, lock, password);
            } catch (err) {
              developer.log('fail, 补记密码长度失败不阻塞解锁, err: $err');
            }
          }
          if (matched) {
            await BioBinding.bind(
                widget.globalDb, BioBinding.appKey(spaceId), lock);
          }
          developer.log(
              'done, 密码解锁成功, spaceId: ${spaceId ?? ''}, depth: $depth');
          await _enter(db, spaceId, opened);
          return;
        }
        final ref = PrivacySpaceRef.parse(
            await db.getSetting(AppDb.privacySpaceKey));
        if (ref == null || !ref.active) {
          break;
        }
        final child =
            AppDb(AppDb.openExecutor(name: AppDb.spaceDbName(ref.id)));
        opened.add(child);
        if (await child.getSetting(AppDb.appLockKey) == null) {
          final engine = SyncEngine(db);
          await engine.provisionPrivacySpace(ref);
          engine.dispose();
        }
        parent = db;
        db = child;
        spaceId = ref.id;
      }
      final cooldown = await _rootAttempts.fail();
      developer.log('skip, 整链密码均未命中记一次错误, cooldownMs: $cooldown');
      if (!mounted) {
        return;
      }
      setState(() {
        _busy = false;
        _error = cooldown > 0 ? null : '密码错误，请重试';
      });
      if (cooldown > 0) {
        _startCooldown(cooldown);
      } else {
        _controller.clear();
        _focus.requestFocus();
      }
    } catch (err) {
      developer.log('fail, 解锁流程异常, err: $err');
      if (mounted) {
        setState(() {
          _busy = false;
          _error = '解锁失败，请重试';
        });
      }
    } finally {
      for (final db in opened) {
        if (db != widget.globalDb) {
          await db.close();
        }
      }
    }
  }

  Future<void> _enter(
      AppDb db, String? spaceId, List<AppDb> opened) async {
    for (final other in opened) {
      if (other != db && other != widget.globalDb) {
        await other.close();
      }
    }
    opened.clear();
    await _rootAttempts.succeed();
    await widget.globalDb
        .setSetting(AppDb.lockBioSpaceKey, spaceId ?? '');
    if (!mounted) {
      return;
    }
    widget.onUnlocked(db, spaceId);
  }

  Future<void> _enterTrustedSpace() async {
    final remembered =
        await widget.globalDb.getSetting(AppDb.lockBioSpaceKey) ?? '';
    var db = widget.globalDb;
    String? spaceId;
    if (remembered.isNotEmpty) {
      final child =
          AppDb(AppDb.openExecutor(name: AppDb.spaceDbName(remembered)));
      final lock = PasswordLock.parse(await child.getSetting(AppDb.appLockKey));
      if (lock != null && lock.active) {
        db = child;
        spaceId = remembered;
      } else {
        developer.log(
            'skip, 托管解锁记忆空间已不存在回日常空间, spaceId: $remembered');
        await child.close();
      }
    }
    if (!mounted) {
      if (db != widget.globalDb) {
        await db.close();
      }
      return;
    }
    developer.log('hit, 系统应用锁托管启动解锁, spaceId: ${spaceId ?? ''}');
    await _enter(db, spaceId, []);
  }

  Future<void> _bioUnlock() async {
    if (_busy || _preparing) {
      return;
    }
    setState(() => _busy = true);
    final ok = await Biometrics.authenticate('解锁 onenote');
    if (!mounted) {
      return;
    }
    if (!ok) {
      setState(() {
        _busy = false;
        _error = '生物识别未通过，请输入密码';
      });
      _focus.requestFocus();
      return;
    }
    final spaceId =
        await widget.globalDb.getSetting(AppDb.lockBioSpaceKey) ?? '';
    final db = spaceId.isEmpty
        ? widget.globalDb
        : AppDb(AppDb.openExecutor(name: AppDb.spaceDbName(spaceId)));
    final lock = PasswordLock.parse(await db.getSetting(AppDb.appLockKey));
    if (lock == null || !lock.active) {
      developer.log(
          'skip, 生物识别指向的空间已不存在, spaceId: $spaceId');
      if (db != widget.globalDb) {
        await db.close();
      }
      if (mounted) {
        setState(() {
          _busy = false;
          _error = '上次解锁的空间已不存在，请输入密码';
        });
      }
      return;
    }
    final bindState = await BioBinding.stateOf(
        widget.globalDb, BioBinding.appKey(spaceId), lock);
    if (bindState != BioBindState.bound) {
      developer.log(
          'skip, 指纹绑定已失效要求先输密码, spaceId: $spaceId, bindState: $bindState');
      if (db != widget.globalDb) {
        await db.close();
      }
      if (mounted) {
        setState(() {
          _busy = false;
          _bioAvailable = false;
          _bioExpired = bindState == BioBindState.expired;
          _error = bindState == BioBindState.expired
              ? BioBinding.expiredHint
              : '指纹绑定已失效，请输入密码';
        });
      }
      return;
    }
    developer.log('done, 生物识别解锁成功, spaceId: $spaceId');
    await _enter(db, spaceId.isEmpty ? null : spaceId, []);
  }

  @override
  Widget build(BuildContext context) {
    final t = inkOf(context);
    if (_preparing) {
      return Scaffold(
        backgroundColor: t.paper,
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const BrandMark(),
              const SizedBox(height: spaceMd),
              const SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(height: spaceSm),
              Text(
                '正在打开…',
                style: Theme.of(context)
                    .textTheme
                    .bodySmall
                    ?.copyWith(color: t.inkMuted),
              ),
            ],
          ),
        ),
      );
    }
    if (_entered) {
      return const SizedBox.shrink();
    }
    final cooling = _cooldownMs > 0;
    return Scaffold(
      backgroundColor: t.paper,
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(spaceLg),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 360),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Icon(Icons.lock_outline, size: 48, color: t.accentText),
                const SizedBox(height: spaceMd),
                Text(
                  'onenote 已锁定',
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(height: spaceXs),
                Text(
                  _bioAvailable
                      ? '输入密码或用已绑定的指纹解锁'
                      : _bioExpired
                          ? BioBinding.expiredHint
                          : '输入密码解锁，输对一次后本机可用指纹',
                  textAlign: TextAlign.center,
                  style: Theme.of(context)
                      .textTheme
                      .bodySmall
                      ?.copyWith(color: t.inkMuted),
                ),
                const SizedBox(height: spaceLg),
                PasswordField(
                  controller: _controller,
                  focusNode: _focus,
                  label: '密码',
                  obscure: _obscure,
                  customMask: true,
                  autofocus: true,
                  onToggle: () => setState(() {
                    _obscure = !_obscure;
                    _controller.masked = _obscure;
                  }),
                  onChanged: _autoSubmit,
                  onSubmitted: (_) => _submit(),
                ),
                if (cooling) ...[
                  const SizedBox(height: spaceSm),
                  Text(
                    '错误次数过多，请 ${(_cooldownMs / 1000).ceil()} 秒后重试',
                    style: Theme.of(context)
                        .textTheme
                        .bodySmall
                        ?.copyWith(color: t.danger),
                  ),
                ] else if (_error != null) ...[
                  const SizedBox(height: spaceSm),
                  Text(_error!,
                      style: Theme.of(context)
                          .textTheme
                          .bodySmall
                          ?.copyWith(color: t.danger)),
                ],
                const SizedBox(height: spaceLg),
                FilledButton(
                  onPressed: _busy || cooling ? null : _submit,
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(0, 48),
                  ),
                  child: _busy
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child:
                              CircularProgressIndicator(strokeWidth: 2))
                      : const Text('解锁'),
                ),
                if (_bioAvailable) ...[
                  const SizedBox(height: spaceMd),
                  Semantics(
                    button: true,
                    label: '生物识别解锁',
                    child: IconButton(
                      onPressed: _busy ? null : _bioUnlock,
                      style: const ButtonStyle(
                        mouseCursor: WidgetStatePropertyAll(
                            SystemMouseCursors.click),
                      ),
                      iconSize: 32,
                      icon: Icon(Icons.fingerprint, color: t.accentText),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}