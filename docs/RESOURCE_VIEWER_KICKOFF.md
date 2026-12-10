# 会话资源查看器 · 开发会话首轮输入

把下面 `=== 复制这里开始 ===` 到 `=== 复制这里结束 ===` 之间的全文，作为新会话的**第一条消息**粘贴。
设计依据已在仓库里：`docs/RESOURCE_VIEWER_DESIGN.md` + `docs/mockups/resource_viewer.html`。

---

=== 复制这里开始 ===

实现「会话资源查看器」（浏览会话 sandbox 里产出的图片/视频/音频/文档/表格/演示/代码）。

设计已定稿，**不要重新设计**，照文档与原型实现：
- 设计说明：`docs/RESOURCE_VIEWER_DESIGN.md`（§4 分类与扫描规则、§5 入口、§6 布局、§7 交互、§11 P1–P7）
- UI 原型：`docs/mockups/resource_viewer.html`（画板①桌面三栏 / ②状态变体 / ③预览与全屏覆盖层 /
  ④断点降级 / ⑤移动端 / ⑥尺寸规格表）—— 尺寸、配色、分组方式一律以画板⑥的规格表为准
- 先读 `.memory/STATE.md` 与 `.memory/ARCHITECTURE.md`（跨层不变量 2「UI 不直接碰文件系统」、
  16/20/21 关于侧栏 Tab 与窄窗口边栏、26/27 关于附件与 sandbox 内不复制）

**P1–P7 已拍板，按此执行（不要再问）**
- P1 宿主：会话主区内**视图切换**（对话 ⇄ 资源），返回条复用 `TaskChatHeader` 的形态；
  不新增侧栏 Tab、不新增路由、不往侧栏顶行加按钮。移动端才 push 全屏页（同 `_MobileNotePage`）。
- P2 视频/音频：**不引入任何播放器依赖**，只给元数据卡 + 「用系统程序播放」（走 `openInEditor`）。
- P3 PDF：不内嵌渲染，同样只给元数据卡 + 外部打开。
- P4 数据来源：**只扫盘**。不写会话 XML、不进 `index.json`、不 bump `CatalogIndex.version`。
  因此一期**不做**「按轮次分组」，预览栏元数据只给磁盘 stat 能拿到的字段。
- P5 写操作：**一期一个写操作都不做** —— 查看器只读（不删除、不重命名、不移动、不新建目录）。
  预览栏与长按菜单只给：预览 / 引用到对话 / 复制路径 / 外部打开；
  要改文件让用户去系统文件管理器（入口已有「打开工作目录」）。**不要预留 delete() 接口**。
- P6 全局资源库：本期不做。
- P7 `attachments/`：默认**隐藏**，左导航「包含上传附件」开关放行。

**本轮范围：只做 V1 + V2**（V3 预览、V4 打通对话、V5 移动端留下一轮，别顺手做）
- V1 数据层
  - 新增 `lib/models/sandbox_file.dart`：`SandboxFile`（绝对路径 / 相对 sandbox 路径 / 名称 /
    `SandboxFileKind` / 大小 / mtime / 是否已失效）+ 纯函数 `classifySandboxFile(path)`、
    `sandboxFileMatchesQuery(f, q)`、`groupSandboxFiles(files, by)`。
    分类表严格按设计文档 §4.1 的 8 类（图片/视频/音频/文档/表格/演示/代码/其他），
    **不许在 widget 里现算分类**。
  - 新增 `lib/data/sandbox_repository.dart`：**只读**的 `scan(sandbox)` 递归扫描（+ V3 会用到的
    `readTextPreview`）。一期**不提供任何写接口**（无 delete / rename / move）。
    扫描纪律照 `ExternalDocRepository.scanDirectory`：只 `stat` 不读正文、`followLinks: false`、
    跳过 `.` 开头目录与 `__pycache__`/`node_modules`/`build`/`dist`、单个子目录读失败只跳过
    不让整次扫描失败、返回 `truncated` 标志；阈值 `kSandboxScanMaxDepth = 4` /
    `kSandboxScanMaxFiles = 2000`（故意比外部 md 扫描的 3/800 大，别写成「已对齐」）。
    默认排除 `attachments/`，由入参放行。sandbox 不存在/不可读要回**真实错误文案**，
    不能退化成「还没有产出文件」。
