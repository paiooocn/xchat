# XChat 架构速览（索引层）

> 本文只写**结构与不变量**。设计动机见 `DESIGN.md`，功能清单见 `FEATURES.md`。
> 文件级事实见 `MAP.yaml`，职责与风险见 `ANNOTATIONS.yaml`。

## 1. 分层与依赖方向

```
  ui.pages / ui.widgets / ui.theme        Flutter 界面
          │
  state   AppState · ApprovalCenter        全局状态 / 跨会话审批队列
          │
  session SessionController · SessionOps    单会话运行时（多会话并行）
          │
  agent   AgentEngine                       ReAct 主循环
          │                    │
  llm     OutboundAdapter · LlmFactory      出站适配 / provider 工厂
          │                    │
  agent.tools  BuiltinTools · PathGuard · WebView     pkg.llm_api（vendor LLM 客户端）
          │
  data    Session/Template/Config/Project/IndexRepository
          │
  data.xml  SessionXml · TemplateXml · ProjectXml · XmlOut
          │
  models  会话/消息/配置/provider/模板/项目（纯数据，无 Flutter 依赖）
          │
  core    AppPaths · app_version · json_utils · python_runtime
```

依赖方向自上而下。**唯一的反向引用**：`core` 的两个文件用了模型类型
（`python_runtime.dart`→`ProxyConfig`、`window_prefs.dart`→`AppConfig`），
`models` 侧也有文件用到 `core` 的 JSON 工具 —— 这是底层良性环，不要再往上扩散。

## 2. 启动流程（`lib/main.dart`）

```
ensureInitialized
  → AppPaths.requestSharedAccess()   Android 申请共享存储权限
  → AppPaths.init()                  解析数据根目录（失败必须降级，不能抛）
  → 构造 IndexRepository + 4 个 Repository + AppState
  → state.load()                     读 config.json + index.json（try/catch 兜底）
  → 桌面端：恢复窗口尺寸（先 best-effort，首帧后再幂等重放一次）
  → runApp(Provider<AppState> → XChatApp)
```

**不变量**：`runApp` 之前任何异常都必须被吞掉并降级 —— 数据根目录坏了也要让用户进设置页换目录。

## 3. 一次 turn 的数据流

```
UI 发消息
  → SessionController.send()
  → AgentEngine.run(userText, attachments)
      ├ 写入 user 消息（附件落进 <sandbox>/attachments/）并持久化
      ├ BuiltinTools.build(...) → ToolRegistry（按会话开关裁剪工具）
      ├ createProvider(...)     → llm_api provider
      └ while 循环：
          ├ 出站：OutboundAdapter 把 Session.messages → llm_api ChatMessage
          │        （思考回发 + tool 协议修复）
          ├ 流式：ChatEvent → AgentEvent → UI（思考块/文本/工具调用块）
          ├ 工具调用 → 执行 → 结果回写为 tool 消息 → 下一轮
          └ 预算检查：累计轮次 ≥ toolCallsLimit → 追加一条续判 user 消息
  → 落盘：SessionRepository → XML（原子写）
  → 索引：IndexRepository 增量更新 index.json
```

## 4. 落盘布局

```
<root>/
  config.json                 全局配置
  sessions/<uuid>.xml         会话（根元素 chat，sandbox 属性记录工作目录）
  templates/                  会话模板
  notes/<id>.md               Markdown 笔记（front-matter + 正文）
  scripts/<id>.json           页面提取脚本
  projects/                   项目文件与工作目录
  logs/
  sandboxs/                   每会话工作目录
```

数据根目录：桌面 `~/Documents/XChat`；Android `/sdcard/com.yimo.xchat/data`（需共享存储权限）。

## 5. 跨层不变量（改代码前先确认自己没破坏）

