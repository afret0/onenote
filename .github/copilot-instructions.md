# onenote

个人多端 Markdown 笔记（Flutter：mac / Windows / Linux / Android / Web PWA），WebDAV + OSS 增量同步。参考 OneNote 的组织体验，不做自由画布。

## 先读哪份（改代码前必做）

细则按主题放在 `docs/rules/`，**不会自动加载**。动到下面任一范围，先读对应文件再改；跨主题就都读。排查 bug 先按现象关键词 `grep -rn 关键词 docs/rules`，很多症状已有定论。文件较长时，先用 `grep -n "^- " <文件> | cut -c1-90` 看目录。

| 改动范围 | 先读 |
|---|---|
| 同步引擎、段日志、冲突合并、退避、冷启动预算、附件 GC、备份、启动性能 | [sync.md](../docs/rules/sync.md) |
| 三级门禁、隐私空间、生物识别、内容加密、密钥托管、解密缓存 | [lock_crypto.md](../docs/rules/lock_crypto.md) |
| Markdown 渲染与选择、富文本、todo、自动保存、列宽、链接、代码块、新建即编辑 | [editor.md](../docs/rules/editor.md) |
| 图片/PDF/md 附件、拖宽、内联预览、触屏交互 | [attachment.md](../docs/rules/attachment.md) |
| Chrome 插件、本地桥接、系统框选截图 | [clip.md](../docs/rules/clip.md) |
| 三级搜索、命中高亮与跳转、查找替换、TOC、全局快捷键 | [search_nav.md](../docs/rules/search_nav.md) |
| 三栏布局、启动恢复、设置页、列表与菜单、排序、主题、字体、图标、窗口管理 | [ui_layout.md](../docs/rules/ui_layout.md) |
| CI、应用内更新、WebDAV 镜像、依赖钉版、Gradle/Android 构建坑、沙箱权限 | [build_release.md](../docs/rules/build_release.md) |
| drift 列名与迁移、数据位置、widget 测试坑、一次性脚本、已移除的博客功能 | [data_test.md](../docs/rules/data_test.md) |
| 临时索引提交、隔离 worktree、防回退他人提交 | [multi_session.md](../docs/rules/multi_session.md) |
| 各源文件职责速查 | [code_map.md](../docs/rules/code_map.md) |

本文件只放命令、用户拍板的口径和高频红线；数值是现行值，与 `docs/rules` 里的旧版本冲突时以本文件和代码为准。

维护：新的细节、根因和回归测试写进对应的 `docs/rules` 文件；只有现行口径或红线变了才改本文件，并保持在 1.5 万字符以内。口径被推翻时，两处同步更新。

## 提交与 push（项目级常设授权，2026-11-25 用户明确）

- **每次任务完成（验证通过后）自动 `git commit` + `git push origin main`，不再逐次询问**。本授权仅覆盖本仓库，优先于全局「commit 逐次确认」规则；不写进全局白名单。
- 只提交本轮任务范围内的改动（显式列路径或确认 status 后 add），不扫入用户无关的本地文件；instructions 改动随当轮提交一并入库。
- **每轮任务结束都必须构建+拷包+重启（2026-11-25 用户明确，最高优先）**：原话「每次任务结束都应该给我构建重启」。此条**否决**任何并行会话「本轮你跳过构建、由我统一出包」的协调——agent 之间不得互相让渡出包职责。撞车防护改用隔离：构建前 `pgrep -f 'flutter_tools.snapshot build|xcodebuild'` 看有无活跃构建及其 cwd（`lsof -d cwd`），若主仓 build 目录正被占用则改在临时 worktree 出包；拷包/重启动作本身幂等，后到者覆盖即可。**每轮拷包必须含 Android apk**（2026-11-26 用户追加强调）：`flutter build apk --release --target-platform android-arm64` 产物拷成 `~/Downloads/onenote_<X.Y.Z>.apk`，拷前 `rm -f ~/Downloads/onenote*.apk` 清掉旧版本 apk；不得只出 mac 不出 apk（细则见「交付构建与运行」）。并行会话会互相覆盖包（真实教训：本轮出包后并行会话以不含本轮改动的基线出包重启，用户看到旧色）；交付后用 `ps -p <pid> -o comm=` 核对运行进程 bundle 路径是本轮包，被覆盖就从当前 HEAD（含双方提交）重出。版本号取当前 pubspec patch+1，若工作区 pubspec 已被他会话改脏，只提交版本号那一行（patch 重放）不扫入其 dependency_overrides。
- commit message：中文短句描述本轮改动，带 `Co-authored-by: Copilot <223556219+Copilot@users.noreply.github.com>` trailer。
- 验证失败（analyze/test/build 红）不提交；push 失败（远程分叉需 rebase、鉴权、hooks）停下报告，不 force push、不 amend 既有提交。
- 多会话并行时不覆盖共享工作树（禁 stash / reset / checkout），index 也可能是别人的陈旧快照；同文件混有他人改动，按 [multi_session.md](../docs/rules/multi_session.md) 的临时索引配方提交。

