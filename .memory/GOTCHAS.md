# XChat 雷区清单（GOTCHAS）

> 只写**容易踩、且踩了不容易立刻发现**的坑。每条都给出源码位置或设计文档章节。
> 通用说明在 `DESIGN.md`，这里只做提醒。

## 1. 会话 XML：格式化会毁掉存档

- **不能用通用 pretty printer / XML formatter**。会话正文一律 CDATA，
  通用 formatter 会往 CDATA 里注入缩进空白，导致「读出来多出换行」的往返破坏。
  → `lib/data/xml/xml_writer.dart` 的 `XmlOut` 是手写的，原因就在这。
- **CDATA 里出现 `]]>` 必须拆开**：写成 `]]]]><![CDATA[>`，否则提前闭合。
  → `XmlOut._cdata`。
- **新增字段必须同步读写两侧，且必须能读旧文件**。会话 XML 是用户长期存档，不能改语义。
  → `lib/data/xml/session_xml.dart`。
- **任务标注 `<user><premark>` 是"写入即冻结"的存档数据**，不是出站时算出来的：
  空值不写（旧文件字节不变）、读取不 trim 语义、任务改名不回改历史标注；
  **标注跟着归属走** —— 删 message / 删任务项（连带删其消息）时 `<premark>` 随消息
  一起消失，出站层 `premarkOf` 还要求任务项存在，否则一律不发标注。
  展示层不读它（用户看不到 `【任务：…】`），只有出站层把它插在正文前一行。
  → `lib/models/session_message.dart` 的 `SessionMessage.premark`、
  `lib/models/task_item.dart` 的 `TaskItem.premark`、
  `lib/llm/outbound_adapter.dart` 的 `premarkOf`（旧档回退派生，不迁移）。

## 2. 数据目录解析：不能抛异常

`AppPaths.init()` 拿不到可写目录时**必须降级**（私有目录 / 用户自选目录），
一旦抛出就会在 `runApp` 之前崩掉，用户连设置页都进不去。
→ `lib/core/app_paths.dart`、`lib/main.dart` 的 `try/catch`。

## 3. 沙箱：两道防线缺一不可

- `PathGuard.resolve` 只拦 `..` 越界；
- `PathGuard.resolveReal` 还会跟随符号链接，防「软链逃逸」。
  真正读写文件时应走后者。
→ `lib/agent/tools/path_guard.dart`。
- `agent.tools` 里的工具调用**不要绕过 PathGuard 直接用 `File(path)`**。

## 4. 思考内容：两种形态都要回发

`reasoning_content`（deepseek/kimi/glm/mimo）与 `<think>`（minimax）是两套通道，
**两种都要显示、也都要回发**给模型，否则模型下一轮看不到自己的推理。
回发策略优先级：会话显式模式 > provider 默认 > 由预设推导。
→ `lib/llm/outbound_adapter.dart` 的 `resolveEchoMode`；`DESIGN.md §7.2`。

## 5. tool 协议：出站前必须修复

OpenAI 兼容端点要求 `assistant` 的 `tool_calls` 后**恰好**跟一条对应 `tool` 消息。
缺回复（turn 中途停了、工具消息被删）→ 补错误占位；
孤儿 `tool` 消息 → 丢弃。否则整个请求被拒
（`insufficient tool messages following tool calls message`）。
→ `lib/llm/outbound_adapter.dart` 的出站修复函数。

## 6. shell：分级与启动器是两件事

- 命令分级（哪些命令要审批）由 `shell_policy` 的正则名单决定，与启动器无关。
- 启动器（可执行文件 + `{command}` 模板）由 `shell_exec` 决定，Windows/POSIX 语法不同。
- 输出解码要考虑编码与截断（曾因截断导致结果不可用）。
- 未登记命令的基础等级在 `AppConfig.shellBaseLevel`（2/3，默认 2）；「清理/删除 +
  文件/文件夹/目录/邮件/邮箱」类消息由 `isCleanupDeleteTask` 判定，该轮临时提到 3 级
  （只活在 `AgentEngine.run` 的局部变量里，**不要**写回 config）。
- **等级 2 ≠ 一定审批**：`requiresApproval` 里托管模式(mode=3)只认等级 3，所以 2 级
  命令（含未登记命令）在托管模式下**自动执行**。排查「为什么 rm 直接执行了」先看
  debug 日志 `[shell] level=… match=level2|level1|base base=… mode=…`：
  `match=level2` = 命中 2 级名单（默认名单含 `\brm\b`/`\bmv\b`/`\bcp\b`，要让它算
  「未登记」必须删掉该条目）；`match=base` 且 `base=2` = 提级没传到 engine。
- **提级只能有一个来源**：`AppConfig.shellBaseLevelFor(text)`（就绪于
  `SessionController.send/resend` → `AgentEngine.shellBaseLevelOverride`，
  `_run` 结束清空）。**不要**再在 engine 里自己推断用户消息，否则两处判定会漂移。
- **名单是按「子命令」匹配的**（`splitShellSegments` 切 `&& || ; | & 换行`，`2>&1`
  不算分隔符），复合命令取各段最严等级。曾经的 bug：整条命令做 `hasMatch`，于是
  `rm x && ls`（ls 登记在 1 级）整条被压到 1 级，清理任务里的 rm 因此免审批 → 实际
  直接执行。改动后只有「该段未登记」才按 base/提级算。
- `onApproval == null` 时需审批的工具按 **fail-closed 拒绝执行**（不再静默执行）。
→ `lib/models/shell_policy.dart`、`lib/models/shell_exec.dart`。

## 7. index.json 是缓存，不是事实

- 加载时必须拿目录列表校验磁盘，不一致就重建 —— 别的实例可能已增删会话。
- **写路径不能每次全量重建**：保存一次会话就重建整个目录会随会话数线性变慢
  （曾经几十毫秒起步）。写路径只做增量合并。
→ `lib/data/index_repository.dart`（`load` 与 `_loadForWrite` 两条路径不同）。

## 8. 渲染层：三个已修过的坑

- **选中复制后粘贴必须保留换行**（v0.5.6 修过一次）。
- **v0.5.6 的换行补丁有一个副作用：代码围栏之后的内容选不中**（2026-10-29 已修）。
  机制见下面 §8.1。
- 公式用 KaTeX 兼容的 TeX 布局，`$…$` / `$$…$$` 两种都要处理，归一化在 `math_support.dart`。
→ `lib/ui/widgets/markdown_view.dart`、`lib/ui/widgets/math_support.dart`。

### 8.1 SelectionArea 与 WidgetSpan：隐藏的零尺寸段落会截断选区

`SelectionArea` 的选区靠 `Selectable` 列表的**屏幕顺序**串联（Flutter
`MultiSelectableSelectionContainerDelegate`）。两处会踩雷：

1. **`WidgetSpan` 边界不可跨越**：`RenderParagraph` 在 `PlaceholderSpan` 处把
   段落切成多个 `_SelectableFragment`，选区**不能**跨过 `WidgetSpan`。
   → 代码围栏 / 表格 / 列表都是 `WidgetSpan`。
2. **零尺寸的 `Text` 会毁掉顺序比较**：`_compareScreenOrder` 用包围盒排序，
   高度 0、宽度也为 0 的段落（`Text('\n')` 的换行符没有前进宽度 → 宽 0）
   包围盒退化，导致它与后一段的先后关系判错，选区扩展到那里就停住。

v0.5.6 为修「粘贴丢换行」，给每个文本块后面加了一个隐藏的
`SizedBox(height: 0, child: Text('\n'))`。这个隐藏段落被
`_SafeCodeBlockNode` 里的 `ProxyRichText` **注入了代码围栏的 `WidgetSpan`
子树内部**，于是代码围栏后面所有段落都选不中（实测：列表 / 引用 / 标题 /
表格 / 公式都不触发，**只有代码围栏触发**）。

复现（widget test）：拖选整段 → 剪贴板里围栏之后的内容消失。

**修法（已实施）**：围栏内部不走 `richTextBuilder`（自己拼 `Text.rich`）。
围栏与后续段落之间的换行由该块在顶层拿到的 break 提供，不用围栏内部补。
→ `lib/ui/widgets/markdown_view.dart` 的 `_SafeCodeBlockNode.build()`。
回归测试：`test/markdown_copy_test.dart`
（"text after a code fence stays selectable"）。

**推论**：以后再加「隐藏文本」类的小组件，**不要放进 `WidgetSpan` 子树**，
否则同样会截断选区。

## 9. 会话并行：controller 不能随手 dispose

切换会话只换面板，**不销毁** `SessionController` —— 否则正在跑的 turn 被打断，
多会话并行就废了。审批队列是全局的，turn 被停止时要主动摘掉本会话的待审批项，
否则会钉住 agent。
→ `lib/session/session_controller.dart`、`lib/state/approval_center.dart`。

## 10. 平台差异

- **Android 15+ 边到边**：底部安全区用 `MediaQuery.paddingOf(context).bottom`，
  **不要用 `viewPadding.bottom`**（键盘弹出时会留空隙）。见 `lib/app.dart` 的注释。
- **WebView 搜索**：Linux 构建需要 `libwebkit2gtk-4.1-dev`。
- **桌面窗口尺寸**：先 best-effort 设置，首帧后再幂等重放一次 resize，
  否则会被 GTK/WM 丢掉（v0.3.4 修过）。
- **移动端没有外部编辑器**能力，`lib/util/editor_launcher.dart` 的调用要判平台。

## 11. Python 运行时注入