1. **序列化只在 `data.xml`**：`models` 里不得出现任何 XML/JSON 拼装逻辑。
2. **UI 不直接碰文件系统**：一律经 `data` 层的 repository。
3. **全局状态只有一个**：`AppState`（`ChangeNotifier`），会话级状态在 `SessionController`。
4. **工具路径必须过 `PathGuard`**：`resolve` 拦 `..`，涉及真实读写用 `resolveReal` 追符号链接。
5. **出站消息必须满足 tool 协议**：`assistant.tool_calls` 后恰好一条对应 `tool` 消息。
6. **思考内容必须回发**：`reasoning_content` 与 `<think>` 两种形态都要发给模型。
7. **`index.json` 是缓存，磁盘是事实**：加载时校验，不一致就透明重建。
8. **controller 生命周期长于面板**：切换会话不 dispose，否则并行会话会被打断。
9. **用量口径固定**：单次写 assistant，累计写 system（含 context）。
10. **新字段必须能读旧文件**：会话 XML 是长期存档，格式只能加不能改语义。
11. **`task_id` 是显示维度，不是上下文维度**：任务式会话（`kind="task"`）里消息带
    `task_id`，但出站历史永远是整个会话（`buildChatMessages(session)`，方案 B）；
    `SessionOps.*OnlyTaskId` 只用于编辑/删除/滚动定位这类「改数据」的路径，
    而删改必须限定在同一任务的范围内（否则会误删别的任务的对话）。
12. **一手消息一手 taskId**：一次 turn 产生的 user/assistant/tool 消息由
    `AgentEngine` 统一打标（构造参数 `taskId`），别在别处补。
13. **项目归档是级联的**：归档/恢复项目会连带归档/恢复它名下**全部**会话
    （`AppState.setProjectArchived` → `_setSessionsArchivedOfProject`）。
    侧栏只列活动项目，所以「不级联」会让项目的会话在侧栏与归档页都看不到。
    **`projectId` 非空不代表一定有分组**：项目条目缺失（XML 被删 / 未同步 / 项目已归档）
    时，会话按「全局会话」渲染，只换图标（`buildOrphanProjectSessions`）—— 不许让
    任何会话既不进全局、也落不进分组（那等于从 UI 消失）。
14. **删除项目连带删除会话**：`AppState.deleteProject` 删项目时**同时删掉它的
    全部会话**（XML + 索引 + 内存态），不再把会话「脱离项目」留下。调用方必须
    先做二次确认（`confirmDeleteProject`）。项目的工作目录不删，只重命名为
    `_rec_<原名>` 回收（`AppState._recycleSandbox`）。
15. **应用显示名只有一个来源**：`lib/core/app_brand.dart` 的 `kAppBrandName`
    （`String.fromEnvironment('APP_BRAND_NAME')`，默认 `XChat`）。界面文案读它；
    改名版靠**构建期**注入（`--dart-define=APP_BRAND_NAME=SixChat`），
    源码里不再出现硬编码的 "XChat"。**只改显示名**：applicationId / 包名 /
    数据目录一律不变（改名版与正式版是同一个应用）。原生侧（Android 启动器
    label、桌面窗口标题）不读 Dart 常量，各平台有各自的注入通道
    （Gradle `resValue` / CMake 编译宏），三处必须同值。
16. **笔记是左栏 Tab，不是独立路由**：笔记页是 `HomePage` 左栏「会话 | 笔记」的
    另一个 Tab，主区随 Tab 切换；**不新增路由**。笔记列表挂在 `AppState`
    （`notes` / `archivedNotes`，只存摘要，正文按需读取）。
17. **笔记用 Markdown 文件，不是 XML**：一篇笔记 = `<root>/notes/<id>.md`
    （front-matter + 正文），front-matter 的拼装/拆解只写在
    `lib/data/xml/note_md.dart`；正文**逐字保留**（写回时只重写 front-matter 块），
    未知 front-matter key 原样保留（不丢用户/外部工具写的数据）。
    **收纳箱是虚拟分组**：front-matter 多一个白名单 key `folder`（非空才写，
    旧文件字节不变），磁盘上永远只有 `notes/<id>.md` —— 不许为箱子建目录、
    不许把 `folder` 带进同步/备份语义。列表分区（置顶 / 各收纳箱 / 笔记 / 归档）
    由 `NoteList` 按 `folder` 现算，一篇笔记只出现一次（箱内笔记不再进「笔记」段）；
    折叠状态存 `SharedPreferences: notes_folders_collapsed`。
    自动保存间隔是全局配置 `AppConfig.noteAutoSaveSeconds`（默认 10 秒），
    内部笔记与外部 md 写回共用同一个计时器。