- V2 桌面浏览
  - 入口：`home_page.dart` 的 `_Header` **第一行标题右侧**加「资源 n」胶囊（`Key('chat-files-toggle')`），
    常驻，`n=0` 不带数字；`n` 读缓存计数，**绝不在 build 里扫盘**。
    第二入口：会话「更多操作」菜单加 `PopupMenuItem(value: 'files')`「产出文件」
    （与既有 `'open_dir'` 并列，`open_dir` 保留），在 `_onSessionMenu` 里接。
  - `_SessionChatPanelState` 加视图状态（`chat | files`），资源视图结构：
    返回条（`‹ 返回对话` + `Key('chat-view-back')`）+ 三栏（左导航 184 / 中浏览区 / 右预览 380）
    + **底部 `InputArea` 保留可用**；切会话时复位成 `chat`。
  - 中栏：工具条（搜索 / 分组▾ / 排序▾ / 网格⇄列表段控）+ 网格（`minmax(132,1fr)`，
    缩略区高 92）或列表（行 38 / 表头 28，表头可点排序）；
    按类型分组标题 + 计数，**计数必须与筛选结果恒等**。
  - 左导航：类型 9 行（含「全部」「其他」）带计数 + 目录段 + 「包含上传附件」开关；
    类型项复用 `TagFilterChip` 的选中语言（蓝底、无对钩）。
  - 断点：≥1200 三栏 / 1000–1199 左导航变顶部 chips + 预览 300 / 820–999 去预览栏（点条目进覆盖层）；
    阈值写成 `kFilesNavMinWidth` / `kFilesPreviewMinWidth` 常量，别在 build 里散落数字。
  - 状态全集要做全：初始骨架、空（无 sandbox / sandbox 空 / 筛选后为空，**三种文案不同**）、
    截断黄条、单卡片读失败降级、磁盘已删的失效卡片置灰。
  - 右预览栏：V2 只做「选中即显示元数据 + 动作条」骨架与**图片**预览（`InteractiveViewer`
    1–6 倍），其余类型渲染留到 V3；动作条只有 4 个（预览 / 引用到对话 / 复制路径 / 外部打开），
    **无删除项**；可收起成 40px 竖轨，状态存 `SharedPreferences: files_preview_collapsed`。
  - 主题：只用 `Theme.of(context).colorScheme` 的 `surface*` / `outlineVariant` / `primary`，
    **不新增硬编码色值**；深浅色都要能看。

**测试**
- 新增 `test/sandbox_file_test.dart`：分类表命中与大小写、扩展名缺失/多点、排序稳定性、
  搜索匹配（文件名 + 相对路径、大小写不敏感）、分组计数恒等。
- 新增 `test/sandbox_repository_test.dart`：深度/数量上限、跳过隐藏与符号链接、
  `attachments/` 默认排除与开关放行、目录不存在与不可读的错误文案、单个子目录失败不拖垮整次。
- 新增 `test/session_files_view_test.dart`：入口胶囊出现与计数、点入口进资源视图 + 返回条回对话、
  类型筛选生效且计数与条目一致、网格⇄列表切换、三个空态文案分别命中、点条目右栏出现元数据。
- widget 测试必须用 `test/helpers/test_theme.dart` 的 `testTheme()`；
  真实文件 IO 一律包在 `tester.runAsync` 里（`.memory/GOTCHAS.md` §14，否则用例挂死而不是假失败）。

**收尾（必须做）**
1. `flutter analyze --no-pub lib test` 与 `flutter test --no-pub test/sandbox_file_test.dart
   test/sandbox_repository_test.dart test/session_files_view_test.dart` 全绿；
   再全量 `flutter test --no-pub` 确认无回归。**不要自己跑 build/打包**，把命令写进回复让我自己跑。
2. `dart run tool/gen_memory_index.dart` 刷新 `.memory/MAP.yaml`。
3. 更新 `.memory/STATE.md`（新增一节：做了什么 / 改了哪些文件 / 怎么验证 / 下一步 / 遗留），
   并同步 `.memory/ARCHITECTURE.md`（若新增跨层不变量）与 `FEATURES.md` §7（一行功能表）。
4. **本轮不改版号、不提交、不打标签、不推送**（已确认：整个功能做完也不由我代提交；
   版号等 V1–V5 收尾时再一次性抬）。

约束：精炼输出、优先文本检查代码、非必要不测试；只动本功能相关文件，
不要顺手重构 `home_page.dart` 里无关的部分。有拿不准的取舍，按设计文档的默认取值走，
并在最后的「遗留问题」里列出等我确认。

=== 复制这里结束 ===

---

## 为什么把范围切成 V1+V2

一轮做完五期会让 `home_page.dart` 与预览渲染同时铺开，出问题难定位；V2 结束时你已经能在桌面上
点开资源视图、筛出文件、看到图片 —— 这是能判断「布局对不对」的最早节点。V3 再铺四类渲染，
V4 打通「引用到对话」，V5 收移动端。

## 已确认项（无需再问开发会话）

1. **P1–P7 全部按推荐值执行**，其中 **P5 已收紧为一期不做任何写操作**（查看器只读）——
   设计文档 §11、原型画板①⑤⑦、本提示词三处已同步，不存在「照原型又把删除加回来」的口子。
2. **不提交、不打标签、不推送、不改版号**（整个功能做完也不由开发会话代提交）。
3. 范围切法：V1+V2 一轮交付，V3（四类渲染）/ V4（引用到对话 + 每轮重扫）/ V5（移动端）后续。
   一期做完后若还要「删除」，需先定回收语义（对齐 `AppState._recycleSandbox` 的做法），
   属独立一轮改动。