- `PATH` **只前置不覆盖**（v0.4.1 修过：Windows 大小写、PYTHONPATH 透传、输出截断）。
- Windows 侧要补 `python3.exe` 别名，否则 `python3` 命令不存在。
- `PIP_INDEX_URL` 走镜像链（清华→阿里→官方），改这里要同步 `pip_indexes`。
→ `lib/core/python_runtime.dart`。

## 12. 代码风格约定

- **包内互相引用用相对路径**（`import '../core/app_paths.dart';`），
  不是 `package:xchat/...`；外部包才用 `package:` 前缀。
  新增文件请跟随这个约定 —— 生成器 `tool/gen_memory_index.dart` 依赖它来还原依赖图。

## 13. 隐性契约清单（改之前扫一眼）

- token 用量口径：单次写 assistant，累计写 system（`DESIGN.md §8`）。
- 克隆会话只复制到**第一个 user 元素**为止（`DESIGN.md §11.5`）。
- 「编辑最近一条 user 消息」= 重发，不是新增一轮（`DESIGN.md §11.4`）。
- 工具次数上限用尽后追加的是 **user 消息**，由模型自判是否继续（`DESIGN.md §9.2`）。
- 新建会话的系统提示词首行自动写入工作空间根目录（v0.3.1）。
- 图片附件是 **base64 内联**传输，有大小上限，超限直接丢弃而不是截断（`DESIGN.md §10.1.1`）。

## 14. widget test 里保存类操作要走真实 I/O

`testWidgets` 跑在**假时钟**里：`pumpAndSettle()` 只等「有没有待绘制的帧」，
**不等挂起的真实 I/O**（写盘 / 读盘）。所以「点保存 → 断言数据已落盘」这类用例
会**假失败**：断言跑在保存完成之前，`state.xxx` 还是旧的。

两个都要用，且必须**交替**：

- `tester.pump()` —— 让假时钟里的微任务继续（await 的续体在这里跑）；
- `tester.runAsync(() => Future.delayed(...))` —— 让真实事件循环转起来，
  真实 I/O 才能完成。

只写 `runAsync` 不够：它跑的时候假时钟是暂停的，I/O 完成后回调排在假时钟的
微任务队列里，没人 drain；反过来只 `pump` 也不行，真实 I/O 根本没机会完成。

正确写法（保存 → 重新读盘这种两段式异步最容易踩）：

```dart
await tester.tap(find.text('保存'));
for (var i = 0; i < 30; i++) {
  await tester.pump();
  await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
  if (state.templates.any((t) => t.params.maxTokens == 4096)) break;
}
```

顺带：断言**内存态**（如 `state.config.providers`，`upsertProvider` 在内存里改）
不受影响，所以不是所有保存类用例都会踩。
→ 参考用例 `test/template_max_tokens_test.dart`。

## 15. 归档页：项目 = 父项，会话 = 子项

- 归档页两个 Tab：**归档·全局**（`projectId` 为空的归档会话）与
  **归档·项目**（父项=项目，子项=该项目的归档会话，父项默认折叠）。
- 父项出现的条件：**项目已归档** 或 **其下有归档会话**；徽标规则见
  `models/archive_group.dart` 的 `ArchiveBadge`（「全部」= 项目已归档且会话全归档；
  「部分」= 有归档会话但不满足「全部」；项目无会话 → 无徽标）。
- 分组/计数是**纯函数**（`buildArchiveProjectGroups`），别在 widget 里现算，
  否则徽标规则会散落到 UI 层、测试不到。
- 排序用 `project.name`（空名排末尾）；中文名按码位比较，`已` < `有`，
  写测试断言时别想当然地按插入顺序。
- **`projectId` 非空 ≠ 一定有项目分组**：项目 XML 可能已被删 / 没同步过来 / 项目已
  归档（归档项目只在归档页出现，侧栏不渲染）。所以「会话列表」必须把这类会话并入
  「全局会话」（`buildOrphanProjectSessions(sessions, projectIds: 侧栏实际渲染的项目 id)`
  + 断开的文件夹图标 `folder_off`），否则它们既不在全局、也落不进任何分组 →
  **整条从 UI 消失（数据还在 index.json 与 sessions/ 里）**。归档页同理：
  `buildArchivedGlobalSessions(..., missingProjectIds:)` 收「项目已消失」的归档会话。

## 16. 写会话后要同时刷新「活动」与「归档」两个列表

`AppState` 有两套列表：`sessions`（活动）与 `archivedSessions`（归档）。
**任何可能作用在归档会话上的写操作**（删除 / 重命名 / 改标签）都只重建了活动列表，
归档页就会显示陈旧数据，直到重启应用自愈（磁盘 index.json 其实是对的）。

- 症状对照：删了归档会话但行还在；重命名归档会话但标题是旧的。
- 修法：先 `await refreshArchived();` 再 `await refreshSessions();`
  （顺序不能反：`_pruneCache` 依赖最新的归档集合）。
- 参考：`AppState.deleteSession` / `renameSession` / `setSessionTags`，
  回归用例在 `test/archive_page_test.dart`。

## 17. 改名版（SixChat）：显示名只有一个来源，但原生侧要各自注入

需求：每次 build 多打一个只改应用名的版本（XChat → SixChat）。做法是**构建期注入**，
源码零分支。三个坑：

- **Gradle 拿到的 `dart-defines` 是 base64 过的**：flutter 把**每个** `--dart-define`
  单独 base64 编码，再用 "," 连接（`build_info.dart` 的 `encodeDartDefines`）。
  Gradle 侧要先 split(",") 再逐条 base64 解码，解出来才是 `KEY=VALUE`。
  见 `android/app/build.gradle.kts` 的 `appName`。
- **CMake 不会因为环境变量变了就重新 configure**：`APP_BRAND_NAME` 走环境变量，
  但 CMake 缓存不失效 → 改名版会拿到上一次的显示名（窗口标题不变）。
  打包脚本里必须在改名版构建前删掉 `build/linux`（Windows 是 `build\windows`），
  强制重新 configure。见 `dist/build_deb.sh` / `dist/build_windows.ps1`。
- **原生窗口标题不读 Dart 常量**：Linux/Windows 的标题在 C++ 里写死，
  靠 CMake 注入编译宏 `APP_BRAND_NAME`；Android 启动器名字靠
  `resValue("string", "app_name")` + manifest 的 `@string/app_name`。
  三处（Dart / Gradle / CMake）必须给**同一个**名字。
- **AGP 9 要显式开 `resValues`**：`defaultConfig { resValue("string","app_name",…) }`
  会报「defaultConfig contains custom resource values, but the feature is disabled」，
  必须在 `android { buildFeatures { resValues = true } }` 里打开。
- **只改显示名**：applicationId（`com.yimo.xchat`）、deb 包名、数据目录都不变，
  所以改名版与正式版**不能共存**（装谁覆盖谁，数据共用）。要共存得另开
  applicationId / 包名 / 数据目录，那是另一件事。

## 18. 笔记文件（Markdown + front-matter）

笔记是**给人读的纯文本**，往返规则比会话 XML 更严格：

- **正文逐字保留**：写回时只重写 front-matter 块，正文原样落盘（禁止格式化、
  禁止补/删尾部换行）。解析时只吃掉 front-matter 与正文之间的**一个**空行 ——
  多吃一个就会吞掉用户正文开头的空行。
- **未知 front-matter key 必须原样保留**（存在 `Note.extra` 里），否则外部工具
  （Obsidian 等）写的字段会被清掉。已知 key 是白名单：`id/title/tags/created_at/
  updated_at/pinned/archived_at/folder`；`folder`（收纳箱）**只在非空时写**，
  未归箱的笔记文件字节与旧版一致。旧索引条目没有 `folder` → 读出 `''`，
  **不需要 bump `CatalogIndex.version`**（校验只看 id 集合）。
- **列表扫描只读文件头 4KB**（`noteHeadBytes`）：front-matter 装不下时才回退读全文；
  头部里 `---` 没闭合会被当成「裸 Markdown」（标题取正文首个 `# ` 标题）。
  → `lib/data/xml/note_md.dart`、`lib/data/index_repository.dart` 的 `_readNoteHead`。
- **裸 Markdown 不是错误**：没有 front-matter 的 `.md` 会被导入为笔记（补齐头部）。
- **改 `CatalogIndex.version` 会作废旧索引**（既定机制）—— 同时要改断言版本号的
  测试（`test/task_session_test.dart` 里 `expect(CatalogIndex.version, 4)`）。
- **`IndexRepository.load()` 先校验磁盘**：想测「旧索引被丢弃重建」必须用**新的
  `IndexRepository` 实例**再 load，否则命中内存缓存、磁盘上的旧文件根本没被读。

## 19. widget test 里 await 真实 I/O = 挂死（不是假失败）

`await AppPaths.init(...)` / `await state.load()` 这类**真实 I/O**直接写在
`testWidgets` 的测试体里，**会挂死**（进程空转、测试永远不结束、看不到任何断言失败）——
因为假时钟不推进真实 I/O。必须放进 `tester.runAsync`：

```dart
final state = (await tester.runAsync(buildState))!;
```

判别方法：测试卡在第一条用例且**没有任何断言输出**，十有八九就是这个。
（`GOTCHAS.md` §14 讲的是「先断言后失败」的形态，这里是它的兄弟形态：直接挂死。）

## 20. widget test 里不能出现 InkSparkle（运行时着色器只编了 Vulkan stage）

**症状**：任何「点了按钮」的 widget test 都会炸：

```text
Asset 'shaders/ink_sparkle.frag' does not contain appropriate runtime stage
data for current backend (SkSL). Found stages: Vulkan
```

**根因**（不是环境问题，是这条工具链的必然结果）：