18. **AI 写回必过 diff**：任何 AI 对笔记正文的修改都要先进 diff 预览（接受/拒绝），
    接受后**先进编辑器缓冲**（可 Ctrl+Z），再走自动保存落盘 —— 不存在静默覆盖。
19. **笔记中间栏只有一套布局**：固定「上预览 / 下编辑」，没有「编辑/分屏/预览」
    模式切换；唯一的可调量是下区高度（三档 40/20/0，分隔条拖动吸附，**全局**
    存 `SharedPreferences`，不做 per-note 覆盖）。预览**必须**走
    `markdownView()`，不要另写渲染器。
20. **移动端只有底部 Tab 一个工作区入口**：窄屏（`< 820`）由 `HomePage` 的
    `bottomNavigationBar`（`首页｜会话｜笔记`）切换工作区，默认落「首页」；
    `_Sidebar(compact: true)` **不再渲染内部分段 Tab**（不做双入口）。「首页」
    复用桌面 `_WelcomeView`（快捷配置 + 输入栏 + 专长 badge），发送 / 向导建会话后
    压栈进 `_MobileChatPage`；侧栏顶行「⌂ 回到首页」经 `_goHome` 置 `_showHome`。
    笔记内部是栈：列表 → `_MobileNotePage`（`NotesPanel(mobile: true)`）→ AI 底部
    抽屉；`NotesPanel.mobile` 时**不渲染右侧 AI 边栏**，AI 走 `showModalBottomSheet`。
21. **窄窗口 AI 边栏强制竖轨**：窗口宽度 `< kNoteAiAutoCollapseWidth`（1080）时
    `NotesPanel` 传 `collapsed: true, locked: true`，展开按钮置灰 —— 避免
    侧栏 + 主区 + 320px AI 边栏在 820–1080 区间放不下。
22. **外部 md 文件只读、不写头、不进索引**：用户磁盘上的 `.md` 由
    `lib/data/external_doc_repository.dart` 读写 —— **不写 front-matter**、不进
    `index.json`，正文逐字读写（BOM / CRLF 按字节判断并原样还原）。默认**只读**，
    必须在 UI 上「开启编辑」（每文件每会话确认一次）后才允许写回原文件；
    保存前比对 mtime。`<root>/notes/` 内的文件一律按内部笔记打开
    （`AppState.internalNoteIdForPath`），避免同一文件两个真相。
23. **长连接在移动端要「保活 + 可续」**：一次 turn 全程是一个进程内 SSE 连接
    （`llm` → `IoHttpTransport`）。移动端后台会被冻结/回收，所以
    ① `AgentEngine.run` 用 `lib/core/keep_alive.dart`（Android 前台服务
    `TurnKeepAliveService`）护住进程，桌面/iOS 是 no-op；
    ② 流中断时 `AgentEngine` 把已生成内容写成 `incomplete="true"` 的 assistant 消息
    再报错（工具调用一律丢弃，否则破坏不变量 5），UI 据此显示「已中断」；
    ③ 空闲看门狗（`idleTimeout`）按**前台时间**计时（`lib/core/app_activity.dart`
    实现 `llm.ActivityClock`），后台挂起的时间不得计入，否则一回到前台就误报
    「stream stalled」。
24. **系统栏内边距只在 `XChatApp.builder` 预留一次**：Android（15+ edge-to-edge）
    会画到状态栏/导航栏底下。`lib/app.dart` 的 `builder` 用 `MediaQuery.padding`
    的 top/bottom 包一层 `Padding` + `MediaQuery.removePadding`，子页面因此
    **不需要**自己再躲状态栏；新增整屏页面时不要改回 `viewPadding`，也不要再加
    `Scaffold` 级别的手工偏移（会与这层叠加）。