## 交付构建与运行（项目级常设规矩，2026-11-25 用户明确）

- **版本号自动递增（2026-11-25 用户拍板）**：每次交付构建前把 `pubspec.yaml` 的 `version: X.Y.Z+N` **patch（Z）+1**（1.0.0 → 1.0.1 → 1.0.2 这种），`+N` build 号保持不变。macOS 的 `CFBundleShortVersionString`/`CFBundleVersion` 经 `FLUTTER_BUILD_NAME`/`FLUTTER_BUILD_NUMBER` 自动取自 pubspec，改 pubspec 即生效。版本号改动随当轮提交入库。
- **app 直接装进「应用程序」（2026-11-26 用户拍板，取代 .app 拷 Downloads 的旧规矩）**：`flutter build macos --release` 后把 `build/macos/Build/Products/Release/onenote.app` **整包覆盖成 `/Applications/onenote.app`**（固定名不带版本号——这是用户已安装的入口，Dock/Spotlight 保持稳定；版本看 Info.plist）。**删旧只留最新**：拷前 `rm -rf /Applications/onenote*.app` 再 `cp -R`；**Downloads 不再放 .app**（历史遗留 `~/Downloads/onenote*.app` 顺手清掉）。bundle 可执行名仍是 `onenote`，`pgrep -x onenote` 不受影响。dmg/apk 仍带版本号放 Downloads。
- **dmg + apk 一并出包（2026-11-26 用户拍板：dmg+apk 放 Downloads；.app 改装 /Applications 承担重启，见上条）**：每轮交付在已安装的 .app 之外还要产出 macOS dmg 与 Android apk，命名带版本号 `~/Downloads/onenote_<X.Y.Z>.dmg` / `~/Downloads/onenote_<X.Y.Z>.apk`，拷前 `rm -rf ~/Downloads/onenote*.dmg ~/Downloads/onenote*.apk` 删旧只留最新。dmg 用系统自带 hdiutil（不引入 create-dmg）：staging 目录放 `onenote.app` + `Applications` 符号链接，`hdiutil create -volname onenote -srcfolder <staging> -ov -format UDZO <dmg>`；apk 用 `flutter build apk --release --target-platform android-arm64`（与 CI 同参数，产物 `build/app/outputs/flutter-apk/app-release.apk`，走本机正式签名 keystore，见「检查更新与应用内安装」条），cp 时重命名带版本号。
- **直接 kill 旧运行实例并把新包运行起来，不必询问**：`pgrep -x onenote` 拿 PID 逐个 `kill <PID>`（禁 pkill/killall），`open /Applications/onenote.app`，再 pgrep 确认新进程在跑。
- 构建失败不递增版本号、不拷不跑，先报告失败原因。
- **日常发版走本地构建（2027-01-02 用户拍板，取代 push 触发 CI）**：验证绿后 `tool/build_release.sh <X.Y.Z>` 本机构建 mac dmg/apk/web zip 并直传 WebDAV 镜像（updater 镜像优先，镜像只保留最近 2 个版本）→ 后台异步 `tool/publish_github.sh` 发 GitHub release（保留最近 10 个，不阻塞收尾；2027-01-02 用户拍板「本地打包传 webdav 再异步传 github release」）。CI 只剩 workflow_dispatch 应急（Windows 包只能 CI 出，日常暂停）。本机正式签名 keystore 在 `~/.config/onenote-release/`（key.properties 绝对路径引用），脚本硬校验证书 bdcb…51464。细则见 build_release.md 首条。
- 后台构建必须 `mode: async, detach: true`，否则用户发新消息时会被连带杀掉。
- Android 卡住时先查 Gradle 守护进程和镜像，见 [build_release.md](../docs/rules/build_release.md)。`file_picker` 固定为内置 7.0.2，不升到 8 以上；`local_auth_android` 固定 2.3.0。