1. widget test 里 `defaultTargetPlatform == android`（`FLUTTER_TEST` 环境变量强制，
   见 `flutter/lib/src/foundation/_platform_io.dart`）→ `ThemeData` 默认用
   `InkSparkle.splashFactory`（`theme_data.dart`：`useInkSparkle = android`）；
2. `InkSparkle` 画墨水动画时要加载运行时着色器 `shaders/ink_sparkle.frag`；
3. **测试**资源包把这个着色器按 `TargetPlatform.tester` 编译
   （`flutter_tools/.../shader_compiler.dart`：`--sksl --runtime-stage-vulkan` +
   `--iplr`）→ 产物里只有 **Vulkan** stage；
4. `flutter_tester` 默认走 `--enable-software-rendering`（Skia / **SkSL** 后端）
   → 引擎拒绝加载 → 抛异常。

**修法（已实施）**：测试统一用 `InkRipple`（不需要运行时着色器）——
`test/helpers/test_theme.dart` 的 `testTheme()`，所有测试的 `MaterialApp` 都传
`theme: testTheme()`。

**别再走的歪路**：

- ❌ 在 `test/flutter_test_config.dart` 里设 `debugDefaultTargetPlatformOverride`
  → flutter_test 的不变量检查会报
  「The value of a foundation debug variable was changed by the test」（每个用例都炸）。
- ❌ 以为「只有这台机器坏了」→ 用户机器上同样复现（用的是同一条工具链）。
- ✅ 真 app 不受影响：真机/桌面包按目标平台编译着色器，`InkSparkle` 正常加载。

## 21. 笔记编辑区（面板）的三个坑

- **面板可能被直接当 `MaterialApp.home`**（测试里很常见）→ 没有 Scaffold 就没有
  Material → 面板里的 `InkWell` 抛「No Material widget found」，还会连带把
  `Row` 撑成「overflowed by 299348 pixels」（ErrorWidget 的固有宽度，数字很唬人）。
  → `NotesPanel` 自己套一层 `Material(color: Colors.transparent)`。
- **分隔条的拖动方向**：分隔条在编辑区**上方**，往下拖 = 编辑区变矮（比例变小），
  往上拖 = 变高。比例公式是 `ratio - delta.dy / totalHeight`（`delta.dy` 向下为正）。
- **等真实 I/O 的用例在并发下会偶发超时**：全量 `flutter test` 时机器负载高，
  「停止输入后自动落盘」「新建笔记后打开」这类用例会超时，但单独跑必绿。
  → 等待预算给足（轮数 ≥ 80、真实延时 20ms），别按「单跑能过」的标准写。
- **自动保存间隔改成配置项后，测试必须推进假时钟 ≥ `note_auto_save_seconds`**：
  默认是 10 秒，`pump(const Duration(milliseconds: 800))` 时代的那套写法全部失效；
  而且 `pumpAsync(step: 50ms)` 每轮也在累计假时间，别把它算成「没推进时钟」。

## 22. AI 写回笔记的三条纪律

1. **必过 diff**：任何 AI 对正文的修改都要先弹 diff（接受/拒绝），接受后写进
   **编辑器缓冲**（不是直接落盘），落盘仍走自动保存。`Ctrl+Z` 能撤销（Flutter 的
   `UndoHistory` 会记录 `controller.value` 的每一次变化，所以直接改 value 也进历史）。
2. **只允许一个请求在跑**；取消用 `llm.CancelToken`，取消后**不写回任何内容**
   （流式中途取消会得到空结果 → `StateError('模型未返回有效内容')`）。
3. **上下文裁剪要有提示**：正文超过 `notes_context_char_limit`（默认 12000）时
   降级为「大纲 + 选区 + 命中关键词段落」，并把 `truncated=true` 传给界面提示，
   同时提供「包含全文」强制开关。

配套的易错点：
- `StateError` 在 Dart 里是 `Error` **不是** `Exception` → 测试里写
  `throwsA(isA<Exception>())` 会漏；用 `throwsA(anything)`。
- widget test 里断言「编辑区没了」要用
  `find.descendant(of: find.byKey(Key('note-editor')), matching: find.byType(TextField))`
  —— AI 边栏里也有 `TextField`，直接 `find.byType(TextField)` 会多匹配。

## 23. 移动端（底部 Tab / 首页 / 笔记栈 / AI 抽屉 / 全屏 diff）

- **`DraggableScrollableSheet` 的"上拉"只挂在滚动视图上**：它给 builder 的
  `scrollController` 必须真的传给里面的 `ListView`，否则拖拽完全没反应。
  → `NoteAiPanel` 加了可选 `scrollController`，抽屉把 sheet 的控制器透传给对话流
  （`_listScroll`）。头部的拖拽条只是视觉提示，不承担手势。
- **`showModalBottomSheet` 里的 `context` 是 sheet 自己的路由上下文**：抽屉内的
  `Navigator.of(context).pop()` 关的是抽屉（不会关掉编辑页）—— 关闭按钮就是靠这个。
- **AI 面板在抽屉里要 `sheet: true`**：展开态宽度是硬编码 320，不撑满会在窄屏留白；
  同时要换掉「收起」按钮（抽屉的收起 = 关闭），否则语义重复。
- **按 `MediaQuery` 宽度分叉的弹层，widget test 默认会走窄屏分支**：测试默认
  逻辑尺寸是 800×600，`showNoteDiffDialog` 的阈值是 `< 820` → 断言里不能再指望
  `find.byType(Dialog)`；要覆盖桌面分支需自己把 `tester.view.physicalSize` 调大。
- **窄屏默认落「首页」，不是会话列表**：`_HomePageState._showHome` 初始为 true，
  测试直接找 `P1` / `welcome-input` 的可见性前要先点底部「会话」；从 `_MobileChatPage`
  返回时停在进入前的 Tab（首页发送后压栈聊天，返回仍是首页）。
- **移动端首页复用 `_WelcomeView`**：不要为窄屏另写一份欢迎页内容——改桌面欢迎页
  （输入栏下区控件、专长 badge）会同时改到 Android 首页。
- **移动端「发送后跳转」不能等首轮生成**：`_startSession(sendFirstTurn: false)`
  只建会话 + 落盘就返回，先跳 `_MobileChatPage` 再后台 `_sendFirstTurn`；
  直接 `await controller.send`（整个 LLM 往返）会把跳转拖到首轮结束，网络一慢
  就成了用户反馈的「发送没反应」。
- **窄屏 `_Sidebar` 必须 `compact: true`**：否则侧栏内分段 Tab 与底部 Tab 同时存在
  （双入口，违反 D9）；底部 Tab 现在是 `首页｜会话｜笔记` 三个，且 `_MobileChatPage`
  的 AppBar 标题也是「会话」，做文本断言时注意多匹配。
- **AI 强制竖轨只用于桌面**：`NotesPanel.mobile` 分支直接不渲染边栏，别把
  `< 1080 → locked` 的判断套到移动端（移动端整页才 400dp 宽，会永远是竖轨）。

## 24. 外部 md 文件（只读 / 写回 / 平台）

- **UTF-8 解码器会自己吃掉 BOM**：`utf8.decode` 返回的字符串里**没有** U+FEFF，
  所以「`text.codeUnitAt(0) == 0xFEFF`」永远为假。BOM 只能按**字节**判断
  （`EF BB BF` 前缀），写回时再补回去。CRLF 同理：读时统一成 `\n`（否则 TextField
  会把 `\r` 当普通字符显示），写回时按原文件的 `crlf` 标记换回去。
- **`file_picker` 在 Android / iOS 常返回缓存目录里的副本**（`getTemporaryDirectory()`
  下），往那儿写回去不会影响用户的原始文件。`ExternalDocRepository.read` 用
  `isTransientCopyPath` 标记 `writable = false`，UI 必须禁用「开启编辑」。
  单元测试里注入 `ExternalDocRepository(cacheDir: '')` 以免依赖 path_provider 插件。
- **侧栏顶行只有 288px，别再加按钮**：`AppTheme.sidebarWidth` = 288，
  `_Sidebar._brandRow` = 徽标 + ☰更多 + 标题 + 审批/模板/刷新/新建/回家，按钮统一
  28×28（iconSize 17、`constraints: tightFor`）、彼此用 `_brandRowGap`(6) 隔开，
  标题用 `Expanded(Text(…ellipsis))` 吃掉剩余宽度。再加第 7 个按钮就得复用
  这个宽度（「打开外部 md」就是这样被挪进「更多」菜单的）。图标按钮默认最小 48px，
  不显式收紧必 `RenderFlex overflowed`。
- **笔记列表的空态不能整列替换**：外部文件区在列表最上方，用 `Center` 空态卡片替换
  整列会让「打开 md 文件 / 打开文件夹」入口一起消失。空态改成列表内的软提示
  （`_emptyHint`）。

## 25. GitCode Release 上传（`dist/gitcode_release.sh`）

- **`upload_url` 是短时效预签名地址，只能一次性用**：PUT 失败后再拿同一个 URL 重试
  必然还是失败。重试必须**每轮重新 GET `releases/:tag/upload_url`**。
- **`RELEASE_JSON` 是快照，不能用来判"已存在"**：脚本开头取的那份在重试时已经过期，
  会误判成「还没传」而重传。`upload_with_retry` 每轮先 `refresh_release` 再判。
- **curl 退出码 0 不等于文件落地**：OBS 带 `x-obs-callback` 时常见「对象已落地但回调
  超时回 5xx」，所以 2xx 之后还要 `refresh_release` + 核验 `.assets[].name`。
- **单文件失败不要 `exit`**：`set -e` 下原写法会让后面所有附件都不传。改成收集
  `FAILED` 数组、结尾汇总 + `exit 1`，重跑靠「已存在则跳过」幂等补齐。