25. **任务标注是消息上的数据，不是出站时算出来的**：任务式会话每条 user 消息的
    `【任务：…】` 落盘在 `SessionMessage.premark`（`<user><premark>`），文本的
    唯一出处是 `TaskItem.premark`，写入点只有 `AgentEngine.run` 与
    `SessionController.seedTaskMessage`（+ 续判的合成 user 消息）。**写入即冻结**
    ——任务改名不回改历史标注。展示层（`message_bubble`、编辑框、复制）**只读
    `content`**，不许把 premark 混进 UI。
    **标注跟着归属走**：删消息 / 删任务项（`Session.removeTask` 连带删其全部消息）
    时 `<premark>` 随消息一起从 XML 消失；出站层的 `premarkOf` 还做一次归属校验
    ——任务项不存在或 `task_id` 为空 → 一律不发标注（含已落盘的 premark）。
    旧存档没有该字段时回退按任务项当前标题派生，**只读、不迁移、不回写**文件。
26. **附件分三类，出站方式由 `AttachmentKind` 决定**：`image` → base64
    `image_url` part（受 `AppConfig.maxAttachmentBytes` 限制）；`text` → 原文内联成
    `<file name="…">…</file>` 的 `TextPart`（受 `kMaxTextAttachmentChars` 截断），
    **因此不需要会话开任何工具**；`file` → **不内联**，只发一条说明 + 沙箱相对路径，
    由 `read_file`/`shell` 去读（受 `AppConfig.maxFileAttachmentBytes` 限制）。
    体积上限按 kind 分成两个独立设置（图片走 base64 是传输上限，其他文件只落盘是
    磁盘上限）。分类只在 `lib/data/attachment_intake.dart` 一处做（拖拽与「附件」
    按钮共用），**不按类型拒绝文件**，只在超限/目录/读不了时拒绝；新增类型别在 UI 里
    另写分支。`docx/xlsx/pptx` 由 `lib/data/office_text.dart` 抽成文本，再按 `text`
    处理（落盘成 `.txt`，展示名仍是原文件名）。
27. **已在 sandbox 内的附件不再复制**：`AgentEngine._storeAttachments` 对
    `p.isWithin(session.sandbox, path)` 的文件**原地引用**（存绝对路径），其余才复制进
    `<sandbox>/attachments/`。判断必须用 `p.canonicalize` 归一化后的路径，别用
    `startsWith`（`/a/sbx2` 会被 `/a/sbx` 误判）。

28. **局域网同步是「单向连接 + host 任务队列」，只搬 XML**：`lib/sync/sync_service.dart`
    的 `SyncService` 里 **host（显示配对码的一端）只监听、从不主动建连**，它需要的远端
    数据全部挂成任务（`_tasks` + `_pending` 的 `Completer`），由 **guest（扫码端）轮询
    `/poll` 取任务、本地执行、`/result` 回传**。原因：配对握手只证明 guest→host 可达，
    反方向在真机上经常被 ROM 防火墙/失效端口挡掉 —— 别把链路改回「两端互相拨号」。
    业务动作只有 `manifest` / `export` / `import` 三种，统一在 `_execute`，两侧共用。
    传输单位是 `data/xml` 产出的原始 XML；**清单与导入的规则只在
    `lib/data/sync_repository.dart` 一处**：只列活动桶（归档不可见）、`isArchived` 的
    导入时再拒一次、新到的 `sandbox` 一律换成本机目录（项目 → 本机项目目录，会话 →
    所属项目/`sandboxs/<id>`）并替换系统提示词里的旧路径。冲突只看 `updated_at`
    （新的赢、相等跳过），所以往返跑不会乒乓。导入后必须走
    `AppState.refreshAfterSync`（先丢 `_sessionCache` 再重载）。