## 已确认的设计决策（用户拍板，不得擅改）

### 笔记与编辑

- 层级两级：笔记本 → 笔记；**非空笔记本禁止删除**（回收站里的笔记也算非空）。
- Markdown 笔记默认渲染，点「编辑」进源码；富文本笔记打开即可编辑。两种格式**统一存 Markdown**，缺省格式只影响新建。
- 新建笔记立即进编辑，焦点落标题。点击标题可行内编辑。
- 自动保存：800ms 防抖，5 秒兜底；10 分钟内的改动并入同一版本，内容不变不记版本，恢复历史版本总是另记一版。
- 源码里单个换行就算新段落，只改渲染，不改存储。
- 链接是纯文本：Cmd/Ctrl+点击才打开，按住修饰键才显示小手；**光标变化绝不触发重解析**，否则会丢选区。
- 代码块长行软换行，右上角有复制按钮；跨段复制必须保留换行。
- 版本历史仅存本地（省同步流量），保留 90 天；回收站软删除保留 90 天。两者天数可在设置页改（settings 表 `versionRetentionDays` / `trashRetentionDays`，缺省 90）。清理在启动 + 轮询时顺带跑（`AppDb.purgeExpired`）。

### 布局与外观

- **可读性优先（项目规矩，2026-11-25 用户明确：这是笔记本应用）**：行高 ≥1.7，正文对比度 ≥4.5:1（文字用 `accentText` 变体）；正文缺省 18px，可调下限以「字体与字号」条目（用户拍板）为准；任何视觉改动不得牺牲可读性。
- **UI 和谐常设规矩（2026-11-25 用户明确）**：任何触碰视觉/交互的改动先调用 `ui-ux-pro-max` skill 参考，再逐项自检：图标与文字光学对齐（对照首行行盒中心，不靠 glyph baseline 碰运气）、热区覆盖整个列表符号槽×行高且不小于视觉尺寸（不侵占正文可选中区域；OverflowBox 溢出不参与父级 hit-test，别用它扩热区）、可点元素 hover 小手 + hover/press 反馈（只改颜色/透明度，不抖布局）、双主题对比度达标。
- **图标按钮无中文 hover 提示（2026-11-25 顶栏精简轮定稿）**：顶栏/正文图标按钮纯图标、不带 Tooltip（列表末尾新建按钮的 Tooltip「新建笔记」是唯一例外）；无障碍名字走 `Semantics(button/label)`，不产生 hover 浮字；widget 测试定位图标按钮用 `find.byIcon`，不用 `find.byTooltip`。
- ≥900 为三栏，其余为窄屏。宽屏自动打开上次的笔记，窄屏使用中先看列表；启动恢复上次页面。
- 默认深色，底色用中性黑 `#111113`，不带紫调；品牌紫和笔记本主题色只做信号，不大面积铺色。
- 界面字体默认 MiSans（字体文件不得改造或子集化），全局字号 85%~140%，正文 14~24px 默认 18。
- 正文列宽默认 684，富文本 760，可拖动调整（320~2000，只存本机）。
- 笔记卡只显示标题；操作走右键/长按菜单，不加「...」按钮。手动排序只改 `sortKey`，不动 `updateAt`。
- 背景图案默认随机，每次启动重抽；用户选定的固定主题跨重启保留。

### 搜索

- 三级：全局、单本（右键菜单）、本篇。全不选等于搜全部；回收站不进结果。
- Cmd/Ctrl+F 搜索（焦点在正文时搜本篇），Cmd/Ctrl+, 打开设置，Cmd/Ctrl+R 仅在编辑态弹查找替换。

### 附件与剪藏

- 附件本地按 sha256 去重，单文件 ≤20MB；PDF 和 md 预览默认收起，右键展开。
- 剪藏默认关闭，走本机 127.0.0.1 桥接（默认端口 41190）；截图在应用侧系统框选，剪藏笔记第一行放原网页 URL。