- **跨 runner 没有共享文件系统**：脚本里加 `flock` / 全局锁对三个并行 workflow 无效；
  跨 runner 的串行只能靠 workflow 拓扑（`needs` / 单一 publish job），
  且**不要**用跨 workflow 的 `concurrency` 组——每组只允许 1 运行 + 1 等待，
  后到的等待者会顶掉前一个（静默丢一个平台的产物）。

## 26. Release 流水线（构建并行 / GitHub 并行 / GitCode 串行）

- **`.github/workflows/publish-gitcode.yml` 是 GitCode Release 的唯一发布者**。三个
  `build-*.yml` 里那个 `Attach to GitCode release (manual only)` step 只在
  `workflow_dispatch` 且填了 `gitcode_tag` 时跑（单路，无所谓串行）；tag 推送路径
  一律交给 publish workflow。
- **跨 workflow 没有 `needs`**，只能用 `workflow_run`。于是：它会被 3 个 build 各触发
  一次 → 用 workflow 级 `concurrency` 组（key = tag）串行；**等待位只有 1 个，后到的
  会顶掉先到的**，这在本设计里无害（每次运行都补齐"当时已就绪"的全部产物，最后一次
  一定看到 3 个 artifact）。反之，**不要把 `concurrency` 用在三个 build workflow 上**，
  那会真的丢产物。
- **`workflow_run` 只认默认分支（main）上的 workflow 定义**：新增/改这条流水线后必须
  合到 main 才生效，光推 tag 不生效。
- **`gh run list --branch <tag>` 不可靠**：tag 触发的 run 用 branch 过滤常常查不到。
  改成 `--limit 30 --json headBranch` 后按 `headBranch == TAG` 在 `--jq` 里筛。
- **artifact 下载后是 `<artifact名>/<文件>` 两层**，且发布 workflow 里不能把产物解到
  `dist/`（那目录装的是构建脚本，`dist/*` 会把 `.sh` 一起传上去）→ 解到 `_dl/`，
  `find _dl -mindepth 2 -type f -exec mv -f {} out/` 展平，再传 `out/*`。

## 27. Android 剪贴板：`Clipboard.getData` 会被**逐应用权限**挡掉

- 症状极具迷惑性：**整个 app 里所有输入框**长按 → 选「Paste」→ 什么都没发生（一个字也不进框）；
  自造粘贴按钮拿到的是**非 null 的 `ClipboardData` 但 `text` 为空串**，看上去像"剪贴板是空的"。
- 真因（2026-11-05 本机实测）：系统里 **XChat 的「读取剪贴板」权限被禁用**。放开后
  Base URL / API Key 立刻都能长按粘贴。
- 两条路径**不是一回事**，排查时别混：
  - 应用内/Flutter 自绘工具栏的「粘贴」→ `EditableTextState.pasteText` → `Clipboard.getData`
    → **受逐应用权限/ROM 隐私策略限制**；拿到空文本时框架静默把选区替换成空串，
    所以"点了没反应"。
  - 键盘/输入法自己的「粘贴」→ IME 通过 `InputConnection.commitText` 提交 → **不受该限制**。
    但**密码框（`obscureText: true`）里多数 IME 不显示剪贴板条**，用户往往碰不到这条路。
- 判定法：同一个剪贴板内容，在**另一个 Flutter app** 里长按 Paste 能贴、在本 app 不能 →
  就是逐应用权限，不是 Flutter 版本，也不是 `obscureText`/`autocorrect`/按钮实现/容器
  （`Scaffold+ListView` vs `AlertDialog`）的任何差异。
- 关掉这个坑的唯一可靠做法：**提示文案要指向权限**，不要写「剪贴板为空」；
  排查时先在一个普通明文框（不是密码框）试粘贴，能区分"字段问题"还是"应用级权限问题"。

## 28. Android 转后台会掐断 LLM 流（不是网络库的锅）

- 症状：转后台再回来，回答停在半截 / 状态条出现 `TransportException … SocketException`，
  有时恰好是「`No data received for 120s (stream stalled)`」。
- 真因是**进程**而不是连接：Activity 进 cached 后会被 cached-app freezer 冻结、被 LMK
  回收、被 Doze 断网、被国产 ROM 秒杀。整个 turn 是进程内一个 `dart:io` SSE 流
  （`IoHttpTransport`），进程没了连接就没了。
- 三条必须记住的机制：
  1. `HttpLlmProvider._sendWithRetry` **只在首字节前**重试（出了内容再重试会重复输出）
     → 中途断必然向上抛，靠 `AgentEngine` 的兜底，不要指望重试。
  2. `Stream.timeout` 的计时器在进程冻结期间不走，解冻瞬间一次性到期 → 会**误报**
     stalled。所以 watchdog 走 `ActivityClock.activeSince`（前台时间），别改回
     `source.timeout(...)`。
  3. `ForegroundServiceStartNotAllowedException`（Android 12+ 从后台启动 FGS）只能
     catch 掉：保活失败不影响本进程内的 turn，别把它当致命错误。
- 判定法：`adb logcat | grep -iE 'lowmemorykiller|am_kill|Freezer'`；把电池优化关掉后
  是否还断；屏幕常亮放前台是否不断。
- 用户侧唯一有效设置：允许本应用后台运行 / 关闭电池优化（Android 13+ 还要允许通知，
  否则前台服务的通知不显示，但服务仍然在跑）。

## 29. 文件拖拽 / 附件分类 / Office 文本抽取

- **`desktop_drop` 的 `DropTarget` 在被路由盖住后仍收拖拽事件**（flutter-plugins#2）。
  `FileDropZone` 因此保留 `enable` 开关；目前会话面板恒为 true，若以后做「模态遮罩
  期间不许投递」必须传 false，否则会把文件塞进看不见的页面。
- **OOXML 的命名空间前缀不是可有可无的坑**：Word/PowerPoint 的部件里元素是 `w:p`
  / `a:p`，而 `XmlElement.findElements('tc')` 比较的是**限定名**，写裸名一个都匹配不到
  （Excel 的 `row`/`c`/`v` 是裸名反而正常，更容易误判成「逻辑没问题」）。
  `lib/data/office_text.dart` 一律用 `name.local` 过滤（`_childrenNamed` /
  `_descendantsNamed`），改这段时别退回 `findElements`。
- **xlsx 的行在 `<sheetData>` 里**，不是 `<worksheet>` 的直接子元素 —— 用
  `_descendantsNamed(root, 'row')`；共享字符串在 `<sst><si>`（直接子元素即可）。
  单元格取值三条分支：`t="s"` → 索引查 `sharedStrings`；`t="inlineStr"` → `<is><t>`；
  其余取裸 `<v>`。
- **不按类型拒绝文件**：拖入任何文件都收，只有「超上限 / 目录 / 读不了」才拒绝。
  未知二进制不该被当成文本内联（会污染请求），走 `AttachmentKind.file`：只发路径 +
  提示模型用工具读。体积上限有两套（`maxAttachmentBytes` 图片 / 
  `maxFileAttachmentBytes` 非图片），别把两者合并成一个。
- **文本判定按内容不按扩展名**：新语言每周都有、`Makefile`/`.env` 没有扩展名。
  判据是「前 8KB 无 NUL + 可 `utf8.decode(allowMalformed)` + 控制字符占比低」，
  在 `lib/data/attachment_intake.dart` 一处实现，别再在 UI 里写扩展名白名单。
- **沙箱内文件不要复制**：拖回一个已经在会话 sandbox 里的文件时，
  `AgentEngine._storeAttachments` 原地引用（`p.canonicalize` + `p.isWithin`，
  别用 `startsWith`：`/a/sbx2` 会被 `/a/sbx` 误判）。复制分支取扩展名时优先用**源
  文件**的（Office 抽取的 `.txt` 临时文件，展示名仍是 `.docx`）。
- **Office 抽取先写临时文件再当文本附件**：`MessageAttachment` 只存路径，抽取结果必须
  落到磁盘（`Directory.systemTemp.createTemp('xchat_doc_')`）才能被发送路径读回；
  这些临时目录不主动清理，靠系统回收。

## §30 局域网同步（`lib/sync/` + `lib/data/sync_repository.dart`）

- **链路是单向的，别再改回双向拨号**：真机上 guest→host 通、host→guest 常被拒
  （`连接被拒绝` / ROM 入站拦截 / 页面重建后临时端口失效）。host 的需求一律走
  `_enqueue` 任务队列，guest 轮询 `/poll` 执行后 `/result` 回传。症状识别：一端两栏都
  有、另一端对端 0 项 + 连接被拒绝 = 单向可达，不是端口或 token 写错。
- **host 的 `_peerPort` 恒为 0**：它不建连，`peerAddress` 对 host 只显示 IP；
  `_send` 只在 guest 侧使用。
- **二维码里的地址靠猜，token 才是真凭据**：`_detectLocalAddress` 取第一个私网 IPv4，
  多网卡/热点/跨网段时会给出不可达地址 —— 手输「对方地址 + 端口」是兜底路径，别删。
- **同步清单只读 `index.json`，绝不扫目录**：`SyncRepository.manifest()` 用
  `IndexRepository.load()` 的活动桶；`sessions/`/`projects/` 里没进索引的文件（中断的
  删除、手拷进来的、索引重建时解析失败被跳过的）**不参与同步**。它们唯一的入口是
  「☰ 更多 → 未索引文件」（`lib/data/orphan_repository.dart` + `orphans_page.dart`）：
  恢复 = 重新解析 → 按**文件名 id** 写回（`orphan_repository.restore` 会顺手
  `indexRepository.removeSession/Project(旧 id)` 清掉残留，再把换了名字的旧文件删掉），
  删除 = 只删文件。别把「自动并入清单」的写法加回来（用户明确不要）。