29. **消息时间戳是消息上的存档数据，展示层不推导**：`SessionMessage.sentAt` /
   `receivedAt`（XML 属性 `sent_at` / `received_at`，**只在有值时写**，旧会话文件
   与普通消息字节不变；旧档读出 `null`）。写入点只有一处集合：`AgentEngine.run`
   （首条 user / assistant / 预算续判合成 user / 中断抢救的部分 assistant）、
   `SessionController.seedTaskMessage`、压缩会话的 user/assistant、向导读取消息；
   `Session._copyMessage` / `_messagesToFirstUser` 必须复制。展示在 `MessageBubble`：
   user 卡「发送 yyyy-MM-dd HH:mm」，assistant 卡「接收 … · 本轮耗时 …」——耗时 =
   `receivedAt` − 本轮起始 user 的 `sentAt`，由 `_SessionChatPanelState._turnUserAt`
   从 assistant 往前找最近一条 user；**找不到 / 旧档就只显示时间不显示耗时**，别用
   `DateTime.now()` 兜底（旧会话一打开就会多出假时间）。
30. **侧栏会话列表的搜索 / 筛选是纯函数**（`lib/models/sidebar_filter.dart`）：
   `文本`=搜项目（名称/说明）、`$文本`=搜全局会话（标题）、`#文本`=搜标签；
   标签 chips 与 `#标签` **同时作用于项目与会话**（项目标签是 `Project.tags`，
   与会话同一套筛选）。会话一律按**生效标签**匹配（`effectiveSessionTags` =
   自身标签 + 所属项目标签，查表由 `projectTagIndex(projects)` 一次构建）：
   归属项目的会话**继承项目标签**参与筛选，但**继承只在这一层** ——
   `session.tags` / 落盘的 `<tags>` / 会话行的 badge 都仍是自身标签，别把继承
   结果回写会话。匹配逻辑别在 widget 里现算，新增模式去 model 里加并配单测。
   侧栏两个 Tab 的标签 chips 共用 `lib/ui/widgets/tag_filter_chip.dart` 的
   `TagFilterChip`（选中 = 蓝底白字、**无对钩**）；会话搜索框与笔记搜索框同款式
   （filled + 无边框），语法说明不在 hintText 而在搜索框右侧「?」按钮的弹框里。
   「更多」菜单里**不再有**外部 md 入口（外部区只在笔记列表上方）。
31. **模板系统提示词的有效值在保存时解析，专长组合只认 sort**：`SessionTemplate.promptMode`
   为 `text` 时 `systemPrompt` = 手动文本；为 `expertise` 时由
   `composeExpertisePrompt(expertiseIds, library)` 生成 —— 顺序恒为专长库 `sort` 升序
   （同序号按 id），**与点击顺序无关**，未知 / 停用 / 空提示词的 id 跳过，无可用已选
   专长时不允许保存。另一侧数据必须保留（手动文本存 `manualPrompt`、已选 id 存
   `expertiseIds`），切换模式不清空；消费方（创建会话 / 同步 / 列表）一律读已解析好的
   `systemPrompt`，不要在别处重新拼一次。
   专长库唯一来源是 `ExpertiseRepository`：内置 `assets/expertises.json` ⊕ 用户文件
   `<root>/expertises.json`（整表覆盖 + `deleted` 墓碑）；管理入口「☰ 更多 → AI专长管理」
   （查看 / 添加 / 编辑 / 停用 / 删除，改动经 `AppState.saveExpertises` 原子写入）。
   内置资源缺失/损坏返回空列表 → UI 显示「暂无可用的 AI 专长。」，不得让模板页崩溃。
32. **欢迎页用快捷配置直接建会话，不再依赖会话模板**：输入栏下区「项目文件夹」右侧是
   厂家胶囊 `ProviderPicker`、会话同款 `ModelPicker`（限同一厂家）、思考开关（默认 on）
   与思考强度（默认 low，`ReasoningToggles`）；输入栏下方居中专长 badge 多选。
   **未选专长发送会被拦下并弹窗提示**（选择专长 / 新建会话）。发送时经
   `_HomePageState._startSession` 走 `createSessionDraft`（systemPrompt =
   `composeExpertisePrompt(ids)`，provider/model/thinking/effort 取控件值，其余
   params/tools/预算取全局默认）。默认模板 / 模板下拉已从欢迎页移除（模板仍走
   模板页与创建向导）；`ModelPicker` / `ReasoningToggles` 由聊天面板与首页共用。