### 同步

- WebDAV 与 OSS 双协议，段日志纯增量：每台设备只写自己的目录，不做全量对账。
- **写操作本地优先**，不等同步；进编辑与启动都零等待立即进（旧「最多等 3 秒」已废：进编辑 1.0.181 改零等待，启动锁标记 3s 预等待 1.0.188 移除——本地无锁直进，远端密码由启动同步采纳后回锁）。
- 冲突用结构化面板逐块裁决，正文永不插入 `<<<<<<<` 标记。
- 远端缺失或为空时绝不清本地（远端丢失保护默认开）；从远端重建只能由用户在设置页手动触发。

### 密码与加密

- 加密：AES-256-GCM + Argon2id，每笔记本独立密钥；生物识别只解锁本地托管密钥，密码是恢复根；Linux 无生物识别回退密码。
- 上锁的笔记本/笔记正文在本地和云端都是密文，标题保持明文可搜索。连错 5 次冷却 1 分钟。
- 每把锁单独决定是否允许指纹，默认关；必须在本机输对过一次密码，且满 3 天要重输一次。
- 隐私空间是独立子库；启动恒锁定，退后台和失焦锁定默认都开。

## 高频红线

### 数据与同步

- DB schema 现为 v11。加列一律走 `_addColumnIfAbsent`（幂等），否则迁移中断后启动无窗口；SQL 列名是 snake_case。
- 任何同步可见的变更都要更新 `syncModifiedAt`，包括排序、回收站和重新加密。
- 未配置远端时 `requestSync` 不碰数据库，直接返回。
- await 之后写编辑器控制器前，要再查一次编辑态和加载序号，否则会冲掉用户正在输入的内容。
- 密钥不能用 `lock.hash`（它会随同步公开）；无密钥时改标题必须保留密文。
- 附件先落盘、后写引用，GC 有 10 分钟宽限期，不能去掉。

### 界面与性能

- ≥32KB 的加解密、哈希、diff、解析放进 isolate，不阻塞界面。
- 正文上方条件插入组件会让整个正文重建并丢焦点，要固定占位。
- 高亮只在 `_finalizeWidget` 记录命中；段落 GlobalKey 按序号复用。
- 附件宽度变化走继承 scope，给 builder 加参数不会触发重建。
- appflowy 编辑器必须拿到有界高度，外面不套 `SingleChildScrollView`。
- 带按钮的 SnackBar 要显式 `persist: false`，否则不会自动消失。
- 系统认证框会让窗口失焦，失焦自锁必须放行进行中的认证。
- **别对本仓既有文件跑 `dart format`（2026-11-25 真实教训）**：本机 Dart SDK 是 3.7+ tall style，一跑就把整份旧风格文件重排成几百行无关 diff（曾被迫回滚重做）；新代码手写跟随周围旧风格（短换行、不强制尾逗号），验证只跑 `flutter analyze`。

### 依赖与测试

- **flutter analyze 不查 third_party/**（analysis_options 排除），vendored builder.dart 的编译错误只有测试编译才暴露——改 vendored 包后必须跑一遍任意 widget test 验证，光 analyze 绿不算数。
- **本机 pub.dev 直连超时**：每次 bash 装包/解析都要 `export PUB_HOSTED_URL=https://pub.flutter-io.cn`（shell profile 没持久化，bash 工具每条命令新进程不保留 env）。**pubspec.lock 以 pub.flutter-io.cn 镜像源入库**（2026-12-09 拍板）：无该 env 的 shell 跑 pub get 会因源不匹配整表重解析到 pub.dev 最新，关键版本钉必须进 pubspec overrides；带 env 跑 analyze/test/build 的隐式 pub get 保持 lock 不脏，lock 出现纯 url 回 pub.dev 的 diff 时 `git restore pubspec.lock`。
- testWidgets 里直接 await 真实 IO 会永久挂起，要放进 `tester.runAsync`；测三栏先把画布设成 1400×900。
- 平台覆写必须在测试体结束前还原；定位图标按钮用 `find.byIcon`。

## 未实现（下一阶段，动工前先与用户确认边界值）

Web 端附件（web 上 attachment store 为 null）。