- **勾项目必须连带它的会话**：`SyncItemSummary.projectId`（服务端由 `manifest()` 填）是
  联动的唯一依据，UI 的 `_toggle` 会一次性勾上两侧同项目的会话，`SyncService.runSync`
  还会再展开一遍（防止 UI 与清单不同步，例如对端清单是刚刷新的）。**项目先于会话导入**
  （`importItems` 的顺序）不能改，否则会话会因为 project 还不存在而丢掉 `project_id`。
- **`kind:id` 是复选框的唯一键**：左右两栏共用 `_checked`，同一 id 天然联动。若改成
  「按侧分别勾选」，先确认 `runSync` 的「先拉后推」收敛顺序。
- **归档项在两层被挡**：`manifest()` 用 `index.sessions/projects`（活动桶），
  `importItems` 再判 `isArchived`。只做前者的话，对端用旧清单仍能把归档项推过来。
- **别 dispose 正在跑的 controller**：`runSync` 用 `state.runningSessionIds` 跳过，
  `refreshAfterSync` 只丢缓存不 dispose —— 否则会掐断别人的 turn。
- **`mobile_scanner` 只有 Android/iOS/macOS**：`SyncService.canScan` 之外不要实例化
  `MobileScanner`。macOS 要 `com.apple.security.network.server`（Release entitlements
  已加），否则 host 监听直接失败。
- **Android 的 `Platform.localHostname` 是 `localhost`**：设备标签要回落成 OS 名，
  否则两端显示都叫 localhost。

## §31 `desktop_drop` 是 vendored 的（为了消掉 KGP 警告）

- 每次 `dist/build_apk.sh -p` 会打印
  `WARNING: Your app uses the following plugins that apply Kotlin Gradle Plugin (KGP): desktop_drop`。
  **这是误报**：Flutter 的 `detectApplyingKotlinGradlePlugin`
  （`flutter_tools/gradle/.../FlutterPluginUtils.kt`）是对插件的 `android/build.gradle`
  **做正则文本扫描**（`kgpRegexGroovy` 匹配行首 `apply plugin: 'kotlin-android'`），
  不看运行时是否真的 apply。上游 0.8.4 已经把 apply 包在 `if (!builtInKotlin)` 里，文本仍命中。
- 处理：`packages/desktop_drop/` 是 0.8.4 的 vendored 副本（`pubspec.yaml` 用 `path:`），
  唯一改动是把那行换成等价的 `pluginManager.apply("kotlin-android")` —— 行为不变，
  正则不再命中。细节见 `packages/desktop_drop/VENDORED.md`。
- **升级插件时别退回 pub 版本**，否则警告立刻回来；合并上游新版本后要确认
  `packages/desktop_drop/android/build.gradle` 里**没有行首的 `apply plugin: 'kotlin-android'`**。
- 不要放进 `third_party/`：`.gitignore` 把整个 `third_party/` 忽略了（那里是下载的 Python 运行时）。

## §32 消息时间戳（`sent_at` / `received_at`）

- **只在有值时写**：`SessionXml` 的 `_iso()` 返回 `null` → `_attrs` 丢掉属性，
  所以旧会话文件与普通消息**字节不变**；旧档读出 `null` → 界面不显示时间。
  别改成「兜底 `DateTime.now()`」——旧会话一打开就会多出假时间。
- **耗时是展示层算的，不是存档字段**：assistant 卡找它**往前最近一条 user** 的
  `sentAt`（`_turnUserAt`），别在写入时把耗时存进消息。找不到就只显示接收时间。
- **写入点**：`AgentEngine.run` 四处（首条 user / assistant / 预算续判合成 user /
  中断抢救的部分 assistant）+ `SessionController.seedTaskMessage` + 压缩会话 +
  向导读取消息；`Session._copyMessage` / `_messagesToFirstUser` 要复制，否则克隆丢时间。
- 展示格式 `yyyy-MM-dd HH:mm`（精确到分钟），用的是 `intl` 的 `DateFormat`。

## §33 侧栏搜索 / 项目标签 / 「更多」菜单

- **匹配是纯函数**：`lib/models/sidebar_filter.dart`。`文本`=项目（名称/说明）、
  `$文本`=全局会话（标题，且要求 `projectId` 为空）、`#文本`=标签（大小写不敏感子串）。
  三种模式决定显示哪一段：项目模式隐藏全局段，`$` 模式隐藏项目段，`#` 模式两段都显示
  （过滤已合并进 `tagOk`）。
- **标签筛选同时作用于项目与会话**：项目标签 `Project.tags`（XML `<tags>` 逗号分隔，
  `ProjectIndexEntry.tags` 缺省空 → 老项目无标签，**不需要 bump `CatalogIndex.version`**）。
  `allTags` 汇总会话 + 项目；点行上的 badge 或顶部 chip 都是 `onTagToggle`。
- **会话按「生效标签」参与筛选**（`effectiveSessionTags`）：归属项目的会话继承项目标签，
  所以选一个项目标签就能把它名下**自身无标签**的会话一起收敛出来。继承是**只读派生**：
  不改 `session.tags`、不写 XML、会话行 badge 仍只显示自身标签；`_sessionList` 里
  `projectTagIndex(projects)` 只收录**侧栏当前渲染的活动项目** —— 项目已归档 / XML 缺失 /
  未同步时没有可继承的标签（与孤儿会话并进全局段同一口径）。
- **标签筛选隐藏项目后，它的会话会变「孤儿」**：`buildOrphanProjectSessions` 的
  `projectIds` 传的是**当前渲染的项目**（`taggedProjects`），所以被标签筛掉的项目
  其会话会带 `folder_off_outlined` 出现在全局段（tooltip 已同步成「已删除 / 未同步 /
  已归档 / 被标签筛选隐藏」）。这是刻意的，别改成传全量 `projects`（会话会凭空消失）。
- **「更多」菜单已删掉外部 md 段**（打开 md / 打开文件夹 / 输入文件路径 / 输入文件夹
  路径 / 重新扫描 / 关闭目录）：`_externalMenuActions` / `_onExternalMenu` /
  `_askExternalPath` 都删了。外部区入口现在只在**笔记列表上方**（`NoteList`），
  且只剩「打开 md 文件 / 打开文件夹 /（已开目录时）重新扫描·关闭目录」。
- **两处侧栏 Tab 的标签 chips 共用 `lib/ui/widgets/tag_filter_chip.dart` 的 `TagFilterChip`**：
  选中态 = **蓝底（`TagFilterChip.selectedColor` = `0xFF1976D2`）+ 白字 + `showCheckmark: false`**，
  不再靠全局 `chipTheme.selectedColor`（primary 14% 淡蓝）加对钩。改选中样式只改这一个
  组件，别在 `home_page` / `note_list` 里各写一份（会漂移）。会话/项目行上的 badge
  仍是 `_TagBadges`（自绘 Container，本来就没对钩）。
- **会话搜索框的语法说明在弹框里，不在 hintText**：`_showSidebarSearchSyntax`（
  `lib/ui/pages/home_page.dart`），入口是搜索框 `suffixIcon` 里的「?」按钮。
  测试 Key：`sidebar-search-syntax`（按钮）/ `sidebar-search-syntax-dialog` / `sidebar-search-syntax-close`。
  `suffixIcon` 放多个按钮要用 `Row(mainAxisSize: min)`，并给按钮挂 `_brandRowIconStyle`
  （28×28）—— 默认 48px 的 IconButton 会把 `isDense` 输入框撑高。样式与笔记 Tab
  搜索框对齐：`filled: true` + `fillColor: surfaceContainer` + `BorderSide.none`。
- **widget test 的 `find.byType(TextField).first` 不再是欢迎页输入**：会话 Tab 顶部
  多了搜索框（`Key('sidebar-search')`），它排在欢迎页 `InputArea` 之前。测试请用
  `Key('welcome-input')` + `find.descendant`（见 `home_template_dialog_test.dart`）。

## §34 笔记收纳箱 / 自动保存间隔 / 续判提示词

- **收纳箱只是 front-matter 里的 `folder` 字符串**，不是目录：别建文件夹、别把
  `folder` 加进同步清单（`lib/data/sync_repository.dart` 只搬会话/项目 XML）。
  列表分区在 `NoteList.build` 现算（置顶=未归箱的置顶 / 各箱 / 笔记=未归箱未置顶 /
  归档），**一篇只出现一次**；改分区规则时三处（含空态判断）一起看。
- **折叠状态持久化**：`SharedPreferences: notes_folders_collapsed`（StringList，
  存箱子名）。切 Tab 会重建 `NoteList`，内存态会丢，所以必须走 prefs。
- **`enterText` 后要先 `pump()` 再点按钮**：`NoteFolderRenameDialog` 的「保存」
  可用性由 `ValueListenableBuilder` 驱动，不重建一帧就点，`onPressed` 里读到的还是
  旧 controller 文本（会静默改名成原名字）。文件夹选择弹层的按钮直接读
  `_controller.text`，没这个问题。
- **列表是构造参数，不会随 AppState 自刷新**：`NoteList(notes: state.notes, ...)`
  必须由外层（`HomePage` / 测试里的 `ListenableBuilder`）在 `notifyListeners` 后重建，
  否则「归箱后行要换区」这类断言会看到旧 UI。
- **自动保存间隔是全局的**（`note_auto_save_seconds`，1–3600，默认 10）：内部笔记与
  外部 md 写回共用。写成 800ms 时代那种「很快落盘」的用例（如
  `external_doc_ui_test` 的写回等待）要按 10 秒预算轮询。