33. **会话产出文件：只走 `SandboxRepository`（只读），分类只走
   `models/sandbox_file.dart`**：「资源查看器」是 `SessionChatPanel` 的**第二个视图**
   （对话 ⇄ 资源），不新增路由、不新增侧栏 Tab（不变量 16/20 不变）。一期**只读**：
   `SandboxRepository` 只有 `scan` / `readTextPreview`，**不许加 delete / rename /
   move / 新建**（P5）。数据**只扫盘**——不写会话 XML、不进 `index.json`、不 bump
   `CatalogIndex.version`，所以**没有「按轮次分组」**，预览栏元数据只给磁盘 stat
   拿得到的字段。按扩展名分 8 类只在 `classifySandboxFile` 一处（widget 里不许现算），
   搜索 / 排序 / 分组同为纯函数；`sortSandboxFiles` 用原始下标兜底保证**稳定**
   （`List.sort` 本身不稳定），缺 mtime 的项恒排末尾（不编假时间）。扫描阈值
   `kSandboxScanMaxDepth = 4` / `kSandboxScanMaxFiles = 2000` **故意大于**外部 md 扫描的
   3/800（纪律相同：只 stat、`followLinks: false`、跳过 `.` 开头与
   `__pycache__`/`node_modules`/`build`/`dist`、单子目录失败只跳过、回 `truncated`）；
   `<sandbox>/attachments/` 默认排除，由 `scan(includeAttachments:)` 放行（P7）。
   **「代码」类文件默认不看**：`Project.showCodeFiles`（项目 XML `<show_code_files>` /
   `ProjectIndexEntry.show_code_files`，缺省 false；无项目会话同样不看）控制，
   `SandboxRepository.scan(includeCode:)` 过滤并记 `skippedCodeCount`；
   资源视图 / 资源边栏 / 顶栏「资源 n」计数统一按此口径（改口径只改这一处）。
   顶栏「资源 n」只读 `SessionController.producedFileCount` 缓存，**绝不在 build 里
   扫盘**；扫不出来（无目录 / 不可读）必须回**真实错误文案**，不许退化成
   「还没有产出文件」。会话主视窗右侧还可开**资源边栏**（`SessionFilesView(embedded: true)`，
   宽度 260–340、主区 <640 不挂；对话仍可见），`embedded` 下头栏无返回条（改标题 + 收起键）、
   条目单击直接进预览弹窗、工具条在 <560 收成图标式紧凑样式。
   舞台渲染只有一个出处 `lib/ui/widgets/file_preview_stage.dart`：图片 `Image.file` +
   `InteractiveViewer(1–6)`、Markdown **必须** `markdownView()`、文本/代码/CSV 走
   `SandboxRepository.readTextPreview`（上限 `kMaxTextAttachmentChars`）、Office 走
   `extractOfficeText`、**视频/音频走已有的 `webview_all`**（`WebViewSession.create` +
   `loadRequest(file://)`，不引 `video_player`/`audioplayers`/`media_kit`），引擎缺失一律
   退化成提示卡而不是抛错；预览**外壳**只在 `_FilesOverlayState._overlayShell` 一处决定
   （默认 = 居中弹窗 ≤1240×900；`_maximized`（头栏 ⤢ / 键盘 `F`）或
   窗口 <760×520 = 整屏），别在调用点各挑一种 Dialog；Linux 还要靠
   `linux/runner/my_application.cc` 否决宿主窗口全屏（HTML5 视频的全屏按钮
   会把整个应用甩进全屏，见 GOTCHAS §39）；
   舞台正文（md / 文本 / Office）**必须** `ConstrainedBox + SingleChildScrollView`
   包着（弹窗给的是有界高度，裸 `markdownView()` 会 RenderFlex 溢出）；
   音频/视频的「外部打开」**恒走** `openWithSystemDefault`（`SandboxFile.isMedia`
   是唯一判据），不许用 `editorCommand` 开媒体；
   **Linux 的 WebKitGTK 是会 `abort()` 掉整个进程的外部风险**
   （GBM EGL 起不来），所以 `linux/runner/main.cc` 启动时设 `WEBKIT_*` 开关绕开，
   舞台再加硬崩探针 `kMediaWebViewProbeKey`（键 `files_media_webview_probe`）兜底：
   残留位 ⇒ 只给提示卡 +「重试内置播放」，见 GOTCHAS §39；
   新增类型去分类表加，别在 widget 里加分支。