- **续判默认文案变了，但老 `config.json` 不会迁移**：`continue_prompt` 一直读用户
  配置，升级后仍是旧文案 —— 设置页的「设为默认自动续判提示词」按钮就是给用户手动
  同步用的，别再写「启动时比对默认值并覆盖」的逻辑（会吞掉用户自定义）。

## §35 模板系统提示词的两种模式（文本输入 / AI专长）

- **`systemPrompt` 是解析后的生效值，不是编辑中的草稿**：模板 XML 同时存
  `system_prompt`（保存时按当前模式算好）、`prompt_mode`、`manual_prompt`、
  `expertise_ids`。编辑页打开时手动框取 `manualPrompt`（旧档回退 `systemPrompt`），
  专长模式则把已选 id 映射回 badge；保存时再写回 `systemPrompt`。别让消费方
  自己判断 `prompt_mode` 再拼一次（创建会话 / 同步只读 `systemPrompt`）。
- **组合顺序只认专长库 `sort`**（同序号按 id）：用户在 UI 上的点击顺序存在
  `Set` 里、没有顺序语义，`composeExpertisePrompt` 内部重新排序。往库里加专长时
  只调 `sort` 就能改最终提示词顺序，不要改组合函数。
- **专长库缺失 = 空列表 + 空状态**：内置 asset 读失败返回 `[]`，模板页显示
  「暂无可用的 AI 专长。」。widget test 里可以直接
  `state.expertises = []` 构造空态（`AppState.load()` 会真的读内置 asset）。
- **专长改动走 `<root>/expertises.json`**：管理页把**整表**写回
  （`ExpertiseRepository.save(effective)`），同 id 覆盖、新 id 追加；被删的内置 id
  必须进 `deleted` 墓碑，否则下次 load 又会从内置库复活。内置 id 集合只在
  `AppState.refreshExpertises` 时通过 `ExpertiseRepository.loadBundled()` 算一次。
- **停用（`enabled=false`）不是删除**：停用项仍存于列表与用户文件里，但
  `SystemPromptConfig` 不展示、`composeExpertisePrompt` / `hasUsableExpertiseSelection`
  都跳过；保存校验用后者而不是 `selectedIds.isEmpty`（否则全选停用项会被误判可保存）。
- **旧版 id 靠 `aliases` 兼容**：内置库从细粒度改成领域级后，旧模板引用的
  `code_review` / `debugging` / `sql_data` 等只能通过 `Expertise.aliases` 命中
  （`composeExpertisePrompt` / `hasUsableExpertiseSelection` 都按本体 id 或别名匹配）。
  以后合并专长时必须把被合并的旧 id 挂到新专长的 `aliases` 上，否则旧模板会静默
  丢内容（未知 id 直接跳过）。
- **首页快捷配置不要求模板，但要求至少一个专长**：输入栏下区「项目文件夹」右侧是
  `ProviderPicker` / `ModelPicker` / `ReasoningToggles`（思考默认 on、强度默认 low），
  下方居中专长 badge 多选；未选专长发送会弹「选择专长 / 新建会话」，不要恢复旧
  「先选模板」逻辑。`ModelPicker` / `ReasoningToggles` 都是公共组件（聊天面板复用），
  改布局/菜单行为时两处一起看。首页专长 badge 用 `ExpertiseBadges(dense: true)`：
  背景/字号对齐「项目文件夹」胶囊，别再加边框或加粗。
- **复制提示词只写不读**：管理页用 `Clipboard.setData`（Android 上 `Clipboard.getData`
  会被逐应用权限挡掉，见 §27），详情弹层与行内图标共用同一份文案。
- **badge 视觉约定**：装在描边容器里（与提示词输入框同宽、同款 OutlineInputBorder），
  选中绿色填充 `#43A047`、白字、**无对勾图标**，badge 间距约 12px；改样式时同步
  `test/template_expertise_test.dart` 里的颜色断言。
- **切换模式不清数据**：模式与已选 id 都在父页面 state，`SystemPromptConfig`
  只做展示；文本控制器常驻，条件渲染 TextField 不会丢文本。
- **未选专长要拦住保存**：两个编辑入口（模板直接编辑页 / 向导第 2 步）各自校验，
  提示文案统一用 `SystemPromptConfig.emptySelectionText`。

## §36 CI 的 Flutter 版本必须与 `android/` 目录同版（gradle 9.1.0 / AGP 9.0.1 / KGP 2.3.20）

- **症状**：tag 推送后 Android job 在 `dev.flutter.flutter-gradle-plugin` 处失败，
  报 `Your project's Gradle version (9.1.0) is lower than Flutter's minimum supported
  version of 9.3.1`。这不是代码问题 —— 是 CI 上的 Flutter 涨到了 3.50.0，而
  `flutter-gradle-plugin` 的 `DependencyVersionChecker.kt` 有一套**最低版本硬校验**
  （低于 `error*Version` 直接抛异常，低于 `warn*Version` 只告警）：
  - Flutter **3.47.7**（本项目 `android/` 的实际基准，三个阈值正好取等）：
    Gradle warn 9.1.0 / error 8.14.0；AGP warn 9.0.1 / error 8.11.1；
    KGP warn 2.3.20 / error 2.2.20。
  - Flutter **3.50.0**：Gradle warn 9.5.0 / error **9.3.1**；AGP warn 9.3.1 /
    error **9.1.1**；KGP warn 2.4.20 / error **2.4.10**。
- **处理**：workflow 里 `subosito/flutter-action@v2` 由 `channel: stable` 改为
  **`flutter-version: '3.47.7'`**（三个构建 workflow 同值）。不要只加
  `--android-skip-build-dependency-validation` 绕过 —— 那会把校验关掉，
  真不兼容时炸在更深的编译期。
- **要升级 Flutter 时三处一起改**：workflow 的 `flutter-version`、
  `android/gradle/wrapper/gradle-wrapper.properties` 的 `distributionUrl`、
  `android/settings.gradle.kts` 的 AGP（`com.android.application`）与
  Kotlin（`org.jetbrains.kotlin.android`）版本；否则同一套 CI 立刻复现本坑。
- 想临时确认本地基线：`grep -n "Version(" \
  $FLUTTER_ROOT/packages/flutter_tools/gradle/src/main/kotlin/DependencyVersionChecker.kt`。

## §37 工具结果有两层截断，`max_chars` 不是最终上限

- **两层**：①工具自己（`read_file` 的 `max_chars`，默认 200000）；②
  `llm_api.ToolRegistry.maxResultCharacters`（默认 **24000**），`invoke()` 里对所有
  工具结果统一 `_truncate`。`AgentEngine` 走 `registry.invoke`，所以 ② 才是模型实际
  看到的天花板 —— 「20K 以上的文件读不全」就是这么来的，跟 `read_file` 无关。
- **改法**：`registry.resultCharacterLimits['read_file'] = kReadFileMaxResultChars`
  （240k，与批量预算对齐）。要放宽别的长输出工具（`shell` / `grep_file`）就在同一处
  加条目，别去动全局 `maxResultCharacters`（那会顺带放大所有闲聊型工具）。
- **不要**只在工具里调大 `max_chars` 就以为修好了：改动不生效，会浪费一整轮排查。

## §38 文件类工具是批量的，改它们时守住这几条

- 上限 `kToolMaxBatchItems = 20`（`file_ops.dart`），超限**直接 ERROR** 让模型分批 ——
  静默截断会让模型以为剩下的项也执行了。
- 单项参数（`path` / `path+content` / `source+destination` …）必须保留：`batchReport`
  在只有一项时**原样返回正文**，这是既有测试与人读日志的兼容点。
- `read_file` 的分页参数（`start_line`/`end_line`/`offset`）**只在单文件生效**，批量时
  带这些参数一律 ERROR（否则「20 个文件各自从 offset 起读」语义混乱）。
- 批量结果 `summary` 的失败判定是正文前缀 `ERROR` / `SKIPPED`：文件内容本身以
  `ERROR` 开头时统计会偏（只影响计数，不影响内容）。
- 批量 `read_file` 含图片时：`toolImagePaths` 会解析 `paths`，引擎必须把**所有**图片
  一次性交给 `_storeAttachments`（它按 `$messageId-$index` 命名，分批调用会撞名覆盖）；
  部分失败用 `ToolImageAttachment.notes` **追加**正文，别用 `error`（会替换掉整批正文）。

## §39 会话资源查看器（`SessionFilesView`）的三个坑

- **「代码」类文件默认不看（项目配置控制）**：`Project.showCodeFiles`（默认 false，
  存 `<show_code_files>` / `ProjectIndexEntry.show_code_files`，**不用抬
  `CatalogIndex.version`** —— 缺省值与旧语义一致）→ `SandboxRepository.scan(includeCode:)`
  过滤并记 `SandboxScan.skippedCodeCount`。资源视图、资源边栏、顶栏计数三处必须用
  同一个值（`_projectShowsCodeFiles(session)`）；store 里的项目改了开关后，
  `SessionFilesView.didUpdateWidget` 会帧后重扫。测试的 `buildState()` 默认
  `showCodeFiles: false`，靠 `plot.py` 断言的用例必须显式传 `showCodeFiles: true`。
- **能自动插入的边栏 (`embedded: true`) 与全页视图共用同一个 `SessionFilesView`**：
  区别只在头栏（无 `chat-view-back`，改标题 + `files-sidebar-close`）、条目单击行为
  （直接开预览弹窗，因为没有右预览栏）、工具条宽度（<`kFilesToolbarCompactWidth`
  收成 `files-mode-toggle` 单键）。别为边栏另写一份浏览逻辑；边栏宽度 / 挂不挂由
  `home_page` 的 `LayoutBuilder` 决定（主区 <`kFilesSidebarMinPanelWidth` 时不挂）。
- **进视图的扫描不在 build 里**：`initState` 只登记一个 post-frame 回调去
  `SandboxRepository.scan`，首帧是骨架屏。顶栏「资源 n」同理只读
  `SessionController.producedFileCount`，**任何在 build / didChangeDependencies 里
  同步遍历目录的写法都会让长会话列表掉帧**（设计文档 §12）。
- **widget 测试里“点卡片”必须多跑 400ms**：卡片同时绑了 `onTap` + `onDoubleTap`，
  双抢计时器（300ms）赢不了才会把事件派发给 `onTap` —— 只 `await tester.pump()`
  一下就去断言右栏元数据会看到 0 个匹配。正确写法：
  `await tester.tap(card); await tester.pump(const Duration(milliseconds: 400));`。
- **扫盘是真实 I/O**：测试里的 `await tester.runAsync(() => buildState())` 只搭好磁盘，
  视图自己的扫描仍要靠「假时钟 pump + runAsync 真实延时」交替推进
  （`pumpUntilFound`，GOTCHAS §14/§19）。另外卡片高度是
  `kFilesGridThumbHeight + 46` 算出来的，文字区必须用 `Expanded`——直接给裸 `Column`
  会「RenderFlex overflowed by 2.0 pixels」，一旦抛异常后面的 `find.text` 全变 0 匹配
  （看起来像功能坏了，其实是布局炸）。
- 分组计数是恒等式（`sum(group.count) == 条目数`）：改筛选时**不要**在 widget 里
  另算一套，去 `models/sandbox_file.dart` 改纯函数（不变量 33）。
- **内置播放不要再加播放器依赖**：视频/音频走的是**已有的** `webview_all`
  （`WebViewSession.create(mode: shared)` + `loadRequest(Uri.file(path))`，交给系统
  WebView 的原生播控）。widget 测试里 `WebViewPlatform.instance` 未注册 →
  `create()` 返回 null → 必须走「提示卡 + 外部打开」的退化分支（这正是断言点：
  不许崩、元数据仍可见）。真机注意：Linux 侧同样依赖 `libwebkit2gtk-4.1`
  （与网页搜索同一前提），缺 gstreamer 插件时某些编码放不出画面 —— 别改成
  「失败就整页报错」。
- **Linux 上「内嵌 WebView 播媒体」能把整个进程干掉**（不是 Dart 异常，抓不住）：
  WebKitGTK 在 `WebCore::GraphicsContextGLTextureMapperGBM::prepareForDisplay()` 里
  建 GBM EGL display，本机 `eglInitialize()` 返回 `EGL_NOT_INITIALIZED` 时它直接
  `abort()` —— 日志就是 `Could not create GBM EGL display: EGL_NOT_INITIALIZED.
  Aborting...` + `Lost connection to device`（NVIDIA 专有驱动 + mesa 无对应 DRI
  驱动的组合最容易中，`libEGL warning: pci id … driver (null)` 是同族信号）。
  两层防护，**改这块时别拆**：
  ① `linux/runner/main.cc` 启动时 `setenv(..., /*overwrite=*/0)` 四个开关
  （`WEBKIT_DISABLE_DMABUF_RENDERER` / `WEBKIT_DMABUF_RENDERER_DISABLE_GBM` /
  `WEBKIT_GST_DISABLE_GL_SINK` / `WEBKIT_WEBGL_DISABLE_GBM`）——实测前两个能挡下
  abort，网上常被推荐的 `WEBKIT_DISABLE_COMPOSITING_MODE` **挡不下**；
  ② `file_preview_stage.dart` 的「硬崩探针」`kMediaWebViewProbeKey`：建会话前置位、
  软失败与 `dispose` 清位 ⇒ 位残留 = 上次是硬崩 ⇒ 本次只给提示卡 +「重试内置播放」。
  另注：Linux 能不能真播出画面取决于系统 GStreamer 解码器（H.264/AAC 要
  `gstreamer1.0-libav`），缺了是黑屏而不是崩溃，属系统前提。
- **舞台正文必须有界 + 自带滚动**：覆盖层/弹窗把舞台放在 `Expanded` 里（**有界**高度），
  直接把 `markdownView()` / `SelectableText` 塞进去必炸
  `RenderFlex OVERFLOWING (Axis.vertical)`（长 md 必现）——
  正规写法 `SelectionArea → ConstrainedBox(maxHeight) → SingleChildScrollView → 正文`
  （compact 限 260，弹窗不限）。
- **Linux 播不出视频通常是系统缺解码器，不是 bug**：本机 `gst-inspect-1.0` 里
  `avdec_h264` / `vaapi*` / `openh264` **全部为空**（只剩 aacparse/h264 typefind）
  ⇒ WebKit 对 H.264/AAC 永远报 `MediaError.code = 4`。要真播得装
  `gstreamer1.0-libav`；本应用的做法是**说清楚 + 给出口**：`_startProbe` 回读媒体
  元素状态 → 失败卡 +「用系统播放器打开」（`openWithSystemDefault`，
  **绕开 `editorCommand`**：拿 `code --goto x.mp4` 开媒体只能算失败）。
  别再往这里加 `media_kit`/`video_player`；也别用 `editorCommand` 开媒体。
- **HTML5 视频的「全屏」按钮会把宿主窗口甩进全屏且没有退路**：WebKitGTK 的
  `enter-fullscreen` 默认处理就是 `gtk_window_fullscreen(宿主窗口)`，而 WebView 的尺寸
  仍由 Flutter 布局决定 ⇒ 「应用全屏了、视频一点没变大」，且 CSD 头栏在全屏态
  不显示窗口按钮 ⇒ 回不来。**别指望拦信号**：实测 `g_signal_connect("enter-fullscreen")`
  里 `g_signal_stop_emission_by_name()` **拦不住**（默认处理已跑）；
  有效的做法是 `linux/runner/my_application.cc` 的 `on_window_state_event`：
  看到 `GDK_WINDOW_STATE_FULLSCREEN` 落上就 `gtk_window_unfullscreen()`
  （视频仍会在自己的 WebView 区域内铺满，再点一次还原）。
  应用侧的放大/还原走 `_FilesOverlayState._maximized`（头栏
  `Key('files-overlay-maximize')` / 键盘 `F`；整屏态下 Esc 先还原再关窗）。
- **预览栏的舞台必须有界**：预览栏外层是 `SingleChildScrollView`（无界高度），
  `WebViewWidget` / `InteractiveViewer` 塞进去会炸 ——
  `FilePreviewStage.compact` 下按类型钉死高度（图 230 / 视频 200 / 音频 130），
  覆盖层在 `Expanded` 里才放开。

## §39.1 bwrap 二进制存在 ≠ 可用（`SkillScriptTool.supported`）

- `bwrap --unshare-all` 需要非特权 user namespace；Ubuntu 24.04 默认
  `kernel.apparmor_restrict_unprivileged_userns=1` 时 unshare 被拒，症状是脚本退出码 1、
  stderr `bwrap: loopback: Failed RTM_NEWADDR: Operation not permitted`（`unshare -n true`
  也同样「不允许的操作」）。
- `SkillScriptTool.supported`（`lib/skills/skill_script.dart`）因此改为**真探测一次并缓存**
  （`_probe`，`/bin/true` 跑通才算 supported），别再退回「看文件在不在」——否则候选目录会
  给出必然失败的 `script:` 能力，测试也会误认为脚本应成功。
- 沙箱/CI 里看到这条 stderr 属环境限制，不是脚本或执行器 bug。

## §40 扩展应用（MCP）：依赖、密钥与测试的坑

- **别拿一次 `curl` 失败当「没网」的结论**：本机 `HTTP(S)_PROXY=127.0.0.1:7890` 是活的，
  我第一次用 `ss -ltnp | grep ... | head` 看监听时被 `head` 截掉了那行，又赶上代理进程当时
  没接上，于是判成「装不到 `mcp_dart`」并写了一版自研 JSON-RPC 客户端（已删）。
  正确的判定：`curl -sS -m 20 -o /dev/null -w '%{http_code}' https://pub.dev/api/packages/<pkg>`
  + `ss -ltn | grep <port>`（**不要**加 head），必要时再 `env -u HTTPS_PROXY curl` 试直连。
- **协议只在 `lib/agent/mcp/mcp_client.dart` 里碰 `mcp_dart`**：它把 SDK 收窄成 `McpSession`
  门面（`listTools/callTool/ping/close/isClosed/serverName/pid`）。上层（hub、页面、存档）
  一律用门面与 `Map<String, Object?>`，别到处 `import 'package:mcp_dart/...'` —— 换版本时
  只有一个文件要动。`stderrMode` 必须是 `normal`（默认 `inheritStdio` 会把 server 噪声直接
  打进我们的控制台，且拿不到 stderr 做诊断）。
- **`mcp_dart` 不暴露子进程 pid**（只写它自己的日志）⇒ 详情状态条不显示 PID；
  「残留进程检出/清理」要另做（扫进程表或自己记账），别假装拿到了。
- SDK 会先探 `server/discover`（新协议）再回落老 `initialize`：**别**为了「简单」把
  `protocol` 钉死成某一个版本，现网大量 stdio server 还是 2024/2025 流程。
  server 反向请求（sampling / elicitation / roots）由 SDK 自己回 method-not-found，
  我们注册空 `ClientCapabilities` 即可 —— 不要手写协议去回 -32601（那版代码就是这么来的）。