34. **扩展应用（外部 API / MCP）：密钥只有一个住处 —— 宿主侧**。定义存
   `<root>/extensions/apps.json`（**只有 `${VAR}` 引用，任何值都不许写进这个文件**），值来自
   `Platform.environment` 或 `<root>/extensions/vault.json`（0600、不导出、不参与局域网同步）；
   解析顺序 env → 保管库 → 槽位默认值，唯一出处 `resolveSlots`。四条硬规则不许绕过：
   ① 解析不到**必需**槽位 ⇒ 该扩展的工具**不注入会话**，真调用时抛 `ExtensionVarMissing` 硬失败
   （绝不替换成空串继续打外部服务）；② 模型可见 schema 里的鉴权字段（`api_key/token/secret/…`，
   判据 `isSecretLikeField`）用 `stripSecretFields` 剔除，模型塞进 arguments 也 `dropSecretArguments`
   丢弃；③ server 回来的文本、错误、stderr、审批弹窗参数**必须**过 `redactSecrets` 再进消息/日志；
   ④ 注册走**同一个** `ToolRegistry`（`ExtensionHub.buildTools` → `AgentEngine` 的 `extBundle`），
   审批等级仍是 `config.toolApprovals` + `toolApprovalLevel(name, fallback:)`（扩展默认 2 级），
   会话裁剪仍只看 `session.tools`（不变量 10 不破：扩展工具名就是写进 `<tools>` 的普通名字）。
   **注入点只有一处**：`AppState.controllerFor` 必须 `controller.extensions = extensionHub`，
   否则 `AgentEngine.extensions` 为 null、扩展工具根本不进 registry（有端到端用例
   `test/session_extension_wiring_test.dart` 守着）。
   工具名 `<slug>__<tool>` 由 `extensionToolModelName` 唯一清洗，**必须稳定**（历史 XML 存的就是它，
   换算法 = 老会话工具记录断链）；server 不再上报的工具只标 `gone` 不删。
   **三种类型均已接通**（E2/E3）：MCP · stdio（需 spawn 子进程 ⇒ 移动端标「本机不可用」）、
   MCP · 远程（`openRemoteSession`：Streamable HTTP 失败回落 legacy SSE，Header 同样支持 `${VAR}`）、
   HTTP API 封装（不走连接：每次调用一次 HTTP 请求，工具字段 `httpMethod/urlTemplate/params/bodyTemplate`
   与 `ExtensionApp.url/headers` 在 apps.json 里）。协议由 **`mcp_dart`**（`^2.4.5`）承担，
   `lib/agent/mcp/mcp_client.dart` 只把 SDK 收窄成 `McpSession` 门面（测试注入点是
   `ExtensionHub.sessionFactory`）—— 别在门面之外再引 SDK 类型。HTTP 封装的纯逻辑在
   `lib/models/extension_http.dart`：参数表生成 schema、`{param}` 占位替换（path/query 都百分号编码）、
   类型/枚举/必填校验、**host allowlist**（`httpHostAllowlist` 来自 `url` + 绝对 URL 模板，I6）与
   body 模板合并；模型只能填已声明参数位，改不了主机与路径结构。参数类型除标量外还有
   `object` / `array`（`isJsonContainerParamType`）：schema 带 `additionalProperties` / `items`，
   `_coerceJsonContainer` 保留嵌套 JSON 对象/数组（模型传 JSON 字符串也解析回对象），
   **不再把嵌套 body 序列化成字符串**；接入文档导入的 `body:` 示例里嵌套值按 object/array 识别。MCP 的 image 结果进
   `ExtensionToolBundle` 的 image outbox（`takeImages`），由 `AgentEngine._attachToolImage`
   挂成工具消息附件（不再把 base64 塞进文本）。**会话级临时停用**（`ExtensionHub.setSessionToolDisabled`）
   只在进程内存里（不写全局配置、不写会话 XML），`buildTools(sessionId:)` 过滤。
   另外两个出口：①「从给 Agent 的接入文档创建 HTTP API 封装」的解析在
   `lib/models/http_api_doc_import.dart`（`parseHttpApiDoc`，纯逻辑：名称/地址/鉴权 Header/
   端点/`{param}` 参数/`body:` 示例 JSON 参数，明文 Key 只进 `HttpDocSecret`→保管库，
   工具默认不启用）；②HTTP 封装的**非文本响应**（xlsx/png/pdf…）不硬解，存进
   `<sandbox>/downloads/` 回相对路径（判据用精确/后缀匹配，别 `contains('xml')`）；
   ③HTTP 封装的 **JSON 图片结果**（生图接口的 URL / data URI / `b64_json`）由
   `extractHttpImageRefs`（`extension_http.dart`）按 `ExtensionToolState.imageResultPaths`
   或自动识别（图片字段名 / 图片扩展名 URL / `data:image`），`ExtensionHub._downloadResponseImages`
   下载进 `downloads/` 并 `bundle.addImages`（引擎挂成工具消息附件）；下载 URL 的 SSRF 防护 =
   allowlist 内主机放行、其余拒绝 loopback/私网/link-local。