- **单测别起真进程**：注入点是 `ExtensionHub.sessionFactory`，返回一个实现 `McpSession` 的
  假会话即可（`test/extension_hub_test.dart` 的 `_FakeSession`）。真链路只留一条集成用例：
  用 python 写个百来行的假 MCP server 交给 `openStdioSession` 跑（找不到 python3 就 skip），
  它同时验到「密钥进了子进程 env」与「结果文本被脱敏」。
  用完必须 `await hub.disconnect(app)`，否则 5 分钟的空闲回收 Timer 触发
  「A Timer is still pending even after the widget tree was disposed」把用例判失败。
- 测这一页要 `tester.view.physicalSize = Size(1600, 1200)`（双栏断点 1100），否则详情不渲染；
  点「同步工具清单 / 保存」这类走真实 I/O 的按钮必须**交替推进** `pump(Duration)` +
  `runAsync(Future.delayed)`（§14 同一坑），只用 `pumpAndSettle` 会停在加载态。
- 审批下拉只写「N 级」+ Tooltip：把「2 · 普通/自动审批」塞进 116px 的下拉会 RenderFlex 溢出
  （第一版就炸在这）。
- 「已配置」判定用 `slotValueIsConfigured`（去空白非空），不要用「键存在」——空串会换来一次
  难排查的外部 401。

### §40 追加（E2/E3 实现时踩到的）

- **远程 MCP 用 Streamable HTTP 优先、legacy SSE 回落**：SDK 的 `StreamableHttpClientTransport`
  可以吃 `application/json` 响应（不必 SSE）；本地测试用 `HttpServer` 直接回 JSON-RPC 就行
  （通知回 202、GET 回 405、未知 method 回 -32601 即可走完 `server/discover` 回落）。
  `SseClientTransport` 已标 `@Deprecated`，用它的两行都要 `// ignore: deprecated_member_use`。
- **URL 模板里的 `{param}` 要分两段替换**：path 段用 path 参数（`Uri.encodeComponent`，`/` 也编码），
  查询串里的 `?lang={lang}` 用 query 参数（`Uri.encodeQueryComponent`）。只在整串上替换会把
  `?lang={lang}` 当成「路径占位没有取值」报错（第一版就是这样挂的）。
- **手工拼 URL 模板时别用 `Uri.replace(queryParameters:)`**：它会把 `${VAR}` 的 `{` `}` 百分号编码，
  `scanVarRefs` 就扫不到了（`mcp.json` 导入的查询串改写就是手工拼串保字面量）。
- **`ListTile` / `CheckboxListTile` 不能直接放有背景色的 `Container`**：debug 断言
  「ListTile background color or ink splashes may be invisible」——里面套一层
  `Material(color: Colors.transparent)`。导入向导的预览卡片踩过一次。
- **`ExtensionToolState.name` 不是 final**（HTTP 封装接口名要在编辑器里改）；改之前是 final，
  编辑器里一赋值就 `assignment_to_final`。
- **`extensions_page.dart` 里同形方法结尾有两处**（`_promptSlotName` / `_askEnvName` 都是
  `if (ok != true) return null; return controller.text.trim().toUpperCase(); } }`）：用 `edit_file`
  锚定尾部插入新方法时选错了会把方法插进 `ExtensionDetailView`（`setState` / `_draft` 全红）。
  插大段方法时锚点带上方法名。
- 测试：远程传输用 `test/mcp_remote_test.dart` 的真 `HttpServer`；hub 的 HTTP 封装用本地
  `HttpServer` 验 Header / 路径编码 / body 合并 / 结果脱敏；导入用纯逻辑
  `test/mcp_import_test.dart` + 页面级 `extensions_page_test.dart` 一例。

- **二进制响应的判据别用 `contains('xml')`**：xlsx 的 MIME 是
  `application/vnd.openxmlformats-officedocument.spreadsheetml.sheet`，里面有 `openxmlformats`
  ⇒ 会被误判成「文本 XML」。要用精确/后缀匹配（`startsWith('text/')`、`== application/xml`、
  `endsWith('+xml')` 等）。`_callHttp` 里这一条踩过一次（导出 XLSX 回了一堆乱码）。
- **从接入文档解析时的主机标签**：`api.demo.com` 首段是 `api`（通用词），槽位名要跳过
  `api/www/mcp/open/app/rest/v1/gateway/gw` 再取下一段（→ `DEMO_API_KEY`）；
  `问卷web` 的 ascii 部分是 `web`（也通用）⇒ slug 退到主机首段（`qua`）。
- 测解析器时**直接贴用户给的那份文档原文**当 fixture（`test/http_api_doc_import_test.dart`）——
  比手写「理想格式」有用：真实文档有「第一步（必做）」、中文括注、`典型流程` 里的裸写 URL
  （没有 method，不能被当成端点）、`body: 上面…的响应体`（不是 JSON，不能生成 body 参数）。
- **「带背景色的 Container 里别放 ListTile 家族」要当硬规矩**：`SwitchListTile.adaptive`
  也算。同一个断言在本页踩过三次：mcp.json 导入预览（CheckboxListTile）、HTTP 封装接口卡
  的「启用」开关、编辑器槽位行的「密钥/必需」开关。修法：套 `Material(color: transparent)`
  或直接换成 `Row(Text + Switch/Checkbox)`（后者还更省宽度）；回归用例
  `extensions_page_test.dart` 的「一键填充后不报错」会在 640 宽窗口里检查 `takeException()`。
- **编辑器里的行不要用「固定像素宽 + 下拉框 + 图标」拼死宽度**：窗口窄一点就
  `RenderFlex overflowed by 11/0.86/19 pixels`。接口卡头行 / 参数行全部改成
  `Expanded(flex:)` 吃弹性宽度，`DropdownButtonFormField` 加 `isExpanded: true`，
  图标按钮 `visualDensity: compact + constraints.tightFor(32,32)`。

- **接线漏一整行：`AppState.controllerFor` 没给 `SessionController.extensions` 赋值** ⇒
  `AgentEngine.extensions == null` ⇒ 会话 `<tools>` 里勾了扩展工具模型也看不到、不会调用
  （用户实测「扩展应用:问卷web, 列出所有问卷」没有 tool_call）。E1–E3 的测试都只测了
  `hub.buildTools(...)` 与页面，**没测过「会话发一轮 → 模型收到 tools → 调扩展」的整条链**。
  回归用例 `test/session_extension_wiring_test.dart`：本地 `HttpServer` 同时演假 OpenAI
  （`/v1/chat/completions` SSE，第一轮回 tool_calls、第二轮回最终文本）与假问卷 API，
  `controllerFor(session.id)` 后直接 `controller.send(...)`，断言 `controller.extensions != null`、
  请求 `tools` 里有扩展工具、扩展被真的 HTTP 调用（带注入的 `X-API-Key`）、工具结果回给模型。
  两个测试坑：① `test/session_extension_wiring_test.dart` **不能**调
  `TestWidgetsFlutterBinding.ensureInitialized()`（它把 `HttpOverrides.global` 换成假客户端，
  真实请求全 400）；② `HttpResponse.write` 写中文要先 `add(utf8.encode(...))`（否则
  `Invalid argument (string): Contains invalid characters`）。

- **HTTP API 响应里的图片 URL 要宿主下载，别让模型自己抓**：`_callHttp` 的 JSON 图片结果
  （`extractHttpImageRefs`）自动/按 `imageResultPaths` 下载进 `downloads/` 并进图像 outbox；
  SSRF 规则 = allowlist 内主机放行（本地测试服务器靠这个），其余拒绝 loopback/私网/link-local。
  自动识别里只有 `image/b64_json/...` 字段名或**带图片扩展名的 URL** 才收，普通 `url` 字段
  （如 `/items/1`）不能误抓。多图落盘文件名靠 `_saveBinaryResponse` 的 `seq` 去重。
- **HTTP 封装 body 的嵌套对象/数组不能当 string 参数**：模型传 JSON 字符串或宿主 `jsonEncode`
  成字符串都会让接口报 `Input should be a valid dictionary`（万相/千问图像接口的 `input` /
  `parameters`）。参数类型必须是 `object` / `array`（`isJsonContainerParamType`），schema 要
  带 `additionalProperties` / `items`，`_coerceJsonContainer` 负责原样保留或把 JSON 字符串解析回
  对象；接入文档导入时嵌套示例必须识别成 object/array，不能一律归 string。旧扩展已存的
  string 类型不会自动迁移，需改类型或重新导入。

- **登录 shell 会重排 PATH，别把「PATH 前置内置 Python」当唯一手段**：默认 shell 预设是
  `/bin/bash -lc`，profile（`/etc/profile`、`/etc/profile.d`、`~/.profile`…）会重设或前置 PATH
  （实测本机 `bash -lc` 把 `~/.local/bin` 提到了注入 PATH 之前）。做法：`_ShellTool.call` 里
  既在 env 的 PATH 前置包装器目录，又在 POSIX bash 类 shell 的命令前再 `export PATH=…`；
  外加把 Python 绝对路径写进 shell description 与「运行环境」段兜底。
- **Windows 内置 Python 只有 `python.exe`，没有 `python3`**：shell 说明按平台写命令名
  （`pythonCommandName`：Windows `python` / 其他 `python3`），并在数据根生成
  python/python3/pip/pip3 包装器（`ensurePythonCommandShims`）避免模型写 `python3` 直接 command not found。
- **扩展脚本的 stdout 协议不能被日志污染**：脚本里 `print()` 调试会破坏 JSON 解析
  （`preprocess` 严格要求 `{"arguments": {...}}`）；提示词里要求调试写 stderr。
  宿主一律按 stdout 解析、stderr 进失败原因，输出先 `redactSecrets` 再回模型/入日志。