- **脚本化 HTTP 接口（v0.10.15）**：`ExtensionToolState.execMode` ∈ `http`（默认）/ `preprocess` / `script`，
  脚本文件在 `<root>/extensions/scripts/<appId>/<file>.py`（`apps.json` 只存 `exec`/`script`/`preprocess`）。
  `preprocess`：脚本收 stdin `{"args": {...}}`、stdout 返回 `{"arguments": {...}}`，宿主仍走
  `buildHttpRequestSpec`（校验/枚举/`${VAR}`/allowlist/body 合并/发请求）——**不另开请求构建路径**；
  `script`：脚本用 `xchat_api` helper（`extensions/scripts/_lib/xchat_api.py`，stdlib-only，宿主注入
  `XCHAT_API_BASE/HEADERS/ALLOWED_HOSTS` 与槽位 env）自己发请求，stdout 返回
  `{"text","images","files"}`（图片进 `bundle.addImages`、文件存 `downloads/`）。执行器在
  `lib/agent/mcp/extension_script_runner.dart`（本期仅 Python 3，移动端无内置 Python ⇒ 脚本工具不注入），
  协议/解析纯逻辑在 `lib/models/extension_script.dart`。审批等级**跟随工具配置**（A6），
  输出/错误一律 `redactSecrets` + 20000 字截断；脚本随 `extensionExportPayload(scripts:)` 导出，
  `scanLeaks` 也扫 scripts 目录。导入文档可选缩进行 `预处理：…`（→ 默认 `execMode=preprocess`）+
  关键词启发式 `suggestScript` 徽标；`httpScriptToolAgentPrompt` 供复制给 Agent 写脚本，
  编辑器「AI 生成草稿」走 `lib/llm/extension_script_assistant.dart`。
- **会话内让模型优先用内置 Python（v0.10.15）**：①`AgentEngine` 每轮构造请求时给
  `buildChatMessages(systemNote:)` 传一段动态「运行环境」（`agentRuntimeEnvironmentNote`，**不写回
  会话 XML**），且**仅当本会话启用 shell 工具**（`enabledTools.contains('shell') &&
  shellCommandsConfigured && 桌面端`）才注入；②`shell` 工具 description 把 Python 段前置，
  Windows 写 `python`、POSIX `python3`；③`_ShellTool.call` 前置写好的命令包装器目录
  （`AppPaths.pythonBinDir`，`ensurePythonCommandShims` 生成 python/python3/pip/pip3）+ POSIX
  登录 shell 在命令前 `export PATH=…`（profile 重排 PATH 也能命中）+ env PATH 前置；
  ④命令里用了非宿主选定解释器的绝对路径时结果头部加一行纠偏提示（`pythonInterpreterWarning`）。
  **不做 `run_python` 工具**（用户拍板 B3）、不改默认专长工具清单（B6）。
