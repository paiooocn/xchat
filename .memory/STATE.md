# STATE — 进度交接

## 2026-12-31 · v0.14.0 · 智能体与真实网页读取（源码版本）

- 版号 `0.14.0+1`，与 `lib/core/app_version.dart` 同步。智能体设计与实现详见 `AGENT_DESIGN.md`、`AGENT_PROGRESS.md` 及 `docs/AGENT_DESIGN_ACCEPTANCE.md`。
- 包括角色提示词/决策、能力依赖与证据闭环、会话树全貌、完成报告计时，以及真正的离屏 WebView 网页正文读取。使用与限制见 `docs/AGENT_OVERVIEW.md`、`docs/AGENT_CAPABILITY_PIPELINE.md`、`docs/WEBVIEW_FETCH.md`。
- 本次仅整理并同步源码版本，不另行测试、打包或创建标签；历史验证结果保留在各验收文档，非本次发版重新运行。

## 2026-12-31 · 智能体 · 能力补充兜底 S1（当时的未提交过程记录）

- 智能体功能的进度与设计以 `AGENT_PROGRESS.md` / `AGENT_DESIGN.md` 为准（本索引此前未登记）。
- 本轮：工作会话补能力统一为 `request_capabilities`（`lib/agent/workspace/task_manager.dart` 的 `TaskManager._run`），
  千问只做复核不再做门禁、决策不可用直接放行；申请与 `set_phase` 不再扣 `usedCalls`；
  `Planning.explainMissing` / `Planning.nearest`（`lib/agent/workspace/planning.dart`）解释未命中并给相近候选；
  删除 `capability_grants.dart` 与 `AgentStore.grant`。
- 测试：`test/agent_work_files_test.dart`、`test/agent_phase_decision_test.dart`（新增 2 例）；analyze 无问题。
  bwrap 相关脚本断言在本沙箱无法执行（环境限制）。
- 下一步：S2 `list_capabilities` + schema 去 enum；S3 `capability_gap` 事件、范围放开回路、首阶段决策并集。

## 2026-12-18 · v0.10.17 · Bing 搜索与 Edge 对照

- `WebViewExtractor` 与 `BingSearch` 在独立 WebView 中提交 Bing 首页表单并逐页核对原词。
  `web_search` 的可选参数 `engine` 可锁定已启用的引擎。行为和配置见 `DESIGN.md` §19.2。
- Linux WebKitGTK 实测「2027年春节海边旅行推荐」，与普通 Edge 临时配置对比前 10 条
  链接及顺序全部一致，1 条标题截断不同。另一条平潭自驾查询有 8 个共同链接。
  独立会话的排序可能不同，尚未验证其他平台。
- 升版前搜索相关测试 63 项通过，改动文件静态分析通过，已刷新 MAP。
  版号更新为 `0.10.17+1`，按要求未重跑测试、未打标签。

## 2026-12-18 · v0.10.16：MCP（本地 / 远程）提示词导入部署 + 生成导入提示词的系统提示词

- 版号 `pubspec.yaml` / `lib/core/app_version.dart` → **0.10.16+1**（未跑测试、未提交）。
- **MCP 提示词导入**（`lib/models/mcp_config_import.dart`）：
  - 新增 `kMcpStdioAgentPromptExample` / `kMcpStdioAgentPrompt`（本地 stdio：command/args/env，
    密钥写在 env 或 args `--key=…`，占位符 `REPLACE_WITH_…`）与
    `kMcpRemoteAgentPromptExample` / `kMcpRemoteAgentPrompt`（远程：url/headers，密钥写在 headers
    或查询串）；两段提示词各自内嵌一份能被 `parseMcpJson` 一次解析成功的示例 JSON。
  - `parseMcpJson` 容错：新增 `_jsonCandidates` / `_balancedBraceEnd`，支持 Agent 常见输出
    （Markdown 代码围栏、前后带解释文字的 JSON 块，含 `mcpServers` 的候选优先）。
- **部署**（`lib/ui/pages/extensions_page.dart` `_McpImportDialog`）：
  - 弹窗新增「查看给 Agent 的编写提示词」（`mcp-prompt-open`）与「导入并部署」
    （`mcp-import-deploy`）：逐个 `createExtension` → 写保管库密钥 → `hub.syncTools` →
    把同步到的工具全部 `enabled=true` → `state.touchExtensions()`；失败收集为
    「部署失败：…（定义已创建，可在详情页点同步工具清单重试）」。原「导入所选」保持只建定义。
- **提示词弹窗 / 入口**（`lib/ui/pages/extensions_page.dart`）：
  - 顶栏单个 HTTP 提示词图标按钮改为提示词菜单 `extension-prompt-menu`（HTTP API 接入文档 /
    本地 MCP / 远程 MCP / 生成导入提示词的系统提示词）。
  - 抽出共用 `_PromptTextPanel`；`showHttpApiDocAgentPromptDialog` key 不变；
    新增 `showMcpAgentPromptDialog(initialKind:)`（`mcp-prompt-dialog` / `mcp-prompt-tab-stdio` /
    `mcp-prompt-tab-remote` / `mcp-prompt-text` / `mcp-prompt-copy` / `mcp-prompt-close`）
    与 `showExtensionImportSystemPromptDialog`（`ext-import-system-prompt-*`）。
- **系统提示词**（新增 `lib/models/extension_import_prompt.dart`）：
  `kExtensionAgentImportSystemPrompt` —— 设为会话系统提示词后描述目标服务，Agent 判定类型
  （本地 MCP / 远程 MCP / HTTP API）并按三类导入格式规范输出可复制给另一 Agent 的「目标提示词」；
  格式规范与 `parseMcpJson` / `parseHttpApiDoc` 逐条对齐（改动解析规则时需三处同步）。
- 测试：`test/mcp_import_test.dart` +（围栏/前后文字容错 2 例 + 两段提示词示例解析 2 例）；
  `test/extensions_page_test.dart` 更新 HTTP 提示词入口为菜单，新增 3 例（MCP 提示词两 Tab 查看/复制、
  系统提示词查看/复制、MCP 导入弹窗打开提示词 + 「导入并部署」用 `_FakeSession` 验证工具同步并启用）。
- 文档：`FEATURES.md` §7 扩展应用行、`docs/EXTENSION_APPS_DESIGN.md` §4.6。
- **怎么验证（待用户执行）**：
  `flutter analyze --no-pub lib test`；
  `flutter test --no-pub test/mcp_import_test.dart test/extensions_page_test.dart
  test/http_api_doc_import_test.dart test/app_version_test.dart`；
  `dart run tool/gen_memory_index.dart`（新增 `extension_import_prompt.dart` 等符号，刷新 MAP.yaml）；
  真机：扩展页顶栏提示词菜单 → 本地/远程 MCP 提示词复制给 Agent → 输出贴进「从 MCP 配置导入」→
  「导入并部署」应连接 server、同步并按启用全部工具；系统提示词设为会话系统提示词后描述目标服务
  应输出对应类型的「目标提示词」。
- **遗留 / 注意**：「导入并部署」依赖本机命令（npx/uvx）与网络，失败不删定义；`.memory/MAP.yaml`
  未刷新（需跑生成器）；`.memory/ARCHITECTURE.md` 未改（仅新增纯常量文件与提示词菜单）。
- **追加（同日）**：`extensions_page_test` 的「导入并部署」用例原来用固定 `tapIO`（12 轮）
  等不到链式真实 I/O（建扩展 → 写保管库 → 同步工具 → 写盘）完成就断言 → 改为按结果轮询
  （最多 40 轮 pump + `runAsync` 短延迟，见到工具 enabled 即停）。已跑：
  `flutter test --no-pub test/mcp_import_test.dart test/extensions_page_test.dart
  test/http_api_doc_import_test.dart test/app_version_test.dart` → **33/33 通过**；
  `flutter analyze --no-pub`（改动的 5 个文件）→ No issues found。

## 2026-12-18 · v0.10.15：http_api 脚本化工具 + 会话优先内置 Python

- 版号 `pubspec.yaml` / `lib/core/app_version.dart` → **0.10.15+1**（未提交、未打标签、未推送）。
- **A. 脚本化 HTTP 接口**（用户拍板 A1–A10，A6 都跟随工具审批等级）：
  - 模型：`ExtensionToolState` 新增 `execMode`（`http`/`preprocess`/`script`）、`scriptFile`、`preprocess`、
    不落盘的 `suggestScript`；`extensionToolModelDescription` 加执行方式 / 预处理说明。
  - 纯逻辑 `lib/models/extension_script.dart`：脚本文件名派生、`xchat_api.py` helper（stdlib-only）、
    stdin/stdout 协议解析（preprocess `{"arguments":{...}}`；script `{"text","images","files"}`）、
    `extensionScriptEnvVars`、`httpScriptToolAgentPrompt`（复制给 Agent 写脚本的提示词）。
  - 运行时：`lib/agent/mcp/extension_script_runner.dart`（Process.start Python，stdin JSON，超时杀进程）；
    `ExtensionHub._callHttpScript`（preprocess → 仍走 `_callHttp` 构建/allowlist/发请求；
    script → helper 直调，图片进 `addImages`，files 存 `downloads/`；输出脱敏 + 截断）；
    `buildTools` 新增 pythonRuntime/proxy/pip 配置参数，`AgentEngine` 传入。
  - 存储：`AppPaths.extensionScriptsDir/extensionScriptDir/extensionScriptLibDir`；
    `ExtensionRepository` 新增 readScript/saveScript/loadScripts/deleteScripts/ensureScriptLib，
    `scanLeaks` 扫脚本目录；`extensionExportPayload(apps, scripts: …)` 导出带脚本；
    `AppState.deleteExtension` 删脚本目录。
  - 导入：`parseHttpApiDoc` 解析接口行下 `预处理：`（→ `execMode=preprocess` / `preprocess` 文本）+
    关键词启发式 `suggestScript`；`kHttpApiDocAgentPrompt` 加「预处理」行约定；
    导入预览显示执行方式 / 建议脚本 / 预处理说明。
  - UI `lib/ui/pages/extensions_page.dart`：接口卡新增 执行方式下拉 / 预处理说明；
    `preprocess|script` 时显示脚本区（编辑脚本弹窗 `_ScriptEditorDialog`：脚本正文、测试参数 JSON、
    AI 生成草稿（`lib/llm/extension_script_assistant.dart` 用 `appFeatureTarget`）、测试运行
    （`runExtensionScript` + 解析输出）、复制给 Agent 的脚本编写提示词）；编辑器保存时写脚本文件。
  - A10：先只实现 Python 执行器；`extension_script_runner.dart` 已把执行器隔离成一层，
    后续要接 Lua 执行器只需在这里加分支（协议/UI 不变）；移动端无内置 Python ⇒ 脚本工具不注入。
- **B. 会话优先内置 Python**（B1–B6，B3 不加 `run_python`、B6 不改默认工具）：
  - `lib/core/python_runtime.dart`：`pythonCommandName`、`agentRuntimeEnvironmentNote`（运行环境段）、
    `ensurePythonCommandShims`（`<root>/runtime/pybin/{python,python3,pip,pip3}` 包装器）、
    `pythonInterpreterWarning`（命令里用非选定解释器的绝对路径时纠偏）。
  - `AgentEngine`：每轮定位一次 python 并传给 BuiltinTools/ExtensionHub；
    **仅当会话启用 shell 且桌面端**时把运行环境段经 `buildChatMessages(systemNote:)` 动态追加到
    system 消息（不写回会话 XML）。
  - `_ShellTool`：description 的 Python 段前置（Windows 写 `python`）；call 里写包装器 + env PATH
    前置 + POSIX 登录 shell 命令前 `export PATH=…`；结果头附纠偏提示行。
- **追加（同日）**：`lib/ui/pages/pip_packages_page.dart` 新增卡片「Agent 会话里的 Python 提示（运行环境）」：
  说明「启用 shell + 桌面端才注入 / 不开 shell 不注入 / 每轮动态生成、不写回会话 XML」，
  并用 `agentRuntimeEnvironmentNote(python: _runtime, isWindows: Platform.isWindows)` 原样展示当前注入内容
  （`Key('pip-agent-env-note')`），另注明 shell PATH 包装器目录前置。`flutter analyze --no-pub lib test` → No issues found。
- **未做 / 注意**：已跑 `flutter analyze --no-pub lib test` → **No issues found**（修掉 1 warning
  unawaited_return_in_try_block、2 info 字符串多余转义、2 info use_build_context_synchronously）；
  未跑 `flutter test`；未加新测试；
  旧已保存扩展的接口默认 `execMode=http` 不受影响；脚本化接口在移动端不注入；
  脚本里打印到 stdout 会破坏协议（提示词要求调试走 stderr）。
- **怎么验证（待用户执行）**：
  `flutter analyze --no-pub lib test`；`flutter test --no-pub test/extension_app_test.dart
  test/extension_http_test.dart test/extension_hub_test.dart test/extensions_page_test.dart
  test/http_api_doc_import_test.dart test/python_runtime_test.dart test/app_version_test.dart`；
  `dart run tool/gen_memory_index.dart`；真机：扩展编辑器给接口选 preprocess/script → 写/生成脚本 →
  测试运行 → 会话工具表勾选该扩展 → 调用；会话启用 shell 后问模型用哪个 python（应为内置路径）。

## 2026-12-18 · 设计讨论（未实现）：http_api 脚本化工具（预处理 / 多步调用）

- 需求（用户）：http_api 输入需要预处理时 agent 还得现写脚本；希望导入接口文档阶段就考虑，
  部分工具能通过脚本调用 API（程序自带内置 Python）。**只讨论方案、不实现**。
- 方案结论（待用户拍板，未落任何代码）：
  - 缺口：现有 httpApi 工具 = 单次请求（`buildHttpRequestSpec` → `_callHttp`），缺输入派生
    （文件→base64、签名、嵌套 body）、多步流程（上传→提交→轮询→下载）、输出加工；agent
    现写脚本走 `shell` 拿不到槽位密钥、不复用、无审批/脱敏记录。
  - 推荐：`ExtensionToolState` 加执行方式 `http`（不变）/`preprocess`（脚本只产出请求片段，
    宿主照旧校验 allowlist(I6)、发请求、处理二进制/图片/脱敏）/`script`（脚本直调，多步；
    配 stdlib-only helper 模块，读 env 的 base/鉴权/允许主机）。脚本 stdin JSON 传参、
    stdout JSON 协议、stderr 进失败信息、超时杀进程、输出过 `redactSecrets`+截断；
    模型 schema 仍用 `HttpParamSpec` 参数表（鉴权字段照旧剔除）；解释器复用
    `PythonRuntimeLocator`/`childEnvironment()`。
  - 导入阶段：文档格式加可选 `预处理：` 行 + 关键词启发式「建议脚本执行」徽标；
    `preprocessNote` 同时进工具 description；更新 `kHttpApiDocAgentPrompt`，新增
    `kHttpScriptToolAgentPrompt`（复制给 Agent 写脚本，与现有文档提示词同构）；不在解析器里
    调 LLM 生成代码。
  - 脚本落盘 `<root>/extensions/scripts/<appId>/<tool>.py`，apps.json 只记
    `exec`/`script`/`preprocess`；导出带脚本、`scanLeaks` 扫 scripts 目录；移动端无内置
    Python ⇒ 脚本模式工具不注入（同 stdio MCP 口径）。
  - 分期：S1 模型/导入提示/编辑器字段 → S2 `preprocess` 运行时 → S3 `script` 运行时；
    Dart 内建简单变换（body 嵌套 target / 文件 base64）列为可选后置。
  - 待拍板：是否两档都做、`预处理：` 文档约定行、B2 allowlist 强制程度、脚本生成入口、
    审批默认等级（B1=2 / B2=3）、导出与自检、移动端处理。
- 追加讨论（同日）：会话里如何让 LLM 优先用内置 Python（未实现）。
  - 现状：只有 `shell` 工具 description 末尾提了一句「可用 Python 3（内置，绝对路径…）」；
    系统提示词里没有任何运行环境信息；`kDefaultExpertiseTools` 不含 `shell`。
  - 机制风险：默认 shell 是 `/bin/bash -lc`（登录 shell），profile 会重排/前置 PATH
    （实测本机 `bash -lc` 把 `~/.local/bin` 排到注入 PATH 前）→ PATH 前置不保证；
    Windows 内置 runtime 是 `python.exe`，工具说明却写 `python3`。
  - 建议：①`AgentEngine.run` 里动态注入一段「运行环境」进 system 消息（不落盘，含内置
    python 绝对路径 / `python3`（Win `python`）/ pip 包目录 / 优先内置）；②shell description
    把 python 段前置；③机制兜底：默认 bash 改 `-c` 或在命令外包 `export PATH=…`、
    生成 `<root>/runtime/bin` wrapper、可选新增 `run_python` 工具（直接 Process.start 绝对
    解释器）；④结果头部纠偏提示（实际命中非内置解释器时）。

## 2026-12-10 · release: v0.10.9

- 版号 `dist/bump_version.sh -m 0.10.9 -c` → **0.10.9+1**（`pubspec.yaml` +
  `lib/core/app_version.dart`）。
- 本批含：边栏「最近会话」下拉菜单（数量可配 `recent_session_count`，默认 5）+
  最近会话 / 会话页顶栏标题统一为 `{会话标题} - {项目}`（全局会话仅标题）。
- 已提交、打 annotated tag `v0.10.9` 并推送 `origin main` + tag
  （tag 推送触发 android / linux-deb / windows 三个 build workflow 与 `publish-gitcode`）。

## 2026-12-10 · 最近会话 / 会话页顶栏标题改为 `{会话标题} - {项目}`

- `lib/ui/pages/home_page.dart` 新增顶层函数 `sessionDisplayTitle(session, state,
  {unnamed})`：归属项目的会话 = `{会话标题} - {项目名}`（`AppState.projectById`，
  项目不存在 / 名字为空 / 无项目 → 只显示标题 = 全局会话口径；标题为空用 `unnamed`）。
- 应用点：`_RecentSessionTile`（新增 `title` 入参，由 `_sessionList` 传
  `sessionDisplayTitle(session, context.read<AppState>())`）、`_Header` 首行标题
  （`context.watch<AppState>()`，对项目改名即时生效）、`_MobileChatPageState` AppBar
  标题（普通会话 `unnamed: '会话'` / 任务列表 `unnamed: '任务式会话'`）。
- 未改：侧栏会话行（`_SessionTile`）、任务会话里的 `TaskChatHeader`、侧栏「更多操作」
  里的重命名提示等。
- `FEATURES.md`（聊天面板行 / 最近会话行）、`.memory/STATE.md`。
- 验证：`flutter analyze --no-pub lib test`；`flutter test --no-pub
  test/sidebar_search_test.dart test/sidebar_batch_archive_test.dart
  test/home_flow_test.dart test/mobile_home_test.dart`；真机：项目会话在最近会话与会话页
  顶栏显示「标题 - 项目」，全局会话只显示标题。

## 2026-12-10 · 边栏「最近会话」下拉菜单（全局会话上方，数量可配）

- **需求**：边栏「全局会话」上方加「最近会话」下拉菜单（ExpansionTile，默认折叠），
  链接最近使用的 n 个会话（全局 / 项目会话都算），默认 5 个、设置页可改；
  每行**只有工作状态 + 点击打开会话**，不开放更多操作 / 批量归档。
- 做了什么：
  - `lib/models/app_config.dart`：`kDefaultRecentSessionCount = 5`（min 0 / max 50）+
    `AppConfig.recentSessionCount`（JSON `recent_session_count`，clamp 0–50）。
  - `lib/ui/pages/settings_page.dart`：「默认参数」新增「侧栏「最近会话」数量（0=不显示）」
    输入框（`_recentSessions` 控制器，`_save` 写回并 clamp）。
  - `lib/ui/pages/home_page.dart`：`_Sidebar` 新增 `recentSessionCount`（两个调用点传
    `state.config.recentSessionCount`）；`_sessionList` 在全局会话 `ExpansionTile`
    之前插入「最近会话」`ExpansionTile`（`PageStorageKey('sidebar-recent-sessions')`，
    折叠列表来自 `taggedSessions` 按 `updatedAt` 倒序取 n；搜索激活或无会话时不显示）。
    新增 `_RecentSessionTile`（键 `recent-session-<id>`：运行中转圈 / 空闲对话图标 +
    Tooltip「正在工作 / 空闲」+ 标题，仅 `onTap` → `onSelect`；无菜单 / 无复选框 / 无标签）。
  - `FEATURES.md`：§7 新增「最近会话」行；顺手修正扩展应用行里过时的
    「模板页/向导的扩展应用工具分组」文案。
- **怎么验证**：`flutter analyze --no-pub lib test`；`flutter test --no-pub
  test/sidebar_search_test.dart test/sidebar_batch_archive_test.dart
  test/home_flow_test.dart test/home_quick_config_test.dart`；
  真机：有会话时边栏全局会话上方出现「最近会话 ▾」→ 展开看到最近 n 个（跨项目），
  运行中的行是转圈；设置页改数量为 0 后该下拉消失。
- **下一步 / 遗留**：未改版号、未提交；折叠状态不持久化（PageStorageKey 仅页面内保持）；
  展开某行后不会自动收起列表；「最近使用」按 `updatedAt`（不是「最后打开」时间）。

## 2026-12-10 · 扩展应用工具只能从会话页选（移出模板页 / 设置页的选择区）

- **规则**：扩展应用（外部 API / MCP）提供的工具**只**从会话页「扩展应用」胶囊或
  「更多操作 → 扩展应用工具」里选；模板页、模板向导、设置页「首页专长会话工具」
  的工具选择区**只列内置工具**（`BuiltinTools.descriptions`）。
- 改了什么：
  - `lib/ui/pages/templates_page.dart`：删掉「扩展应用工具」分组与 `_extensionToolNames`。
  - `lib/ui/pages/template_wizard_page.dart`：同上（`_buildParams` 里的扩展工具组 + helper）。
  - `lib/ui/pages/settings_page.dart`：`_expertiseToolsPicker` 的候选改为
    `BuiltinTools.descriptions`（引入 `agent/tools/builtin_tools.dart`）。
  - `lib/ui/pages/home_page.dart`：`_startSession` 的 `tools:` 再按
    `BuiltinTools.descriptions.containsKey` 过滤一遍（即使 config 被人手改了带扩展名，
    首页会话也不带上扩展工具）。
  - `lib/state/app_state.dart`：`agentToolCatalog` 注释更新（现仅目录查询用，
    模板/向导/设置页不再用它）。`extension_hub` 的会话级入口不变。
  - `FEATURES.md`（设置页行加「只列内置工具」）。
- **怎么验证**：`flutter analyze --no-pub lib test`；`flutter test --no-pub
  test/extensions_page_test.dart test/home_quick_config_test.dart`；
  真机：有已启用扩展应用工具时，模板编辑页 / 模板向导 / 设置页都只看到 17 个内置工具；
  会话页「扩展应用」与「更多操作 → 扩展应用工具」仍能勾选扩展工具。
- **遗留**：旧模板里已勾过的扩展工具名保留在模板 `<tools>`（不主动清理，向导里看不到）。

## 2026-12-10 · v0.10.8：移动端顶栏「资源」入口 + 首页专长会话工具可配

- 版号 `dist/bump_version.sh -m 0.10.8 -c` → **0.10.8+1**（`pubspec.yaml` + `lib/core/app_version.dart`）。
- **移动端会话页顶栏**（`lib/ui/pages/home_page.dart`）：
  - `_MobileChatPageState` 的 AppBar `actions` = `[i 图标, _FilesPill]`（资源胶囊移到
    「i」右侧；用 `ListenableBuilder(listenable: controller)` 让计数随
    `controller.producedFileCount` 刷新；`onTap: controller.requestFilesView` 走既有
    一次性请求机制切到资源视图）。
  - `_Header` 新增 `showTitleRow`（默认 true）：`SessionChatPanel` 传
    `showTitleRow: !widget.mobileLayout` —— 移动端「i」展开的信息区**不再显示会话标题
    与资源胶囊**（标题在 AppBar 上），桌面端不变。
- **首页专长会话搭配工具可配**：
  - `lib/models/app_config.dart`：新增 `kDefaultExpertiseTools`（read_file / write_file /
    edit_file / glob / mv_file / grep_file / http_fetch / datetime / attach_image /
    web_search）+ `AppConfig.expertiseTools`（JSON `expertise_tools`，缺键默认该 10 个；
    空列表 = 不带工具，与 `defaultTools`（向导默认，仍为空）分开）。
  - `lib/ui/pages/home_page.dart` `_startSession`：`tools:` 改读
    `state.config.expertiseTools`（原来读 `config.defaultTools`）。
  - `lib/ui/pages/settings_page.dart`：新增「首页专长会话工具」段
    （`_expertiseToolsPicker`，`FilterChip` 列表取自 `state.agentToolCatalog`（含扩展工具），
    键 `expertise-tool-<name>`，点选即 `state.saveConfig()`）。
- 文档：`FEATURES.md`（首页快捷配置 / 移动端 / config 字段表 / 设置页 四处）。
- **怎么验证**：`flutter analyze --no-pub lib test`；`flutter test --no-pub
  test/home_quick_config_test.dart test/session_files_view_test.dart
  test/app_version_test.dart test/compress_test.dart`；`dart run tool/gen_memory_index.dart`
  （新增 `kDefaultExpertiseTools` / `expertiseTools` 等符号）；真机：窄屏会话页顶栏
  「i」右侧出现「资源 n」，点开信息区无会话标题；设置页改「首页专长会话工具」后
  首页选专长发送，会话 XML 的 `<tools>` 为改后的列表。
- **下一步 / 遗留**：未跑 analyze/test（按约定）；`_FilesPill` 在移动端仍显示「资源」
  文案 + 计数（未改成纯图标）；移动端点资源胶囊不会在已是资源视图时切回对话。
- **追加**：`lib/agent/mcp/extension_hub.dart` `_downloadResponseImages` 里
  `bytes == null || bytes.isEmpty` 的 `bytes == null` 恒为 false（两分支都已赋值）→
  改为 `if (bytes.isEmpty)`，消掉 `unnecessary_null_comparison` 警告。

## 2026-12-10 · 修：CI build-windows 的 Install uv 步骤用错脚本（Linux/macOS 的 install.sh）

- **根因**：`.github/workflows/build-windows.yml` 的 `Install uv` 抄了 linux-deb 的
  `curl -LsSf https://astral.sh/uv/install.sh | sh`，而该脚本在 Windows 解包用 `unzip`，
  Git for Windows 的 bash 里没有 `unzip` → `sh: line 2056: unzip: command not found`。
- **改法**：只改 `build-windows.yml` 的该步骤（`shell: bash` 保留，后面
  `bash tool/fetch_python.sh` 需要）：
  `powershell -ExecutionPolicy ByPass -c "irm https://astral.sh/uv/install.ps1 | iex"`
  + 仍然 `echo "$HOME/.local/bin" >> "$GITHUB_PATH"`（install.ps1 默认装到
  `%USERPROFILE%\.local\bin`，与 bash 的 `$HOME/.local/bin` 同一目录）。
  `build-linux-deb.yml` 的 install.sh 不动。
- **改了哪些文件**：`.github/workflows/build-windows.yml`、`.memory/STATE.md`。
- **怎么验证**：只能等 CI 跑 `Build Windows`（tag / workflow_dispatch）；
  本地可先 `bash -n`（YAML 里的 run 块）确认缩进。下个 tag 时留意
  `Fetch bundled Python 3.12` 步骤应打印 `==> uv: uv x.y.z`。
- **下一步 / 遗留**：无；若 astral 的 install.ps1 未来要求 PS7，可改用
  `shell: pwsh` 跑 `irm … | iex` 并把 `$env:USERPROFILE\.local\bin` 写进
  `$env:GITHUB_PATH`。

## 2026-12-10 · 给 Agent 的接口文档编写提示词：区分扩展级「使用说明」与工具级「说明」

- `lib/models/http_api_doc_import.dart` 的 `kHttpApiDocAgentPrompt`：
  - 典型流程条目明确是**扩展级「使用说明」**（整个服务的调用顺序/通用要点，会拼进每个工具的说明），
    禁止写单个接口的功能/参数说明；
  - 接口列表条目的中文说明明确是**工具级「说明」**（只描述该接口自身，一个接口一句话，不重复典型流程）；
  - 交付前自查增加「两种说明没有写反」。
- 测试：`test/http_api_doc_import_test.dart` 加 3 处断言；已跑 11/11 通过。

## 2026-12-10 · release: v0.10.7（HTTP API 封装整批改进，已提交未打标签）

- 版号 `dist/bump_version.sh -m 0.10.7 -c` → **0.10.7+1**（`app_version_test` 通过）。
- 本批含：HTTP API 嵌套 body 的 `object/array` 参数与导入识别；接入文档解析导入
  「使用说明 / 典型流程」更稳；生图接口 JSON 响应里的图片结果自动下载到 `downloads/`
  并挂成图像附件（`imageResultPaths` + 自动识别）。
- 按用户要求：**已提交，不打标签、不推送**。

## 2026-12-10 · 生图类 HTTP API：响应 JSON 里的图片结果自动下载 + 挂成图像附件

**需求**（用户）：http_api 生图扩展能拿到图片 URL 但不会下载结果 —— 问「改 http_api 结构还是加配套下载工具」。
**结论**：改 http_api 结构（宿主在 `_callHttp` 里解析响应并下载），不加模型可调用的下载工具
（避免多一轮工具调用、不给模型任意 URL 抓取的 SSRF 面、图片 URL 24h 过期）。

**做了什么**

- `lib/models/extension_app.dart`：`ExtensionToolState.imageResultPaths`（JSON `image_paths`，
  仅非空才写；copyWith / fromJson 同步），编辑器里可填图片字段路径（可空 = 自动识别）。
- `lib/models/extension_http.dart`：新增 `HttpImageRef` / `extractHttpImageRefs`：
  - 配置路径支持 `a.b[].c` / `a[0].b` / 可选 `$` 前缀；留空自动识别图片字段名
    （含 `image`、`b64_json`、`*base64*` 等）、带图片扩展名的 URL 与 `data:image/...`；
  - 普通 `url` 字段只在 URL 是图片扩展名时才算，非图片 URL 不误抓。
- `lib/agent/mcp/extension_hub.dart`：`_callHttp` 成功后对 JSON 响应调 `_downloadResponseImages`：
  - URL 下载（同 client；SSRF：allowlist 内主机放行，其余拒绝 loopback/私网/link-local）、
    base64/data URI 解码；按魔数/Content-Type/URL 扩展名判定 MIME（非图片跳过）；
  - 存进 `<sandbox>/downloads/<tool>-image-<ts>-<seq>.<ext>`（`_saveBinaryResponse` 加 `seq`），
    `bundle.addImages` → 引擎挂成工具消息图像附件；返回文本前置摘要
    「图片结果已下载 N 张…」（后面保留原始 JSON）。
- UI `lib/ui/pages/extensions_page.dart`：接口卡新增「图片结果路径（可空 = 自动识别；一行一个）」
  输入框（`Key('endpoint-image-paths-$index')`）。
- 测试：`test/extension_http_test.dart` +3（自动识别 / 配置路径 / data URI 与 b64_json）、
  序列化断言补 `imageResultPaths`；`test/extension_hub_test.dart` +1（本地 HttpServer 返回
  JSON→图片 URL，验证下载落盘、bytes 一致、`bundle.takeImages()` 有图）。
- `FEATURES.md`、`.memory/{ARCHITECTURE,STATE,MAP}`。

**怎么验证**（已跑）

```sh
flutter test --no-pub test/extension_http_test.dart \
    test/extension_hub_test.dart test/http_api_doc_import_test.dart   # 51/51
```

**下一步 / 遗留**
- 图片下载后既存 `downloads/` 又作为附件挂到工具消息（模型下一轮可看图）。
- 旧扩展无需改配置：`image` 字段会被自动识别；特殊结构在编辑器填「图片结果路径」即可。
- 未做：下载体积上限（受 `_callHttp` 超时约束）；非图片附件（如音频 URL）自动下载。

## 2026-12-10 · HTTP API 文档解析：更稳地导入「使用说明 / 典型流程」

**需求**（用户）：「http_api 解析文档时，也导入工具的 使用说明 / 典型流程」。

**做了什么**

- `lib/models/http_api_doc_import.dart` 的 `_extractGuide` 增强（字段链路本来就有：
  `HttpApiDocImport.guide → toApp().guide` / 编辑器 `_fillFromHttpDoc` 写 `_guide`）：
  - 新增 `_guideHeadingRe`：容忍 `## 典型流程` / `### **使用说明**` / `- 典型流程：…` /
    `【使用说明】` / `**使用说明**：…` 等 Markdown 写法；`_guideInlineRe` 兜底句中
    「典型流程：…」。
  - 标题独占一行时允许隔空行再取正文；新增 `_isGuideStopLine`（下一个 Markdown 标题 /
    分隔线 / 注意·说明·接口列表·应用地址等字段为止）。
  - 多个「使用说明 / 典型流程」段落会拼接（总长仍 500 字截断）。
- 测试：`test/http_api_doc_import_test.dart` 新增 1 例（Markdown 标题 + 加粗 + 列表符 +
  多行正文 + 多段拼接 + 句中写法）。
- `FEATURES.md` 同步？（本轮仅在 STATE 记录；解析行为没有新 UI）。

**怎么验证**

```sh
flutter analyze --no-pub lib test
flutter test --no-pub test/http_api_doc_import_test.dart
```

**怎么验证**（已跑）

```sh
flutter test --no-pub test/http_api_doc_import_test.dart   # 11/11
flutter test --no-pub test/extension_http_test.dart        # 13/13
```

（上轮失败的 1 例是测试自身没给 `${EXAMPLE_API_KEY}` 槽位值，已在
`test/http_api_doc_import_test.dart` 里补 `values`。）

**回退（同日）**：曾给 string 型 body 参数加了「JSON 字符串自动解析成对象」的兼容，
用户确认 `string` 类型就是要保留引号转义（不隐式改类型），已回退该逻辑与对应测试；
`object` / `array` 类型仍按嵌套 JSON 发出。

**下一步 / 遗留**

- 未跑 analyze（按 Harness 约定不代跑）。
- 若文档把每个接口各自写「典型流程」而不是整份文档一段，当前仍按整份汇总；
  需要按工具分别挂说明需另定字段。

## 2026-12-10 · 修：HTTP API 封装的嵌套 body（input / parameters）被序列化成字符串 / 空串

**现象**（用户）：调用万相图像接口 400 `Input should be a valid dictionary` —— 工具请求里
`"input": "{\"messages\": ...}"`（JSON 对象被发成字符串）、`"parameters": ""`。

**根因**：`HttpParamSpec.type` 只有标量类型（string/integer/number/boolean），
`parseHttpApiDoc._typeOfExample` 把嵌套 Map/List 示例归为 `string`，schema 也让模型传字符串；
`buildHttpRequestSpec._coerceJson` 对非字符串值还 `jsonEncode` 成字符串。

**做了什么**
- `lib/models/extension_app.dart`：`kHttpParamTypes` 增加 `object` / `array`；新增
  `isJsonContainerParamType`。
- `lib/models/extension_http.dart`：`httpToolInputSchema` 为 object 加 `additionalProperties: true`、
  array 加 `items: {}`；`_coerceJson` 分派 object/array 到新 `_coerceJsonContainer`
  （Map/List 原样保留；JSON 字符串解析回对象/数组；不匹配给出明确错误，不再静默字符串化）。
- `lib/models/http_api_doc_import.dart`：`_typeOfExample` 把 Map→`object`、List→`array`；
  `_descOfExample` 为嵌套值生成「JSON 对象/数组，按此结构填写：<示例>」描述（schema 里给模型看）；
  `kHttpApiDocAgentPrompt` 的 body 约定补充嵌套对象/数组写法与万相示例。
- UI：参数类型下拉自动多出 `object` / `array`（`kHttpParamTypes` 驱动），无额外改动。
- 测试：`test/extension_http_test.dart` +3（object/array schema；嵌套 body 原样发出 +
  JSON 字符串解析 + 空串可选省略 + 非法报错；array 参数）；
  `test/http_api_doc_import_test.dart` +1（嵌套 body 示例导入为 object/array 并直接构建请求验证）。
- `FEATURES.md`、`.memory/{STATE,ARCHITECTURE,GOTCHAS,MAP}`。

**注意**：修复前已导入并保存的扩展，`input` / `parameters` 的参数类型仍是旧的 `string`，
需要在扩展编辑器把类型改成 `object`（或重新从文档导入一次）才会按嵌套对象发送。

**怎么验证**
```sh
flutter analyze --no-pub lib test
flutter test --no-pub test/extension_http_test.dart test/http_api_doc_import_test.dart
dart run tool/gen_memory_index.dart
```

**下一步 / 遗留**
- 未跑 analyze/test（按 Harness 约定不代跑）。
- 旧扩展的类型不会自动迁移（原嵌套信息已丢失）。

## 2026-12-10 · 扩展应用页：给 Agent 的 HTTP 接口接入文档「编写提示词」（可查看 / 复制）

**需求**（用户）：「在『扩展应用』页面提供一份供 agent 使用的编写接入 http_api 的提示词，可查看 / 复制」。

**做了什么**

- `lib/models/http_api_doc_import.dart` 新增两个常量（文案唯一出处）：
  - `kHttpApiDocAgentPrompt`：给 Agent 的提示词 —— 输出要求（只输出文档正文）、格式约定
    （名称用中文引号 / `应用地址：` / `API Key：` / `鉴权：` Header 模板 / `典型流程：` 单段 ≤500 字
    且**不写 `GET /path` 端点** / 接口列表 `- 说明：METHOD /path`、`{param}` 占位、`body: {…}` JSON
    示例与 `<说明>` 约定）、文档示例、交付前自查。与 `parseHttpApiDoc` 的启发式规则逐条对齐
    （含「不要写『注意：』『说明：』开头段落，会截断典型流程」「占位只写在路径/查询串」）。
  - `kHttpApiDocAgentPromptExample`：提示词内嵌的完整样例文档（测试会真的解析它）。
- `lib/ui/pages/extensions_page.dart` 新增 `showHttpApiDocAgentPromptDialog(context)`：AlertDialog
  （键 `http-doc-prompt-dialog`）标题「给 Agent 的接口接入文档编写提示词」+ 用法说明 + 等宽
  `SelectableText`（`http-doc-prompt-text`，最大高 420 可滚；**直接显示提示词原文**，含示例文档）
  + 「复制提示词」（`http-doc-prompt-copy`，写剪贴板后 SnackBar）/「关闭」（`http-doc-prompt-close`）。
  两个入口：①扩展页 `AppBar` 新增 `Icons.article_outlined` 图标按钮（`extension-http-doc-prompt`，
  排在「导入」菜单左侧）；②「从接口文档创建」弹窗里「解析文档」右侧
  `TextButton`（`http-doc-prompt-open`「查看给 Agent 的编写提示词」）。
- 测试：`test/http_api_doc_import_test.dart` 新增「给 Agent 的编写提示词」组（提示词含示例文档；
  `parseHttpApiDoc(kHttpApiDocAgentPromptExample)` 成功：名称/地址/`${DEMO_API_KEY}` 槽位、
  5 个接口且 method+模板逐个对齐、`条目详情` 的 `slug` path 参数、POST body 三个参数的类型与
  「标题」说明）；`test/extensions_page_test.dart` 新增 2 例（顶栏按钮 → 弹窗显示 `kHttpApiDocAgentPrompt`
  → 复制写剪贴板 + 关窗 + SnackBar；导入弹窗里的入口也能打开同一弹窗）。

**改了哪些文件**：`lib/models/http_api_doc_import.dart`、`lib/ui/pages/extensions_page.dart`、
`test/http_api_doc_import_test.dart`、`test/extensions_page_test.dart`、`FEATURES.md`（§7 扩展应用行）、
`.memory/{STATE,MAP}`；版号 **0.10.6+1**（`dist/bump_version.sh -m 0.10.6 -c`），已提交
`feat(extensions): v0.10.6 — 扩展应用页提供给 Agent 的 HTTP 接口接入文档编写提示词（可查看/复制）`
（`0920f48`），打 annotated tag **`v0.10.6`** 并推送 `origin main` + tag。

**怎么验证**

```sh
flutter analyze --no-pub lib test
flutter test --no-pub test/http_api_doc_import_test.dart test/extensions_page_test.dart
dart run tool/gen_memory_index.dart     # 新增两个顶层常量，刷新 MAP.yaml
```

真机：☰ 更多 → 扩展应用 → 顶栏文档图标 → 看到提示词并点「复制提示词」→ 贴给任一会话的 Agent →
把 Agent 输出的文档贴进「导入 ▾ → 从接口文档创建」应能一次解析出接口。

**下一步 / 遗留**

- 提示词是**静态常量**（不含「你的接口资料」以外的占位参数）；要按服务定制可在会话里补充一句说明。
- 复制只做剪贴板；没有「另存为 .md 文件」入口（如需走 `FilePicker.saveFile` 参照 `_export`）。
- 未跑 analyze/test（按 Harness 约定不代跑）；上面命令需你本机执行。

---

## 2026-12-10 · 侧栏批量归档（全局会话 / 各项目组独立）

**需求**（用户）：「全局会话」标题栏与「项目」标题栏加批量归档图标；点击后组内会话行左侧出现复选框
（不随树缩进）；勾选后再次点击图标即归档选中会话；图标颜色区分状态
（灰=未开启 / 深蓝=开启未选 / 深红=开启已选）。**拍板**：全局按钮只管全局会话、每个项目按钮只管
目标项目的会话；**运行中的会话不能勾选**；图标用 `Icons.archive_outlined`，颜色由我推荐
（浅色 蓝 `#1565C0` / 红 `#C62828`，深色 `#90CAF9` / `#EF9A9A`，未开启用 `onSurfaceVariant`）；
未勾选时点图标=退出；无确认弹窗；筛选变化保留已选；切到笔记 Tab 退出所有组。

**做了什么**

- `lib/state/app_state.dart`：新增 `setSessionsArchived(ids, {archived = true})` —— 逐条写盘后
  **只刷新一次**列表（`refreshArchived` → `refreshSessions`）。
- `lib/ui/pages/home_page.dart`：
  - 顶层 `_batchGlobalScope` / `_batchProjectScope(projectId)`、`_batchArchiveColor()`、
    `_BatchArchiveButton`（键 `batch-archive-global` / `batch-archive-project-<id>`，tooltip 带操作与数量）。
  - `_HomePageState` 增 `Map<String, Set<String>> _batchSelected`（键存在=该组开启批量模式，空集=未选）
    + `_onBatchArchivePressed`（开/执行/退出；执行时跳过 running）+ `_onBatchSelectToggle` + `_exitBatchArchive`
    （切到笔记 Tab 的所有入口与 `onTabChanged` 都调用）。
  - `_Sidebar` 透传 `batchSelected` / `onBatchArchivePressed` / `onBatchSelectToggle`；全局段
    `ExpansionTile.title` 改成 Row（标题 + 按钮）。
  - `_ProjectGroup` trailing 在 `+` 左侧加按钮；透传 batch 参数给 `_SessionTile`。
  - `_SessionTile` 增 `batchEnabled/checked/onCheckedChanged`：批量模式下 `contentPadding.left = 4`（复选框
    **固定贴左**，缩进放到复选框后面的 `SizedBox(width: indent)`）、`leading` = Row(Checkbox + 缩进 + 图标)、
    隐藏行尾 `_SessionMenu`、行点击=勾选；**running 时复选框禁用且行点击不响应**。
- 测试：新增 `test/sidebar_batch_archive_test.dart`（3 例：全局三态+归档选中项；项目按钮只影响本项目；
  未勾选再点=退出）。`FEATURES.md` §1.6 补一句。

**怎么验证**

```sh
flutter analyze --no-pub lib test
flutter test --no-pub test/sidebar_batch_archive_test.dart
dart run tool/gen_memory_index.dart     # 新增一个测试文件，刷新 MAP.yaml
```

**下一步 / 遗留**

- 三态颜色是**固定色**（需求明确要求，属「只用 colorScheme 派生色」惯例的例外）；
- 运行中会话的禁用逻辑没有 widget 用例（`runningSessionIds` 由 controller 推导，测试不便注入）；
- **版号 / 提交**：`dist/bump_version.sh -m 0.10.5 -c` → **0.10.5+1**；已提交
  `feat(sidebar): v0.10.5 — 侧栏批量归档（全局会话 / 各项目组独立）`，**按要求未打标签、未推送**。

---

## 2026-12-10 · 资源查看器修订：代码类文件按项目配置显隐（默认不看）+ 会话主视窗资源边栏

**需求**（用户）
1. 资源查看中的「代码」类型文件，在项目配置（新建/编辑项目）里控制看 / 不看，默认不看。
2. 在会话主视窗加资源查看边栏，可以在保持会话窗的同时浏览资源。

**做了什么**

- **代码文件显隐（项目级）**
  - `Project.showCodeFiles`（默认 false）+ `ProjectIndexEntry.showCodeFiles`（json / XML
    `<show_code_files>`，**只在 true 时写**，旧文件字节不变；默认值与旧的「都看」不同——
    这是新需求的有意变更，索引不抬 `CatalogIndex.version`，旧索引读出来 false 正好是默认不看）。
  - 项目对话框（`ProjectDialog`）新增开关 `Key('project-show-code-switch')`
    「资源查看显示代码文件」；`ProjectDialogResult` 增 `showCodeFiles`；
    `AppState.createProject(showCodeFiles:)` + `home_page._newProject/_editProject` 接线。
  - `SandboxRepository.scan(includeCode:)`（默认 true 保持仓库层原样）：false 时跳过
    `SandboxFileKind.code` 并计进 `SandboxScan.skippedCodeCount`；资源视图/边栏/顶栏计数
    统一由此控制（`home_page._projectShowsCodeFiles(session)`，无项目会话 = false）；
    `SessionFilesView.didUpdateWidget` 在开关变化时帧后重扫；左导航在不看时**不列代码入口**，
    工作目录里只有代码文件时给空态提示「只找到代码类文件（n 个）」+ 去项目配置打开。
- **资源边栏（会话主视窗右侧）**
  - `SessionFilesView` 新增 `embedded`（边栏模式：头栏无「返回对话」改标题 + `files-sidebar-close`
    收起键；条目单击直接进预览弹窗；工具条 <`kFilesToolbarCompactWidth`(560) 收成图标式紧凑样式
    —— 分组/排序变图标菜单、网格⇄列表变单键 `files-mode-toggle`，窄屏下不再挤爆）。
  - `_Header` 在「资源 n」胶囊左侧新增开关 `Key('chat-files-sidebar-toggle')`（`_FilesSidebarToggle`）；
    `_SessionChatPanelState` 增 `_filesSidebarOpen`，对话分支用 `LayoutBuilder` 右侧挂
    `SessionFilesView(embedded: true)`：主区宽度 ≥ `kFilesSidebarMinPanelWidth`(640) 才挂，
    宽 = 主区 × 0.42 夹在 300–420；移动端（`mobileLayout`）不显示开关。

**改了哪些文件**：`lib/data/sandbox_repository.dart`、`lib/models/project.dart`、
`lib/data/xml/project_xml.dart`、`lib/models/catalog_index.dart`、`lib/state/app_state.dart`、
`lib/ui/widgets/project_dialog.dart`、`lib/ui/widgets/session_files_view.dart`、
`lib/ui/pages/home_page.dart`、`test/session_files_view_test.dart`、
`test/sandbox_repository_test.dart`、`test/project_dialog_test.dart`、新增
`test/project_show_code_test.dart`、`FEATURES.md`、`.memory/{STATE,ARCHITECTURE,GOTCHAS}`。

**怎么验证**（已跑）
```sh
flutter analyze --no-pub lib test          # No issues found
flutter test --no-pub test/session_files_view_test.dart \
    test/sandbox_repository_test.dart test/project_dialog_test.dart \
    test/project_show_code_test.dart      # 24 + 27 = 全绿
flutter test --no-pub test/project_memory_test.dart test/project_prompt_test.dart \
    test/project_memory_flow_test.dart test/home_flow_test.dart \
    test/sandbox_file_test.dart test/project_archive_cascade_test.dart  # 62/62
flutter test --no-pub                      # 724 passed, 1 skipped, 1 failed
                                           # （既有失败、与本次无关：file_ops_test
                                           #   「grep_file 忽略 .gitignore 里列出的目录」）
```
真机：①编辑项目 → 打开「资源查看显示代码文件」→ 会话资源视图列出 .py/.dart 并在左导航出现「代码」；
关闭后隐掉（默认关）；②会话里点标题右侧的边栏图标 → 右侧出现资源列（对话不变），单击条目弹预览，
点 ✕ 收起。

**追加（同日）**：资源边栏开关挪到「资源 n」胶囊**右侧**；边栏收窄（宽 260–340，0.32 倍）；
顶部类别 chips 行在放不下时支持**鼠标滚轮横向滚**（`PointerScrollEvent` → `_chipsScroll.jumpTo`）
与**拖动**（`ScrollConfiguration.dragDevices` 含 touch/mouse/trackpad/stylus），
测试 `test/session_files_view_test.dart` +1（本文件 25 例全绿）。

**版号 / 提交**：`dist/bump_version.sh -m 0.10.4 -c` → **0.10.4+1**；
提交 `feat(files): v0.10.4 — 资源查看器：代码文件按项目配置显隐、会话资源边栏、类别 chips 横向滚动`，
打 annotated tag **`v0.10.4`** 并推送 `origin main` + tag。

**下一步 / 遗留**
- 已提交、已打标签、已推送。
- 边栏开关不持久化（面板按会话 key 重建就复位）；主区 <640 时不挂边栏（开关仍可点，但不显示）。
- 项目配置改动后顶栏「资源 n」缓存要等视图（或边栏）重扫才会刷新。

---

## 2026-12-10 · **grep_file 搜索时忽略 `.gitignore` 里的目录**

**需求**（用户）：`grep_file` 搜索目录的范围要主动忽略 `.gitignore` 文件内的目录。

**做了什么**（`lib/agent/tools/file_ops.dart`）
- 新增 `GitIgnoreFilter`（解析 `#` 注释 / `!` 取反 / 结尾 `/` / 前导 `/` 锚定 /
  含 `/` 相对路径 / `*`·`?`·`**`，复用 `globToRegExp`）：不含 `/` 的模式按目录名在
  任意层匹配；`evaluate(dirPath, ignored)` 在已有状态上按规则顺序求值（后者覆盖前者）。
- 新增 `_loadGitIgnore` / `_gitIgnoreChain`（沙箱根 → 搜索根之间每层 `.gitignore`，
  外层先、内层覆盖）/ `_dirIgnored` / `_collectGrepFiles`。
- `buildGrepFileTool` 的目录分支由 `dir.list(recursive: true)` 改为自建递归
  `_collectGrepFiles`：遇到被忽略目录（或 `.git`）整棵跳过；进入子目录时加载其
  `.gitignore` 并叠加；子目录不可读跳过；仍保留 5000 文件上限与 `glob` 过滤。
- 工具 description 补「会自动跳过 .gitignore 里列出的目录与 .git」。
- 测试：`test/file_ops_test.dart` 新增 2 例（根 `.gitignore` 各类模式；子目录
  `.gitignore` + 取反不越过被忽略的父目录）。

**下一步 / 遗留**：取反规则无法把被忽略父目录下的子目录重新包含（父目录已被整棵剪掉，
与 git 不重新进入被忽略目录的语义一致）。

**版号 / 提交**：`0.10.2+1` → **`0.10.3+1`**（`dist/bump_version.sh -m 0.10.3 -c`），
已提交，按用户要求未打标签、未推送、未跑测试/analyze。

---

## 2026-12-10 · **新建会话页页顶右侧加「创建」按钮**

**需求**（用户）：新建会话页（`SessionWizardPage`）不改动任何设置时也要拖到底部点「创建」，
不方便 ⇒ 在页顶右侧加一个「创建」按钮。

**做了什么**：`lib/ui/pages/session_wizard_page.dart` 的 `AppBar` 加 `actions`：
`TextButton(Key('session-wizard-create-top'), onPressed: _finish, child: Text('创建'))`，
与页底 `FilledButton(onPressed: _finish, child: Text('创建'))` 完全等效。
用 `TextButton` 而非 `FilledButton`：既有测试用 `find.widgetWithText(FilledButton, '创建')`
定位页底按钮，这样不产生歧义。

**改了哪些文件**：`lib/ui/pages/session_wizard_page.dart`、`FEATURES.md`（创建向导行）、
`.memory/STATE.md`。版号 `0.10.1+1` → **`0.10.2+1`**（`dist/bump_version.sh -m 0.10.2 -c`），
已提交，**按用户要求未打标签、未推送、未跑测试/analyze**。

**怎么验证**
```sh
flutter analyze --no-pub lib test
flutter test --no-pub test/session_wizard_prompt_test.dart
```
真机：打开新建会话页 → 右上角出现「创建」→ 直接点它即建会话并回到会话页（与页底按钮一致）。

**下一步 / 遗留**：无（无设置改动时直接创建；要改设置仍可在页面里改完再点页顶按钮）。

---

## 2026-12-10 · **release: v0.10.1（扩展应用 E1–E3 整批提交）**

- 版号 `0.10.0+1` → **`0.10.1+1`**（`dist/bump_version.sh -m 0.10.1 -c`：
  `pubspec.yaml` + `lib/core/app_version.dart` 同步）。
- 用户手测通过（修好 `SessionController.extensions` 接线后扩展工具能被模型调用）。
- 一次性提交本轮全部改动（E1 stdio + E2 远程 MCP / mcp.json 导入 + E3 HTTP API 封装 /
  图片结果 / 会话级停用 + 从接入文档创建 + 使用说明与全部工具说明弹窗 + 输入栏「扩展应用」
  复选按钮 + 接线修复）。**按用户要求：未打标签、未推送、未跑测试/analyze。**

---

## 2026-12-10 · **修（重要）：会话勾选的扩展工具 LLM 看不到 —— `SessionController.extensions` 没接线**

**现象**（用户）：会话 XML 里 `<tools>` 已勾选扩展应用工具（问卷web），发
「扩展应用:问卷web, 列出所有问卷」模型**没有触发工具调用**。

**根因**：`AppState.controllerFor` 创建 `SessionController` 时没给它注入 `extensionHub`
（`SessionController.extensions` 声明了、`_run` 也把它传给 `AgentEngine`，但**从没被赋值**）⇒
`AgentEngine` 里 `extensions?.buildTools(...) ?? ExtensionToolBundle()` 恒为空 ⇒ 会话
`<tools>` 里的扩展工具从来没进 `ToolRegistry`，模型请求里根本没有这些 tools。E1–E3 的测试只测了
`hub.buildTools(...)` 与页面，没测过整轮，所以一直没暴露。

**修法**：`lib/state/app_state.dart` `controllerFor` 里加
`controller.extensions = extensionHub;`（唯一生产创建点，已 grep 确认）。

**测试（新）** `test/session_extension_wiring_test.dart`：本地 `HttpServer` 同时当假 OpenAI
（`/v1/chat/completions` SSE：第一轮回 `tool_calls` 调 `qua__admin_api_questionnaires`，
第二轮见到 `role=tool` 后回最终文本）和假问卷 API（`/admin/api/questionnaires`，回 JSON）；
`state.createExtension(httpApi 问卷web)` + vault 里放 `QUA_API_KEY` +
`state.createSession(tools: ['qua__admin_api_questionnaires'])` → `state.controllerFor(id)` →
`controller.send('扩展应用:问卷web, 列出所有问卷')` → 断言：
①`controller.extensions != null`；②模型请求 `tools` 里有该工具（description 含
`HTTP GET /admin/api/questionnaires`、schema 无 `api_key`）；③扩展被真的 HTTP 调用且
`X-API-Key` 是宿主注入的 secret；④工具结果回给模型、最终回答落进会话、`session.toolCalls == 1`。
两个坑：不能 `TestWidgetsFlutterBinding.ensureInitialized()`（HttpOverrides 把真实请求变 400）；
`HttpResponse.write` 中文要 `add(utf8.encode(...))`。

**改了哪些文件**：`lib/state/app_state.dart`、新增 `test/session_extension_wiring_test.dart`、
`.memory/{STATE,GOTCHAS,ARCHITECTURE,MAP}`；版号仍 0.10.0+1。

**怎么验证**
```sh
flutter analyze --no-pub lib test                             # 已跑：No issues found
flutter test --no-pub test/session_extension_wiring_test.dart # 已跑：1/1
flutter test --no-pub test/home_flow_test.dart                # 已跑：2/2
flutter test --no-pub test/extension_hub_test.dart            # 已跑：23/23
```
真机重跑：会话里「扩展应用」勾上问卷web（工具表里也勾了工具、槽位 KEY 已填/已 export）→
发「扩展应用:问卷web, 列出所有问卷」→ 模型应发起 `qua__admin_api_questionnaires` 工具调用并
弹出审批（默认 2 级）；若仍不调用，先看扩展详情状态是否「缺密钥」/ 工具是否勾选。

**下一步 / 遗留**
- 顺带自查过其它接线：`approvalHandler` 在 welcome / 会话面板两处都有设（√）；
  `SessionController.config` 仍是创建时快照（改配置后旧 controller 的 toolApprovals 可能滞后，
  既有行为，未动）。
- 若模型仍不主动调工具（prompt 层）：`使用说明 / 典型流程` 已随每个工具发；可以在用户消息里
  直接点名工具或把「先调工具再回答」写进会话系统提示词。

---

## 2026-12-10 · **HTTP 封装的「怎么用」告诉模型 + 扩展页「全部工具说明」弹窗**

**需求**（用户）：确认 HTTP API 封装会告知 LLM 如何操作提供的 API；并在扩展应用页面给一个
能看到工具说明的弹窗。

**做了什么**

- **统一的「发给模型的说明」纯函数** `extensionToolModelDescription(app, tool, {includeGuide})`
  （`lib/models/extension_app.dart`）：`ExtensionHub._makeTool` 与弹窗共用同一份 ——
  HTTP 封装带 `HTTP <METHOD> <URL 模板>` + 固定 body 模板（如有）+ 工具说明 +
  扩展「使用说明」 + 鉴权声明（`鉴权由宿主注入，不要在参数里提供密钥`）；`${VAR}` 只有名字；
  hub 那边仍过 `redactSecrets`。参数 schema 用 `effectiveToolSchema`（鉴权字段剔除）。
- **新字段 `ExtensionApp.guide`**（「使用说明 / 典型流程」，500 字截断 `kExtGuideMaxChars`，
  拼进每个工具的 description）：模型层 `guide`（toJson/fromJson/copyWith）、
  `AppState.createExtension` 复制、编辑器新增输入框 `ext-guide-field`、
  `parseHttpApiDoc` 自动抽「典型流程 / 使用流程 / 使用说明」段落（`HttpApiDocImport.guide`
  → `toApp()`，一键填充时写进编辑器，导入预览里显示）。
- **弹窗**：详情「工具」小节头部新增图标按钮 `ext-tools-spec-all` → `tools-spec-all-dialog`
  「发给 Agent 的工具说明（全部）」：顶部一次「使用说明」+ 每个工具的模型名 / description /
  JSON Schema（已剔除鉴权字段）/ 剔除说明；逐工具 `tool-spec-<model>` 改用共用组件
  `_ToolSpecBody`（所以与模型收到的一致，且回显的密钥经 `_appSecretValues` 脱敏）。
- **测试**：`test/extension_app_test.dart` +2（HTTP 说明各段、MCP 无 HTTP 行 + guide 截断）；
  `test/http_api_doc_import_test.dart` +1（样例文档抽到「典型流程」段，停在「注意」之前）；
  `test/extensions_page_test.dart` +1（全部说明弹窗：两个工具名、`HTTP GET /v1/list`、
  `HTTP POST /v1/import/{slug}`、使用说明、schema 含 slug 描述、`api_key` 不在 schema、
  说明里回显的密钥显示为 `‹已脱敏:…›`）。

**改了哪些文件**：`lib/models/extension_app.dart`、`lib/models/http_api_doc_import.dart`、
`lib/agent/mcp/extension_hub.dart`、`lib/state/app_state.dart`、
`lib/ui/pages/extensions_page.dart`、`test/{extension_app,http_api_doc_import,extensions_page}_test.dart`、
`FEATURES.md`、`docs/EXTENSION_APPS_DESIGN.md`（§15.3）、`.memory/{STATE,MAP}`；版号仍 0.10.0+1。

**怎么验证**
```sh
flutter analyze --no-pub lib test                                   # 已跑：No issues found
flutter test --no-pub test/extension_app_test.dart test/http_api_doc_import_test.dart   # 已跑：30/30
flutter test --no-pub test/extensions_page_test.dart                # 已跑：7/7
flutter test --no-pub test/extension_hub_test.dart test/extension_http_test.dart \
    test/mcp_import_test.dart test/mcp_remote_test.dart             # 已跑：41/41
```
真机：扩展页选中 HTTP 封装 → 「工具」小节头部的说明图标 → 看到每个接口发给模型的那段文字
（含 `HTTP GET /admin/prompt` 与「使用说明：典型流程…」）；编辑器里可改「使用说明 / 典型流程」。

**下一步 / 遗留**
- 「使用说明」会随**每个**工具各发一份（截断 500 字）；接口很多时仍会吃上下文 —— 想更省可改成
  只挂在第一个工具或做更短上限（未做）。
- 文档里的「注意：…」段（管理员 Key 警告等）**不会**发给模型（只抽典型流程/使用说明）。
- 弹窗只展示「工具名 + 说明 + schema」，不显示审批等级（那在工具行上）。

---

## 2026-12-10 · **输入栏「扩展应用」按钮：会话内复选激活扩展**

**需求**（用户）：会话输入栏下部加「扩展应用」选择按钮，用来在会话中激活选择的扩展，可复选。

**做了什么**（重写 `lib/ui/widgets/session_extensions_pill.dart`，`home_page` 不用改）
- `SessionExtensionsPill`（输入栏 `InputArea.afterMode` 槽位，会话内一直显示——只要有已启用的
  扩展就出现；没有任何启用的扩展时隐藏）：标题固定「扩展应用」，已激活 n 个时显示
  「扩展应用 n」并高亮（`ToolbarPill.active`）。
- 点开 `_SessionExtensionsPanel`：**列出所有已启用的扩展**，每行一个 Checkbox（可复选）——
  勾选 = 把该扩展 `offeredModelToolNames`（已勾选且未下线的工具）全部写进 `session.tools`，
  取消 = 全部移除；`<tools>` 仍是唯一裁剪依据（不新增字段、不写全局配置）。副标题显示
  「已激活 x/y 个工具」与工具名（激活的用主色）。写盘走**串行队列** `_persistChain`（旧实现用
  `_saving` 布尔挡，连续快速勾选会丢第二次点击）；`state.persistSession(session)` 落盘。
- 没有可用工具的扩展（没勾工具 / 缺密钥 / 远程缺 URL / HTTP 未声明接口 / 移动端 stdio）：
  Checkbox 禁用或显示红字原因，并给「去配置」直达 `ExtensionsPage(initialSelectedId:)`。
- 保留 E3 的**会话级临时停用**：已激活的扩展行右侧「临时停用 / 恢复」（`setSessionToolDisabled`，
  只在进程内存里）；行内不再用 ListTile（Container 有背景色，GOTCHAS §40）。
- 弹层底部仍「管理扩展… / 完成」；旧的按单工具勾选入口（会话「更多操作 → 扩展应用工具」）保留。
- 测试：新增 `test/session_extensions_pill_test.dart`（2 例）：①复选两个扩展 → `session.tools`
  含两个模型名 → 轮询磁盘确认落盘 → 关弹层按钮显示「扩展应用 2」→ 取消勾选只移除该扩展的工具；
  ②没勾工具 / 缺密钥的扩展：Checkbox 禁用、红字提示、「去配置」按钮、无异常。

**改了哪些文件**：`lib/ui/widgets/session_extensions_pill.dart`、
新增 `test/session_extensions_pill_test.dart`、`FEATURES.md`、`.memory/{STATE,GOTCHAS,MAP}`；
版号仍 0.10.0+1。

**怎么验证**
```sh
flutter analyze --no-pub lib test                              # 已跑：No issues found
flutter test --no-pub test/session_extensions_pill_test.dart   # 已跑：2/2（连跑 3 次稳定）
flutter test --no-pub test/home_flow_test.dart                 # 已跑：2/2
flutter test --no-pub test/extensions_page_test.dart           # 已跑：6/6
```
真机：会话输入栏下部出现「扩展应用」按钮 → 点开勾选 1–2 个扩展 → 发一句话，模型应能调到这些
扩展的工具；再点开取消勾选 → 该会话工具不再注入（`sessions/<id>.xml` 的 `<tools>` 同步变化）。

**下一步 / 遗留**
- 激活粒度是「扩展」（= 它当前勾选启用的工具）；按单工具挑仍走「更多操作 → 扩展应用工具」。
- 测试里等待落盘改成「轮询读回满足条件」（固定延时偶发读不到最新内容，连带验证了写盘队列）。

---

## 2026-12-10 · **修：HTTP API 一键填充后报 ListTile 断言与 RenderFlex 溢出**

**现象**（用户）：用「从接口文档解析填充」后接口建成了，但控制台刷屏：
`ListTile background color or ink splashes may be invisible`（DecoratedBox 有背景色）+
`RenderFlex overflowed by 11 / 0.862 / 19 pixels`。

**根因**：编辑器里两处带背景色的 Container 内用了 ListTile 家族：
`_endpointCard` 的 `SwitchListTile.adaptive`（启用）、`_SlotEditor` 的两个
`SwitchListTile.adaptive`（密钥 / 必需）—— 与之前修过的 mcp.json 导入预览同一个断言。
溢出是接口卡头行与参数行用了固定像素宽（170+108+… / 140+104+104+…），窄窗口里撑爆。

**修法**（`lib/ui/pages/extensions_page.dart`）
- `_endpointCard`：「启用」改成 `Text + Switch`（`Key('endpoint-enable-$i')`，
  `materialTapTargetSize: shrinkWrap`）；头行改成 工具名 `Expanded` + 方法 96 + 启用 + 32×32 删除。
- `_paramRow`：改成两行（第一行 参数名/位置/类型 三个 `Expanded(flex 3:2:2)` + 必填 Checkbox
  （compact/shrinkWrap）+ 32×32 删除；第二行 枚举占满），下拉都加 `isExpanded: true`。
- `_SlotEditor`：两个 SwitchListTile 换成 `Row(Text + Switch)`（`Key('slot-secret-…')` /
  `Key('slot-required-…')`）；标题行 `Flexible`+省略号防长变量名溢出。
- 接口卡「参数表」行标题改 `Expanded` + 省略号。
- 回归用例：`test/extensions_page_test.dart` 新增「HTTP API 编辑器：从接口文档一键填充后
  不报错」——640 宽窗口、填 3 个接口（含 `{slug}`、body 示例）+ 1 个槽位，断言
  `takeException()` 为空，并滚 4 屏把后面卡片建出来再查一次。

**改了哪些文件**：`lib/ui/pages/extensions_page.dart`、`test/extensions_page_test.dart`、
`.memory/{STATE,GOTCHAS}`、`FEATURES.md` 未改（无功能变化）；版号仍 0.10.0+1。

**怎么验证**
```sh
flutter analyze --no-pub lib test                          # 已跑：No issues found
flutter test --no-pub test/extensions_page_test.dart       # 已跑：6/6
```
真机：新建扩展 → 类型「HTTP API 封装」→「从接口文档解析填充」→ 贴文档 → 填充 → 控制台应无
ListTile 断言、无 overflow；把窗口拖窄（~640）再滚一遍也一样。

---

## 2026-12-10 · **补：从「给 Agent 的接入文档」创建 HTTP API 封装 + 二进制响应存沙箱**

**需求**（用户）：「接口应用的 http_api 配置，要能按照给 agent 的文档来创建」，并贴了一份真实
接入文档（问卷web：应用地址 / API Key / `X-API-Key` 鉴权 / 9 个端点，含 `{slug}` 路径参数、
`body: {…}` 示例、二进制导出）。

**做了什么**

- 新增 **`lib/models/http_api_doc_import.dart`**（纯逻辑 `parseHttpApiDoc`）：从人话文档提
  名称（`「…」`）/ 应用地址（`应用地址：` 等，缺失回退首个 URL 的 origin）/ API Key
  （`API Key：`、`X-API-Key:`、`Bearer`、`?api_key=`）/ 鉴权 Header 模板（`X-API-Key: ${VAR}` 或
  `Authorization: Bearer ${VAR}`；`{VAR}` 名 = 主机首段（跳过 api/www/open/… 通用词）+ `_API_KEY`）
  / 端点（`\b(GET|POST|…)\s+(url|/path)`；说明取方法前的中文标签，剥列表符与「第 N 步」，
  空则取下一行；同源 URL 改写成相对模板、异源保留绝对；`{param}` 自动变 path/query 参数；
  `body: {…}` 合法 JSON 生成 body 参数（类型按示例值、`<占位>` 变说明），非 JSON 的 body
  忽略；URL 里含明文 key 换成 `${VAR}`；工具名从路径 snake 化去重）；**工具默认不启用**（P4）；
  明文密钥只放 `HttpDocSecret`（调用侧写保管库）。
- **UI** `lib/ui/pages/extensions_page.dart`：扩展页「导入 ▾ → 从接口文档创建（HTTP API 封装）」；
  HTTP 封装编辑器新增「从接口文档解析填充（给 Agent 的那份说明）」（`ext-http-doc-fill`，
  填充名称/slug/地址/请求头/槽位/接口，密钥写保管库）；共用 `_HttpDocImportDialog`
  （粘贴 → 解析 → 预览：名称/slug/地址/请求头/掩码密钥/提醒/接口列表与参数 → 应用）。
- **二进制响应** `lib/agent/mcp/extension_hub.dart` 的 `_callHttp`：2xx 且 Content-Type 非文本
  （xlsx/png/pdf/octet-stream…，判据用精确/后缀匹配）时不硬解，存进
  `<sandbox>/downloads/<tool>-<ts>.<ext>`，回 `[已保存二进制响应 <type>：downloads/…（N 字节）]`
  （模型可 `read_file`/`attach_image`）；`_callHttp` 多一个 `sandbox` 入参。
- **测试**：新增 `test/http_api_doc_import_test.dart`（7 例：用用户给的那份真实文档原文做 fixture，
  验 9 个接口名/方法/相对模板/参数/说明、slug=`qua`、`${QUA_API_KEY}`；Bearer / URL 内明文 key /
  异源 URL / 重名后缀 / 无 Key 提醒 / 错误）；`test/extension_hub_test.dart` 增 1 例（xlsx 二进制
  响应存 `downloads/`）；`test/extensions_page_test.dart` 增 1 例（导入菜单 → 解析 → 创建，
  apps.json 无明文、保管库有值、工具默认不启用）。

**改了哪些文件**

- 新增：`lib/models/http_api_doc_import.dart`、`test/http_api_doc_import_test.dart`
- 改：`lib/ui/pages/extensions_page.dart`、`lib/agent/mcp/extension_hub.dart`、
  `test/extension_hub_test.dart`、`test/extensions_page_test.dart`、
  `docs/EXTENSION_APPS_DESIGN.md`（§15.1）、`FEATURES.md`、`.memory/{ARCHITECTURE,GOTCHAS,STATE}`
  （`MAP.yaml` 已用生成器刷新）；版号仍 **0.10.0+1**。

**怎么验证**

```sh
flutter analyze --no-pub lib test          # 已跑：No issues found
flutter test --no-pub test/http_api_doc_import_test.dart        # 已跑：7/7
flutter test --no-pub test/extension_hub_test.dart              # 已跑：23/23
flutter test --no-pub test/extensions_page_test.dart            # 已跑：5/5
```

- 用户的样例文档解析结果：名称「问卷web」、slug `qua`、地址 `https://qua.kmmbkj.cn/`、
  请求头 `X-API-Key: ${QUA_API_KEY}`、槽位 `QUA_API_KEY`（值进保管库）、9 个接口
  （`admin_agent_ops` / `admin_prompt` / `admin_api_questionnaires` /
  `admin_api_questionnaires_slug` / `admin_import`(body: slug, content) / `admin_q_slug_edit` /
  `admin_q_slug_export` / `admin_q_slug_poster` / `admin_q_slug_poster_bg`），全部默认不启用。

**下一步 / 遗留**

- 未提交、未打标签、未推送。全量 `flutter test` 仍未跑完（shell 单次 60s 上限）。
- 解析是启发式的（中文标签 / 「第 N 步」/ `body: {…}` / `- 说明：METHOD URL`）：其他格式的文档
  可能识别不全 —— 生成的是可编辑草稿，缺的接口在编辑器里补；没有做「GET 文档 → 自动同步接口」
  （样例里 `/admin/agent-ops` 返回 markdown 文档，可二期做「按文档刷新工具清单」）。
- 二进制响应只存盘 + 回路径，没有自动把它挂成图像附件（图片类可让模型再 `attach_image`）。

---

## 2026-12-10 · **实现 E2 + E3：远程 MCP / mcp.json 导入 / HTTP API 封装 / 图片结果 / 会话级停用**

**需求**（用户）：E1 之后把 **E2**（MCP · 远程 HTTP/SSE、从 `mcp.json` 导入含明文密钥提取、
导出脱敏弹窗、残留进程等）与 **E3**（HTTP API 封装含 host allowlist / I2 / I6、图片结果、
会话级临时停用、调用统计）一起实现。

**做了什么**

- **模型** `lib/models/extension_app.dart`：`ExtensionKind.isImplemented` 改为 true（三种都接通）；
  `ExtensionApp` 增 `url` / `headers`（值支持 `${VAR}`，`varRefs` 一并扫描）；`ExtensionToolState`
  增 `httpMethod` / `urlTemplate` / `params`（新 `HttpParamSpec`：name / location(path|query|body) /
  type(string|integer|number|boolean) / required / enum / description）/ `bodyTemplate` / `copyWith`；
  `name` 改为可变（HTTP 接口名可编辑）；`ExtensionApp.hasHttpEndpoint`。
- **纯逻辑** 新增 `lib/models/extension_http.dart`：`httpToolInputSchema` / `effectiveToolSchema` /
  `httpHostAllowlist` / `resolveHttpHeaders` / `buildHttpRequestSpec`（`${VAR}` 槽位替换、`{param}`
  在 path/query 两段分别百分号编码、类型/枚举/必填校验、query 合并、**host allowlist（I6）**、
  body 模板（支持 `${VAR}`）与模型 body 参数合并）/ `HttpApiException`。
  新增 `lib/models/mcp_config_import.dart`：`parseMcpJson`（认 `{mcpServers:{…}}` 与顶层映射；
  stdio `command/args/env`、远程 `url/headers`）+ 明文密钥提取（env / args 的 `--k=v`·`--k v`·
  `K=V` / URL 查询串 / headers，`Bearer xxx` 只取 token）+ `snakeUpper` / `sanitizeVarName`。
- **MCP 远程** `lib/agent/mcp/mcp_client.dart`：新增 `openRemoteSession`（**Streamable HTTP 优先、
  失败回落 legacy SSE**，Header 注入）；`openStdioSession` 与它共用 `_connect`；
  `flattenToolText(outcome, {inlineImages})`。
- **运行时** `lib/agent/mcp/extension_hub.dart`：`statusFor/isUsable` 按 kind 校验（远程要 URL、
  HTTP 封装要至少一个接口）；`sessionFor` 按 kind 分派（httpApi 不走连接、远程走
  `openRemoteSession`）；`syncTools` 对 httpApi 直接返回；`buildTools(sessionId:)` 过滤**会话级
  临时停用**（`setSessionToolDisabled` / `sessionDisabledTools` / `sessionDisabledCount`，只在内存）；
  `_makeTool` 用 `effectiveToolSchema`、httpApi 走 `_callHttp`（`package:http` 发请求、非 2xx 记失败、
  结果过 `redactSecrets`、20000 字符截断、`tool.calls += 1`）；`ExtensionToolBundle` 增 image
  outbox（`addImages` / `takeImages`）—— MCP 图片结果不再塞进文本，只留一行说明。
- **图像通道** `lib/agent/agent_engine.dart`：`buildTools(sessionId: session.id)`；每次工具调用后
  `extBundle.takeImages()` → `MessageAttachment(kind: image, data: base64)` 交给
  `_attachToolImage(..., extra:)`，与路径图片一次 `_storeAttachments`（编号不撞名、受体积上限约束）。
- **状态层** `lib/state/app_state.dart`：`createExtension` 复制 `url/headers`。
- **UI** `lib/ui/pages/extensions_page.dart`：
  - 新增 `ExtensionsPage(initialSelectedId:)`；AppBar 增「导入 ▾ → 从 MCP 配置导入（mcp.json）」；
    导出前 `ext-export-dialog` 确认框（明说 N 个密钥槽位值不会被导出）；筛选 MCP/HTTP 按新语义；
  - `_McpImportDialog`（粘贴或 `FilePicker` 选文件 → 解析 → 逐条勾选 + 「提取明文密钥为槽位」
    开关默认开，预览只给掩码尾巴 → 创建扩展 + 写保管库）；
  - 编辑器按 kind 分流：stdio 命令/参数/env/cwd（原样）；远程 = URL + 请求头；
    HTTP 封装 = 服务地址 + 请求头 + 接口卡（method / URL 模板 / 说明 / 参数表 / 固定 body /
    启用）+ 只读「允许的主机」；`_validateDraft` 按 kind 校验；
  - 详情：HTTP 封装用「编辑接口」替换「同步工具清单」；工具行显示 `GET <url>` 与「已调用 n 次」；
    `_showSpec` 用 `effectiveToolSchema`；「端点与高级」按 kind 展示（远程 URL/Header、HTTP allowlist）。
  - **新文件 `lib/ui/widgets/session_extensions_pill.dart`**：输入栏「扩展 n」胶囊
    （`Key('session-extensions-pill')`，点开 = 本会话启用的扩展 + 逐扩展会话级临时停用开关）+
    缺密钥/配置不全时的「去配置」卡片（`SessionExtensionsNotice`，直达对应扩展详情）。
- **接线** `lib/ui/pages/home_page.dart`：`InputArea.afterMode = SessionExtensionsPill(session)`；
  输入区上方 `SessionExtensionsNotice(session)`。
- **测试**：新增 `test/extension_http_test.dart`（10 例：schema/allowlist/请求构建/参数校验/
  body 模板/缺槽位/Header/序列化往返）、`test/mcp_import_test.dart`（6 例）、
  `test/mcp_remote_test.dart`（3 例：真 `HttpServer` 走完 Streamable HTTP 握手→列工具→调用并验
  Header 送达；非法地址；两条传输都失败合并原因）；`test/extension_hub_test.dart` 增一组 6 例
  （远程分派 / HTTP 封装全链路（含 `/` 编码、body 合并、结果脱敏、api_key 剔除）/ 缺参枚举 /
  I6 主机拒绝 / 会话级停用 / 图片 outbox）；`test/extensions_page_test.dart` 增 2 例
  （mcp.json 导入向导、HTTP 封装详情页）；`test/extension_app_test.dart` 改 1 处断言。

**改了哪些文件**

- 新增：`lib/models/extension_http.dart`、`lib/models/mcp_config_import.dart`、
  `lib/ui/widgets/session_extensions_pill.dart`、`test/extension_http_test.dart`、
  `test/mcp_import_test.dart`、`test/mcp_remote_test.dart`
- 改：`lib/models/extension_app.dart`、`lib/agent/mcp/mcp_client.dart`、
  `lib/agent/mcp/extension_hub.dart`、`lib/agent/agent_engine.dart`、`lib/state/app_state.dart`、
  `lib/ui/pages/extensions_page.dart`、`lib/ui/pages/home_page.dart`、
  `test/extension_app_test.dart`、`test/extension_hub_test.dart`、`test/extensions_page_test.dart`、
  `docs/EXTENSION_APPS_DESIGN.md`（§15）、`FEATURES.md`（§7 扩展应用行）、
  `.memory/{ARCHITECTURE,GOTCHAS,STATE}` —— **版本号仍 0.10.0+1，未改 `pubspec.yaml`**。

**怎么验证**

```sh
flutter analyze --no-pub lib test                 # 已跑：No issues found
flutter test --no-pub test/extension_app_test.dart test/extension_http_test.dart \
    test/mcp_import_test.dart test/mcp_remote_test.dart test/extension_hub_test.dart \
    test/extensions_page_test.dart                # 已跑：64/64（61+3）
flutter test --no-pub test/home_flow_test.dart test/agent_image_attach_test.dart
flutter test --no-pub                             # 全量未跑完（shell 单次 60s 上限）
```

真机（`flutter run -d linux`）：①新建「MCP · 远程服务」填 URL + `Authorization: Bearer ${KEY}`；
②☰ 更多 → 扩展应用 → 导入 ▾ → 从 mcp.json 导入，粘一份带裸 key 的配置 → 定义文件里只剩 `${VAR}`、
值在保管库；③新建「HTTP API 封装」：服务地址 + 接口（POST /v1/geo/{city} 参数 city=path、
lang=query、limit=int body）→ 会话里勾选工具 → 调用一次 → 看结果脱敏与「已调用 1 次」；
④输入栏「扩展 n」胶囊点开 → 停用某扩展 → 该会话工具不再注入；
⑤把槽位清掉 → 会话输入区上方出现「去配置」卡片，点了直达该扩展详情。

**下一步 / 遗留**

- **未提交、未打标签、未推送**；版号仍 **0.10.0+1**（发版前一并 `dist/bump_version.sh`.
- 未做（已在设计 §15 挂账）：「残留进程检出与清理」（`mcp_dart` 不暴露 pid，也没自建 pid 记账）、
  按工具的结果体积上限 UI、HTTP 响应 JSONPath 抽取、调用统计按天/导出。
- 全量 `flutter test` 未跑完（shell 工具单次 60s 上限）；扩展相关 64 例 + home_flow +
  agent_image_attach 已单独跑绿。
- `.memory/MAP.yaml` 需刷新：`dart run tool/gen_memory_index.dart`（新增 6 个文件/多个符号）。
- 远程 MCP 只做了 Streamable HTTP 真链路测试（SSE 回落只验证到「失败原因合并」，没有起 SSE server）。

---

## 2026-12-10 · **设计（未实现）：扩展应用（外部 API / MCP 对接）+ 密钥走环境变量**

**需求**（用户）

用「扩展应用」的方式包装对接外部 API / MCP；鉴权需要的 api_key **用环境变量隐藏真实值**，
避免真实值经由消息发送到 LLM API；MCP 用 Dart 包 `mcp_dart`（pub.dev）。
**本轮只要方案和 UI，不考虑实现、不做框架设计**（不指定类名/模块/文件清单）。

**做了什么**（零 `lib/` 改动、零依赖变更、版号仍 **0.10.0+1**）

- 新增 **`docs/EXTENSION_APPS_DESIGN.md`**：概念模型（扩展应用 / 槽位 slot / 工具 / 保管库 vault）+
  三种类型（**MCP 本机进程 stdio**、**MCP 远程 HTTP/SSE**、**HTTP API 封装**）+ 状态机 8 态 +
  命名空间 `<slug>__<tool>`（须匹配 `^[a-zA-Z0-9_-]{1,64}$` 且**清洗稳定**，否则历史 `toolName` 断链）+
  **鉴权设计（重心）** + `mcp_dart` 能力核对清单 + 复用现有机制表 + 分期 E1–E4 + **待拍板 P1–P12** +
  明确不做 + 风险 + 验收清单。
- 新增 **`docs/mockups/extension_apps.html`**：单文件、零外部依赖、深浅色可切、图标全内联 SVG，
  令牌与画板结构照 `docs/mockups/resource_viewer.html`。8 块画板：①桌面双栏主页（左 300 列表 +
  右详情：状态条 / 密钥与环境 / 工具 / 高级 / 最近调用）②新建·编辑三类型表单 + 右侧 `${VAR}` 检测
  ③密钥填写弹层（剪贴板两条路径）+ **密钥泄漏自检**弹层 ④**从 `mcp.json` 导入向导（明文密钥自动
  提为槽位）** ⑤会话内效果（输入栏「扩展 n」胶囊 + 下拉、工具调用卡成功/缺密钥、审批弹窗、
  发给 Agent 的说明）⑥异常态 9 种 ⑦移动端两屏 ⑧尺寸规格表 + 徽标规范 + 6 步交互流程 + 安全不变量表。
- **核心设计结论（鉴权部分，本轮的思考重心）**：
  - 槽位 = 具名环境变量；解析顺序 **系统环境变量 → 应用内保管库 → 槽位默认值**，UI 必须显示命中来源；
    配置里写 `${VAR}`，**解析不到 = 调用硬失败并回「去配置」，绝不静默替换成空串**（空串→外部 401，
    排查成本极高，同 `shellCommandsConfigured` 的纪律）。
  - **七条安全不变量 I1–I7**：I1 密钥不进 schema；I2 **密钥不是参数**（schema 里
    `api_key/token/secret/...` 字段剔除，模型塞了就丢弃并回提示）；I3 **结果回显脱敏**
    （错误响应常回显 key；会话 XML / 日志 / 审批 arguments / debugPrint **四条路径共用同一个**
    脱敏函数）；I4 UI 恒掩码 + 只有「复制变量名」；I5 vault 仅本机 0600，**不进导出/同步/会话 XML/日志**；
    I6 HTTP 封装必须有 host allowlist（模型只能填声明的参数位，挡 SSRF）；I7「已配置」= 解析成功且去空白非空。
  - 平台差异写死在文案里：移动端读不到用户 `export` 的环境变量 ⇒ 一律落保管库但**术语仍是「环境变量槽位」**；
    **stdio 类型在 Android/iOS 不可用** ⇒ 新建入口置灰 + 列表标「桌面端专用」。
  - 两个"自证"入口（把安全承诺变成用户可点的东西）：「**查看发给 Agent 的说明**」（沿用工具管理页弹层）
    与「**密钥泄漏自检**」（扫 `sessions/*.xml` + `logs/` + 当前出站请求体，期望恒 0 命中）。
  - 复用而非新造：审批走现成 `config.toolApprovals[tool]` 0..3 × `AgentMode`；工具名单仍写会话
    `<tools>`（存储零新语义）；默认审批等级推荐 2；**首次连上默认全不启用**（20+ 工具白吃上下文）。
- 文档里两处**刻意不下结论**：`mcp_dart` 的实际 API（本仓库 `pubspec.lock` **没有**该包、
  pub 缓存也没有，且本机无外网，抓不到 pub.dev）⇒ 写成 §6 的「**接入首轮必须核对的清单**」，
  逐条标「以 pub.dev 实际 API 为准」，并在 §11 提醒 E1 第一步是「最小握手跑通」而不是先写 UI。

**改了哪些文件**

- 新增：`docs/EXTENSION_APPS_DESIGN.md`、`docs/mockups/extension_apps.html`
- 改：`.memory/STATE.md`（本节）
- **未改任何 `lib/` 代码、未动 `pubspec.yaml`**（按用户要求本轮不做实现与框架设计）

**怎么验证**

```sh
# 纯文档，无代码改动；渲染核对（沙箱 chromium 必须带 --no-sandbox）
/home/yimo/.cache/ms-playwright/chromium_headless_shell-1228/chrome-headless-shell-linux64/chrome-headless-shell \
  --headless --no-sandbox --disable-gpu --hide-scrollbars --window-size=1680,9000 \
  --screenshot=/tmp/ext.png file://$PWD/docs/mockups/extension_apps.html
```

- 已逐画板截图核对（浅色全高 7406px，无溢出/无错位；PIL 裁块复核表格与弹层），
  核对后 `.tmp/ext/` 已删除；文档里引用的既有符号已确认真实存在：
  `BuiltinTools.descriptions`（17 个）、`config.toolApprovals` / `requiresApproval` / `AgentMode`、
  会话 `<tools>`（`session_xml.dart`）、`ToolRegistry.maxResultCharacters=24000` +
  `resultCharacterLimits`、`home_page._moreMenu` / `_navigate`、`ApprovalCenter` 两栏弹窗、
  `ToolbarPill`、`AppPaths` 落盘布局、`python_runtime.childEnvironment()`（env 注入先例）。

**下一步 / 遗留**

- **等用户拍板 P1–P12**（一期做哪几种类型 / 工具名分隔符 / 默认审批等级 / 默认是否启用工具 /
  连接生命周期 / 密钥存储强度是否上系统钥匙串 / 移动端策略 / 导出与同步边界 / 脱敏能否关闭 /
  REST 封装的 body 自由度 / 内置模板 / stdio 工作目录），再按 E1→E4 分期实现。
- 未提交、未打标签、未推送；`pubspec.yaml` 仍 **0.10.0+1**。工作区里这两个 `docs/` 新文件是唯一改动。
- 需要拍板后才能定的实现前提：**`mcp_dart` 是否引入**（新依赖 + 版本 pin）、
  移动端 `Platform.environment` 的真实可得性（本机无外网、未真机验证，设计已按「读不到」兜底）。
- 本轮**刻意没做**（用户要求）：类/模块/文件级框架设计、`mcp_dart` 真实 API 验证、
  扩展定义的存储格式（JSON 字段表）、以及与 `packages/llm_api` 工具注册的接线设计。

---

## 2026-12-10 · **实现 E1：扩展应用（外部 API / MCP）+ 密钥走环境变量**

**需求**（用户）：上一轮的设计与 UI 全部接收（P1–P12 按推荐值），`mcp_dart` 可用就用，做 **E1**。

**做了什么**

- **模型与纯逻辑** `lib/models/extension_app.dart`（新增）：`ExtensionKind`（stdio / 远程 / HTTP 封装，
  后两种 E1 `isImplemented=false`）、`EnvSlot`、`ExtensionToolState`（含 `custom` 说明覆写、`gone` 下线、
  `strippedFields`）、`ExtensionApp`；纯函数 `sanitizeExtensionSlug` / `extensionToolModelName`
  （`<slug>__<tool>`，≤64 且**确定性**：超长时 FNV 短散列收尾）/ `scanVarRefs` / `resolveSlots`
  （env → 保管库 → 默认值；未声明的 `${}` 引用按必需）/ `applyVarTemplate`（缺值抛
  `ExtensionVarMissing`）/ `isSecretLikeField`+`stripSecretFields`+`dropSecretArguments`（I2）/
  `redactSecrets`（I3）/ `maskSecret`（I4）/ `slotValueIsConfigured`（I7）/ `extensionExportPayload`（I5）。
- **MCP 接入** `lib/agent/mcp/mcp_client.dart`（新增）：**对 `mcp_dart` 的薄封装** ——
  只暴露 `McpSession` 门面（`listTools / callTool / ping / close / isClosed / serverName / pid`），
  把 `Tool` / `Content` 转成 `Map`、把 `McpError` / `TimeoutException` / `ProcessException`
  翻成 `McpException` 并附 stderr 尾部（`stderrMode: normal`）。握手、`server/discover`
  与老 server 的 `initialize` 回落、反向请求应答全在 SDK 里。
  ⚠️ 上一轮我误判「装不到 `mcp_dart`」写了自研 JSON-RPC 客户端，本轮已删掉换成 SDK
  （`pubspec.yaml` 加 `mcp_dart: ^2.4.5`，**其余 129 个依赖锁定版本一字未动**）；
  误判原因见 GOTCHAS §40 第一条。

- **运行时** `lib/agent/mcp/extension_hub.dart`（新增，`ChangeNotifier`）：按需连接 + 空闲回收
  （默认 5 分钟，`keepAlive` 可常驻）+ `syncTools`（新增/下线只标 `gone`、用户覆写的说明不被覆盖、
  server 描述先脱敏再入库）+ `buildTools()` 产出 `ExtensionToolBundle{tools, approvalDefaults,
  approvalNotes}` + 最近调用环形日志（记「已脱敏 N 处」）+ `selfCheck()`。移动端 stdio ⇒ `unsupported`。
- **存储** `lib/data/extension_repository.dart`（新增）+ `AppPaths`：`extensions/apps.json`（**无值**，
  写前再剥一次密钥项默认值）、`extensions/vault.json`（0600，POSIX 上尽力 `chmod`）、
  `secretValues()`（只认被声明为密钥的槽位）、`scanLeaks()`（扫 `sessions/*.xml` + `logs/` + 定义，
  **只报变量名与位置**）。坏 JSON 一律退化成「没有扩展」，不影响启动。
- **接线**：`AppState`（`extensionRepository` / `extensionHub` / CRUD / `agentToolCatalog` /
  `extensionToolLabels` / `load()` 里 `refreshExtensions()` / `dispose`）；`SessionController.extensions`
  → `AgentEngine(extensions:)`；`AgentEngine.run` 把 `extBundle.tools` 并进**同一个** `ToolRegistry`，
  审批取 `config.toolApprovalLevel(name, fallback: extBundle.approvalDefaults[name])`（新增 `fallback`
  参数，内置工具行为不变）、审批 note 补「密钥不在参数里」；`home_page` ☰ 更多 →「扩展应用」+
  会话「更多操作 → 扩展应用工具」；`templates_page` / `template_wizard_page` 工具 chips 增「扩展应用工具」分组。
- **UI** `lib/ui/pages/extensions_page.dart`（新增）：照画板①③⑤做 —— 双栏（≥1100）/ 窄屏 push；
  详情含状态条（+「密钥泄漏自检」）、**密钥与环境**表（来源徽标 / 掩码 / 复制**变量名** / 清除 / 添加槽位）、
  工具表（勾选 / 审批等级 / 「查看发给 Agent 的说明」/ 已剔除字段提示 / 下线标记）、端点与高级、最近调用；
  编辑器右侧 `${VAR}` 自动检测与「登记为槽位」；密钥弹层沿用模型服务页的剪贴板经验（GOTCHAS §27）。
  只用 `colorScheme` 派生色，零新增硬编码色值。
- 测试新增 **3 个文件 38 例**：`test/extension_app_test.dart`（命名稳定性、`${VAR}` 解析与硬失败、
  鉴权字段剔除、脱敏/掩码、导出无值）；`test/extension_hub_test.dart`（假 `McpSession` 验：缺槽位不注入、
  调用丢鉴权参数、结果与错误与说明三处脱敏、同步清单的新增/下线/保留用户覆写、apps.json 无值 +
  vault 有值、自检抓到明文，**外加一条真进程集成用例**：python 写的假 MCP server 交给
  `openStdioSession`，验 mcp_dart 握手/列工具/调用 + 密钥确实进了子进程 env 且结果被脱敏，
  无 python3 时自动 skip）；`test/extensions_page_test.dart`（填值前后状态翻转 + 掩码 + 落盘、
  同步→默认不启用→勾选→写盘、说明弹层无 `"api_key"`）。

**改了哪些文件**

- 新增：`lib/models/extension_app.dart`、`lib/agent/mcp/mcp_client.dart`、
  `lib/agent/mcp/extension_hub.dart`、`lib/data/extension_repository.dart`、
  `lib/ui/pages/extensions_page.dart`、`test/extension_app_test.dart`、
  `test/extension_hub_test.dart`、`test/extensions_page_test.dart`
- 改：`lib/core/app_paths.dart`（`extensionsDir/appsFile/vaultFile` + `ensureDirs`）、
  `lib/models/app_config.dart`（`toolApprovalLevel` 加 `fallback`）、
  `lib/agent/agent_engine.dart`（`extensions` 参数 + `extBundle` 注册/审批/note）、
  `lib/session/session_controller.dart`、`lib/state/app_state.dart`、
  `lib/ui/pages/home_page.dart`、`lib/ui/pages/templates_page.dart`、
  `lib/ui/pages/template_wizard_page.dart`、`docs/EXTENSION_APPS_DESIGN.md`（新增 §14 偏差）、
  `FEATURES.md`（§7 一行）、`.memory/{STATE,ARCHITECTURE,GOTCHAS}`（不变量 34 / §40）
- **未改**：`pubspec.yaml`（版号仍 **0.10.0+1**，没加任何依赖）、会话 XML 格式、`index.json`、
  `CatalogIndex.version`

**怎么验证**

```sh
flutter analyze --no-pub lib test                 # 已跑：No issues found
flutter test --no-pub test/extension_app_test.dart \
    test/extension_hub_test.dart test/extensions_page_test.dart   # 已跑：38/38
flutter test --no-pub                             # 已跑：668 passed / 1 skipped / 0 failed
```

真机（`flutter run -d linux`，需要本机有 node/npx 才能跑 stdio server）：
①☰ 更多 → 扩展应用 → 新建（stdio）：`npx` + `-y @amap/amap-maps-mcp-server`；
②在终端 `export AMAP_MAPS_API_KEY=…` 后重启应用 → 槽位来源显示「系统环境变量」；
③点「同步工具清单」→ 工具表出现、**默认一个都没启用** → 勾 2 个；
④会话「更多操作 → 扩展应用工具」勾上 → 发一句话让它调；
⑤审批弹窗里鉴权位显示 `${VAR}（已注入）`而不是值；
⑥「密钥泄漏自检」应报 0 命中；`grep` 会话 XML 搜不到那串 key；
⑦把变量清掉 → 列表变「缺密钥」，会话里该工具直接不出现（而不是调了必挂）。

**下一步 / 遗留**

- **未提交、未打标签、未推送**；没跑打包。发版前按惯例 `dist/bump_version.sh`。
- E2 待做：**MCP 远程（HTTP/SSE）**、`mcp.json` 导入向导（把裸 key 提成槽位）、导出/同步边界弹窗、
  输入栏「扩展 n」胶囊、残留进程检出与清理、缺密钥时**会话内**的「去配置」失败卡。
- E3：HTTP API 封装类型（host allowlist / I6）、MCP 图片结果进图像通道、结果上限按工具调。
- **pid 残留**：`mcp_dart` 不暴露子进程 pid ⇒ 状态条不显示 PID、左列的「残留进程」提示位
  E1 未做；要做得自己记账（启动时写 pid 到 `<root>/extensions/pids.json` 并在启动时探活）。
- 协议版本没钉死（用 SDK 默认 stable：先探 `server/discover` 再回落 `initialize`）——
  真机接第一个现网 server 时留意有没有奇异 server 因探活而报错，必要时按扩展加开关。
- 已知限制：stdio 一扩展一条共享连接、调用**串行**；`notifications/tools/list_changed` 未订阅（手动同步）；
  `prompts` / `resources` 通道不做；保管库权限在 Android 共享存储上无 POSIX 语义（UI 已注明）；
  模板/向导的扩展工具名在扩展删除后会残留在旧模板里（读旧档语义不变，不迁移）。

---

（已提交，未打标签、未推送）

- 把「会话资源查看器 V1–V3 + 本轮 4 个修复」整批收干：版号
  `dist/bump_version.sh -m 0.10.0 -c` → **0.10.0+1**
  （`pubspec.yaml` + `lib/core/app_version.dart`，
  `flutter test --no-pub test/app_version_test.dart` 已跑通过）。
- 提交（**唯一一笔**，`git log -1`）`feat(files): v0.10.0 — 资源查看器内置预览与弹窗，修 Linux WebView 崩溃/全屏`，
  工作区干净。**按用户要求：未打标签、未推送。**
- 本批含（细节见下面几节）：资源查看器 V1–V3（数据层 + 桌面浏览 + 内置预览）、
  覆盖层改桌面居中弹窗 + 最大化/还原、Linux WebKit GBM/EGL abort 加固 + 硬崩探针、
  音视频改走系统播放器 + 播放失败探测、宿主窗口全屏否决、长 md 溢出修复、
  窗口预设尺寸 `1280x960 → 1440x960`（`lib/models/app_config.dart`，用户本地改动一并入库）。
- 需要发版时（推 tag 会串行触发 android / linux-deb / windows 三个 build workflow
  与 `publish-gitcode`）：
  ```sh
  git tag -a v0.10.0 -m "v0.10.0" HEAD   # HEAD = 那笔 v0.10.0 提交
  git push origin main v0.10.0
  ```
  ⚠️ 本轮改了 Linux runner（`main.cc` / `my_application.cc`），**CI 出包前无需额外动作**，
  但本地旧构建产物要 `flutter clean` 才会重编 runner。

---

## 2026-12-10 · **修**：视频「全屏」把整个应用甩进全屏且回不来 + 弹窗补真·最大化

**实测定位**（`.tmp/wk/wkfs.c`，用 `v.webkitEnterFullscreen()` 触发，看宿主窗口状态）

| 做法 | 结果 |
|---|---|
| 什么都不做 | 宿主窗口 `GDK_WINDOW_STATE_FULLSCREEN=1` 并**一直停在全屏** —— CSD 头栏在全屏态不显示窗口按钮 ⇒ 没有退回路径（就是用户报的第二条） |
| `g_signal_connect("enter-fullscreen")` + `stop_emission` | **无效**（默认处理已经跑过了） |
| `window-state-event` 里 `gtk_window_unfullscreen()` | **有效**（窗口尺寸不动） |

**做了什么**

- `linux/runner/my_application.cc` 新增 **`on_window_state_event`**（`activate` 里
  `g_signal_connect(window, "window-state-event", …)`）：只要看到 FULLSCREEN 落上就
  `gtk_window_unfullscreen()` 并返回 FALSE（继续派发给 GTK/FlView）。本应用没有任何
  需要全屏的界面，所以一票否决。效果：点视频的 fullscreen 按钮 ⇒
  **视频在它自己的 WebView 区域内铺满**（这就是「视频窗变大了」），应用尺寸不变，
  再点一次还原；**必须重新编译**（改了 C++）。
- 补上真正的放大/还原入口（不再依赖 WebView 里那个原生按钮）：
  `_FilesOverlayState` 新增 `_maximized` + 头栏按钮 **`Key('files-overlay-maximize')`**
  （`fullscreen` ⇄ `fullscreen_exit`）+ 键盘 **`F`**；`_overlayShell` 变成
  「`_maximized` 或窗口太小 ⇒ `Dialog.fullscreen`，否则居中弹窗」。
  **整屏态下 Esc 先还原、再按才关窗**（不能把人困在整屏里），
  tooltip 同步成「还原弹窗大小（F / Esc）」。
- 测试：`覆盖层：预览动作进居中弹窗、→ 翻页、窄窗口退回整屏、Esc 关闭` 扩到
  20 例里的一条完整路径：⤢ → 整屏（close.dx<60）→ Esc → 退回弹窗（>100）且窗还开着
  → `f` → 整屏 → `f` → 弹窗 → 窄窗整屏 → 宽窗弹窗 → Esc 关。键名坑：
  字母键是 `LogicalKeyboardKey.keyF`（没有 `.f`）。
- 文档：`docs/RESOURCE_VIEWER_DESIGN.md` §6.4、`FEATURES.md` §7、
  `.memory/GOTCHAS.md` §39（新增一条：别拿 `enter-fullscreen` 当拦截点）、
  `.memory/ARCHITECTURE.md` 不变量 33。

**怎么验证**

```sh
flutter analyze --no-pub lib test                     # 已跑：No issues found
flutter test --no-pub test/session_files_view_test.dart   # 已跑：20/20
flutter test --no-pub                                 # 已跑：全量绿
flutter clean && flutter run -d linux                 # 改了 runner，必须重编
```

- 真机：①双击 mp4 → 弹窗里点视频的 fullscreen 按钮 → **应用不再全屏/不再卡住**，
  视频在弹窗里铺满；再点一次还原；②点弹窗头栏 ⤢（或按 `F`）→ 整屏；再按 ⤡
  或 `Esc` → 退回弹窗；再 `Esc` → 关闭。

**遗留**

- 一票否决宿主窗口全屏是**全局**的：以后若真要加「图片全屏查看器」之类的
  应用级全屏，得先给这个钩子加一个「我们主动请求全屏」的例外（比如先置个标志）。
- 否决只在 Linux runner 里（Windows/macOS 的 WebView 全屏走各自的宿主代码，本轮没动）。

---

## 2026-12-10 · **修**：视频播不出（本机缺解码器）+ 覆盖层长 md 溢出

**用户实测反馈的两条**

1. **视频播放失败**（上一轮的 GBM abort 已经不再退出了 ⇒ 环境变量加固生效）
2. 双击 md 文档 → `The overflowing RenderFlex has an orientation of Axis.vertical …
   Could not create … constraints: BoxConstraints(0.0<=w<=1160.0, h=644.0)`

**问题 2 的根因与修法**（真 bug，已修）

- 覆盖层/弹窗的舞台在 `Expanded` 里 = **有界**高度，而 `FilePreviewStage._buildText`
  直接把 `markdownView()` / `SelectableText` 原样塞进去（无滚动容器）→ 长文必溢出。
- 修：md 与正文两路都改成
  `SelectionArea → ConstrainedBox(maxHeight: compact ? 260 : ∞) → SingleChildScrollView → 正文`。
  顺带把预览栏（compact）的长文钉在 260 高内滚（原来会把卡片撑到几千像素）。
- 回归用例 `覆盖层：长 md 自带滚动（不再 RenderFlex overflow）`：1700×1000、
  120 行长 md，**双击**条目进弹窗 → 断言弹窗内有 `SingleChildScrollView`、
  `takeException()` 为 null。**已验证反向**：把舞台改回裸 `markdownView()` 该用例即失败。
  ⚠️ 这条用例里正文是真实 I/O，必须 `pump(120ms) + runAsync(Future.delayed(zero))`
  交替推进（GOTCHAS §14），只 `pump(300ms)` 会停在加载态 → 断言 0 匹配（我踩过）。

**问题 1 的结论：不是本应用的 bug，是系统缺解码器 + 出口给错**

- 实测本机（`gst-inspect-1.0`）：有 `aacparse`/`h264` 的 **typefind**，但
  `avdec_h264` / `vaapih264dec` / `openh264` **一个都没有**（grep 计数 0）
  → WebKitGTK 对 H.264/AAC **根本无从解码**，`<video>` 必然 `error.code = 4/3`。
  要能播得装系统包：`sudo apt install gstreamer1.0-libav`（或 `gstreamer1.0-plugins-bad`）。
  **没有为此加任何播放器依赖**（`media_kit` 等仍在 GOTCHAS §39 的黑名单里）。
- 另一个真问题：底栏「外部打开」走的是 `openInEditor(path, config.editorCommand)`，
  而 `editorCommand` 一般是 `code --goto {file}` ⇒ 拿编辑器开 mp4 必然「播放失败」。
  修：
  - `lib/models/sandbox_file.dart` 新增 **`SandboxFile.isMedia`**（video||audio，唯一出处）；
  - `lib/util/editor_launcher.dart` 新增 **`openWithSystemDefault(path)`**
    （`open` / `cmd start` / `xdg-open`，**忽略 `editorCommand`**）；
  - `session_files_view.dart` 的 `_openExternal` 按 `file.isMedia` 分派：媒体 →
    系统默认程序（mpv/VLC 自带解码，真能播），其余仍走编辑器命令；
    两处按钮文案对媒体改成**「系统播放器」**（预览栏动作条 + 弹窗底栏）。
- 新增**播放失败探测**（`_MediaPreviewState._startProbe`，仅 Linux）：建好会话后
  每 600ms（最多 10 次）用 `runJavaScriptReturningResult` 读
  `document.querySelector('video,audio')` 的 `error.code` / `readyState`；
  拿到 `error:` 就换成提示卡「内置播放器放不出这个文件 · <人话原因>」+
  **`Key('media-preview-external')` 「用系统播放器打开」**。
  读不到（平台不支持回读 / 没媒体元素）就**什么都不说**，避免误报。
  `_mediaFailureText(code)` 是 code→文案的唯一出处（4 = 明确点名 `gstreamer1.0-libav`）。
- `linux/runner/main.cc` 加了逃生口：`export XCHAT_WEBKIT_HW_ACCEL=1` 时
  **一个 `WEBKIT_*` 都不设**（想在硬解上做对比实验的用户 / 排查用）。

**改了哪些文件**

- 改：`lib/ui/widgets/file_preview_stage.dart`（舞台滚动 + 播放探测 + `_StageNote`
  的 action 复用）、`lib/ui/widgets/session_files_view.dart`（媒体走系统播放器、
  按钮文案）、`lib/util/editor_launcher.dart`（`openWithSystemDefault`）、
  `lib/models/sandbox_file.dart`（`isMedia`）、`linux/runner/main.cc`（逃生口）、
  `test/session_files_view_test.dart`（+1 例 → 本文件 **20 例**）、
  `.memory/{STATE,GOTCHAS,ARCHITECTURE,MAP}`、`FEATURES.md`

**怎么验证**

```sh
flutter analyze --no-pub lib test                                   # 已跑：No issues found
flutter test --no-pub test/session_files_view_test.dart             # 已跑：20/20
flutter test --no-pub                                               # 见下（全量 630）
```

- 真机（改 Dart + runner：**`flutter clean && flutter run -d linux`** 一次）：
  ①双击长 md → 弹窗内正文可滚、控制台无 overflow；
  ②双击 mp4 → 若本机没解码器，几秒内出现「内置播放器放不出这个文件…装
  gstreamer1.0-libav」+「用系统播放器打开」，点了应真的拉起 mpv/VLC；
  ③想验证内置播放本身没问题：`sudo apt install gstreamer1.0-libav` 后再双击；
  ④`XCHAT_WEBKIT_HW_ACCEL=1 flutter run -d linux` 可回到「未加固」状态复现崩溃。

**遗留**

- 探测只在 Linux 跑（Android/Windows/macOS 的系统 WebView 自带 H.264/AAC）。
- 探测窗口 6 秒；用户在 6 秒后才点播放的极端场景仍会看到黑框（底栏按钮文案已对）。
- 弹窗不可拖拽改大小；V4/V5 仍未做。

## 2026-12-10 · **改**：桌面端双击预览 = 居中弹窗（不再是整屏覆盖层）

**需求**（用户）：「桌面端双击查看图片/音频/视频/md 文档时，能改为弹窗显示吗」

**做了什么**

- `lib/ui/widgets/session_files_view.dart`：`_FilesOverlay` 的外壳从写死的
  `Dialog.fullscreen` 改出新方法 **`_overlayShell({background, child})`** ——
  四种内容（图片 / 音视频 / md / 文本·Office）**共用同一条路径**（双击条目、
  预览栏「预览」动作、无预览栏的窄断点全是 `_showOverlay`），所以只改外壳一处：
  - 窗口 ≥ `kFilesOverlayDialogMinWidth(760) × kFilesOverlayDialogMinHeight(520)`
    ⇒ `Dialog`（居中、圆角 14 + `outlineVariant` 描边、`elevation 8`、
    `insetPadding = kFilesOverlayDialogMargin(48)`、`clipBehavior: antiAlias`），
    尺寸 = `min(窗口 - 2*margin, kFilesOverlayMaxWidth(1240) / MaxHeight(900))`；
    点蒙层即关（`showDialog` 默认 `barrierDismissible`）。
  - 窗口更小 ⇒ 仍 `Dialog.fullscreen`（弹窗在这种尺寸里没法看）。
  - **key 与交互一字未改**：`files-overlay` / `-close` / `-pos` / `-next` /
    `-zoom` / `-zoom-in` / `-stage`，键盘 `← → + - Esc`、缩放、引用到对话、
    复制路径、外部打开全保留；`Key('files-overlay')` 挂在两种外壳上，
    所以既有断点测试（`<1000 去预览栏`）不受影响。
- 新常量集中在「尺寸规格」段（`dart:math as math` 引入做 `min`）。
- 测试：`test/session_files_view_test.dart` 原「覆盖层」用例改名并加了几何断言
  （1700×1000 时 `files-overlay-close` 的 `dx > 100` = 居中弹窗；把
  `tester.view.physicalSize` 改成 700×900 → `dx < 60` = 整屏；改回 1700×1000
  又回弹窗）——**同一个已打开的覆盖层**在窗口尺寸变化时当场切外壳。
  本文件 **19 例**。
- 文档同步：`docs/RESOURCE_VIEWER_DESIGN.md`（§6.4 标题/正文、§5 交互表「双击条目」、
  断点表 820–999 行、V3 行）、`FEATURES.md` §7「产出文件浏览」行。

**怎么验证**

```sh
flutter analyze --no-pub lib test                                  # 已跑：No issues found
flutter test --no-pub test/session_files_view_test.dart            # 已跑：19/19
flutter test --no-pub                                              # 见下（全量）
```

- 真机（`flutter run -d linux`，改了 Dart 侧热重载即可）：①资源视图里**双击**
  `shot.png` / `report.md` / `voice.mp3` / `video.mp4` → 出现**居中弹窗**，四周能看到
  主界面并带投影圆角；②点弹窗外蒙层 / `Esc` / 头栏 ✕ 都能关；③`← →` 翻页、
  `+ -` 缩放图片仍生效；④把窗口拖到 <760 宽 → 自动退回整屏。

**下一步 / 遗留**

- 弹窗尺寸是常量上限（1240×900），**不可拖动改大小**、不记忆上次尺寸；要做「可拖分栏」
  得给 `Dialog` 外面再套 resize 手柄（一期没引依赖）。
- 窄断点（<1000）没有预览栏，**单击**条目只是选中（不可见），要进弹窗仍需双击 ——
  与改动前一致；若想让窄屏单击即开弹窗，改 `_onCardTap` 按断点分派即可。
- V5（移动端全屏资源页）仍未做，届时移动端复用同一 `_FilesOverlay`（窄屏天然走整屏）。

## 2026-12-10 · **修**：Linux 资源查看器双击音频/视频 ⇒ 整个程序退出（WebKitGTK GBM abort）

**现象 / 根因**（`flutter run -d linux`，日志 `Could not create GBM EGL display:
EGL_NOT_INITIALIZED. Aborting...` + `Lost connection to device`）

- 字符串在 **libwebkit2gtk-4.1**（`strings` 定位到
  `Source/WebCore/platform/graphics/gbm/GraphicsContextGLTextureMapperGBM.cpp::
  prepareForDisplay()`）：WebKit 建 GBM EGL display 失败时**直接 `abort()`**，
  不是可 catch 的异常 —— V3 的「视频/音频走 `webview_all` 内嵌播」正好踩上。
- 本机 GBM EGL **确实是坏的**（用 python ctypes 直接验：
  `eglInitialize(gbm_device(/dev/dri/renderD128))` → err `0x3001`
  = `EGL_NOT_INITIALIZED`；`card1` 同样）。旁证：`libEGL warning: pci id …
  10de:1c02, driver (null)` / `DRI2: failed to create screen`
  （NVIDIA 专有驱动 + mesa 无对应 DRI 驱动）。
- 独立复现（`.tmp` 里的最小 C 程序，已删）：`WEBKIT_WEB_RENDER_DEVICE_FILE=
  /dev/dri/renderD128` + 一个播视频的页面 ⇒ 同一行日志 + **主进程 core dump
  (rc=134)** —— 证明死的是宿主进程，Dart 侧无从兜。
- 顺带发现：本机 GStreamer 缺 `gst-libav`/`plugins-bad` ⇒ **H.264/AAC 在 WebKit 里
  根本放不出来**（黑屏，不是崩），mp3(vorbis… ) 走 mpg123 可以。属系统前提。

**做了什么**（两层防护，零新依赖）

- **① 绕开 GBM 路径**：`linux/runner/main.cc` 在 `g_application_run` 前
  `setenv(..., overwrite=0)` 四个开关 —— `WEBKIT_DISABLE_DMABUF_RENDERER` /
  `WEBKIT_DMABUF_RENDERER_DISABLE_GBM` / `WEBKIT_GST_DISABLE_GL_SINK` /
  `WEBKIT_WEBGL_DISABLE_GBM`（各关掉一条会建 GBM EGL 的路径：dmabuf 合成器 /
  GBM 缓冲分配 / GStreamer GL 视频 sink / WebGL）。
  **实测**：前两个都能挡下上面那个 repro 的 abort；网上常被推荐的
  `WEBKIT_DISABLE_COMPOSITING_MODE=1` **挡不住**（仍然 core dump）—— 别再拿它当解药。
  `overwrite=0` 保证用户自己 export 过就以用户为准（也方便反向对比测试）。
- **② 硬崩探针（自我愈合）**：`lib/ui/widgets/file_preview_stage.dart`
  新增顶层常量 `kMediaWebViewProbeKey`（`SharedPreferences:
  files_media_webview_probe`）。`_MediaPreviewState._start()` 在
  `WebViewSession.create` **之前**置位，软失败（`session == null` / 抛异常）
  与 `dispose()` 都清位 ⇒ 位还留着 = 上次进程是被 abort 带走的 ⇒ 本次**不建 WebView**，
  渲染提示卡（`Key('media-preview-retry')` 「重试内置播放」= 清位重跑一次）。
  探针只在 `Platform.isLinux` 生效；读不到 SharedPreferences 时整套逻辑自动退化成
  「无探针」（不能因为存储不可用就不让人播）。
- `_StageNote` 加了可选 `actionLabel` / `actionKey` / `onAction`（提示卡从此能带动作按钮）。
- 文档同调：`docs/RESOURCE_VIEWER_DESIGN.md` §12 新增一条（含「别拆这两层」与
  「缺解码器是黑屏不是崩溃」）、`FEATURES.md` §7「产出文件浏览」行补 Linux 前提、
  `.memory/ARCHITECTURE.md` 不变量 33 舞台段、`.memory/GOTCHAS.md` §39 新增一条。

**改了哪些文件**

- 改：`linux/runner/main.cc`、`lib/ui/widgets/file_preview_stage.dart`、
  `test/session_files_view_test.dart`（+2 例）、
  `docs/RESOURCE_VIEWER_DESIGN.md`、`FEATURES.md`、`.memory/ARCHITECTURE.md`、
  `.memory/GOTCHAS.md`、`.memory/STATE.md`、`.memory/MAP.yaml`（生成器刷新）
- 入口 / 布局 / 扫描层 / `pubspec.yaml`（仍 **0.9.7+1**）零改动

**怎么验证**

```sh
flutter analyze --no-pub lib test                                    # 已跑：No issues found
flutter test --no-pub test/session_files_view_test.dart              # 已跑：19/19
flutter test --no-pub                                                # 已跑：629 passed, 1 skipped
```

- 新增用例（`if (!Platform.isLinux) return;` 守卫）：①探针位残留 ⇒ 舞台出现
  「已暂停内置播放」提示卡 + 「重试内置播放」，且预览栏**没有**永远转圈的加载态；
  点重试 ⇒ 提示卡消失、不抛异常。②媒体舞台收尾（切到图片条目触发 dispose）后
  探针位不残留（否则下次启动会被误挡）。
  **注意时序坑**：探针要读 SharedPreferences（真实异步），假时钟里必须
  `await tester.runAsync(() async => Future<void>.delayed(Duration.zero)); await tester.pump();`
  才会落到 UI，否则断言 0 匹配。
- **必须重新编译**（改了 C++ runner，热重载不够）：
  `flutter clean && flutter run -d linux`，然后双击 `video.mp4` / `voice.mp3`：
  ①程序不再退出；②mp3/ webm 应能真播；③H.264 mp4 若黑屏 → 装
  `gstreamer1.0-libav`（或直接用「外部打开」）；④网页搜索那条 WebView 链路同样受益
  （以前也在这条 GBM 路径上）。
- 想验证「探针」这条兜底：`sqlite`式手工写偏好消息太绕，直接
  `HOME=… flutter run` 后把 `~/.local/share/<app>/…` 里的
  `files_media_webview_probe` 手工置 true 再启动即可（或跑上面的用例）。

**下一步 / 遗留**

- 探针是**全局单位**：覆盖层与预览栏同时挂着两个 `MediaPreview` 时，先 dispose 的那个
  会把位清掉（残留判定的窗口变窄，不影响正确性）。要更精确得改成「路径 + 时间戳」记账。
- `WEBKIT_DISABLE_DMABUF_RENDERER=1` 的代价是页面合成/视频回退 CPU（本地播放与正文
  抽取两种用途无感）；若以后要按机器能力自适应，可在 runner 里探一次
  `eglInitialize(GBM)`（需要 `libgbm-dev` 构建依赖，一期没引）。
- Linux 侧仍**不装解码器就不播 H.264/AAC**：一期不做「引导用户装 gstreamer1.0-libav」。
- V4/V5（turn 结束重扫、未读圆点、移动端全屏资源页）仍未做（见上一节）。

## 2026-12-09 · **V3+**：资源查看器内置打开图片 / 视频 / 音频 / md（零新依赖）

**需求**（用户）：「程序内置支持打开图片/视频/音频/md文件」—— 推翻 P2「音视频只给元数据卡」。

**做了什么**

- 新增 **`lib/ui/widgets/file_preview_stage.dart`**：舞台渲染的唯一出处
  `FilePreviewStage(file, repository, zoom, compact)`。
  - 图片 → `ImagePreview`：`InteractiveViewer` 1–6 倍 + 双击复位（共用外部
    `TransformationController`，覆盖层的 `− % +` 与舞台同一个缩放）。
  - **视频 / 音频 → `MediaPreview`：复用已有的 `webview_all`**
    （`WebViewSession.create(mode: shared)` → `setJavaScriptMode` →
    `loadRequest(Uri.file(path))`，系统 WebView 的 HTML5 原生播控）。
    **没有新增任何依赖**（不引 `video_player` / `audioplayers` / `media_kit`）；
    会话在 `didUpdateWidget`（换文件）与 `dispose` 里 `close()`，
    创建失败 / 平台没有 WebView 实现一律退化成提示卡，不抛异常。
  - **Markdown → `markdownView()`**（不变量：不许另写渲染器）；
    文本 / 代码 / CSV / JSON / yaml… → 等宽 `SelectableText`，
    走 `SandboxRepository.readTextPreview`（上限 `kMaxTextAttachmentChars`，截断有标记）。
  - **Office(docx/xlsx/pptx) → `extractOfficeText`** 抽正文按文本渲染（复用既有能力，
    没在查看器里再写 zip 解析）；`.doc/.xls/.ppt` 与 pdf 等仍只给元数据 + 外部打开。
  - 任何一路读不出 / 文件已失效 → `_StageNote` 软提示（不整页报错）。
- **`lib/ui/widgets/session_files_view.dart`**：
  - 预览栏舞台改接 `FilePreviewStage`（原来只有图片 + 骨架），`_stageBox` 支持
    `minHeight`（媒体 190）；面板持有 `TransformationController _zoom`（dispose 释放）。
  - `_FilesOverlayDialog`（V2 的元数据弹窗）**换成 `_FilesOverlay` 整屏覆盖层**
    （`Dialog.fullscreen`）：头 40（✕ · 名称 · 相对路径 · 大小 · 修改时间 · `n/N` · ‹ ›）
    / 中 `FilePreviewStage` / 底 44（`− % +`、适合窗口、引用到对话、复制路径、外部打开）；
    键盘 `← → + - Esc`（`Focus.onKeyEvent`）；翻页范围 = 当前筛选+排序结果（所见即所得）。
  - 删掉本文件里重复的 `fileKindIcon` / `formatSandboxModified`（移到 stage 文件，单一出处）。
- 入口/布局/扫描层**没动**；顶栏「资源 n」与断点常量同上一轮。

**改了哪些文件**

- 新增：`lib/ui/widgets/file_preview_stage.dart`
- 改：`lib/ui/widgets/session_files_view.dart`、`test/session_files_view_test.dart`
  （新增一组 5 例：md 渲染 / 文本等宽 / 图片舞台有界不炸 / 视频+音频软降级 /
  覆盖层翻页+Esc；本文件共 **17 例**）、`docs/RESOURCE_VIEWER_DESIGN.md`（§2.1 表 + §11 P2 改口）、
  `FEATURES.md`（§7 产出文件浏览一行改写）、`.memory/ARCHITECTURE.md`（不变量 33 补舞台段）、
  `.memory/GOTCHAS.md`（§39 补两条：别加播放器依赖、舞台必须有界）

**怎么验证**

```sh
flutter analyze --no-pub lib test
flutter test --no-pub test/sandbox_file_test.dart test/sandbox_repository_test.dart     test/session_files_view_test.dart      # 已跑：62/62（28 + 17 + 17）
flutter test --no-pub                      # 已跑：627 passed, 1 skipped
```

- 真机要点（Linux/Windows/Android 都要看一眼）：①点 mp4/mp3 → 预览栏出现系统 WebView
  播控并能播；②整屏覆盖层里 `←/→` 翻页、`+/-` 缩放图片、`Esc` 关；③打开 `report.md`
  应渲染标题/表格/代码块（不是原始井号）；④`plot.py`/`sales.csv` 等宽可选中复制；
  ⑤Linux 上若缺 gstreamer 插件导致黑屏，属编码支持问题 —— 提示卡 + 外部打开仍可用。

**下一步 / 遗留**

- V4（turn 结束重扫 + 未读圆点 + 引用联动）、V5（移动端全屏资源页）仍未做。
- 覆盖层的**文本/Office 长文**目前跟随外层滚动，没有独立滚动条；音频只有原生控件
  （无波形/时长占位画）。
- 视频在预览栏里被钉成 200px 高（16:9 会留黑边），想自适应得改成可拖的分栏。
- Linux 的 WebView 依赖 `libwebkit2gtk-4.1`（与网页搜索同一前提）；无该库时视频/音频
  一律退化成提示卡 —— 一期不做「装不上就引导用户装」。

---

## 2026-12-09 · 实现（V1+V2）：**会话资源查看器** — 数据层 + 桌面浏览

**需求**（用户）

照已定稿的设计实现「浏览会话 sandbox 产出文件」（图片/视频/音频/文档/表格/演示/代码）：
`docs/RESOURCE_VIEWER_DESIGN.md` + `docs/mockups/resource_viewer.html`（尺寸以画板⑥为准）。
**本轮只做 V1（数据层）+ V2（桌面浏览）**；V3 预览 / V4 打通对话 / V5 移动端留下一轮。
P1–P7 已拍板：主区内视图切换、不引播放器、不内嵌 PDF、只扫盘、**一期零写操作**、
不做全局资源库、`attachments/` 默认隐藏。

**做了什么**

- **V1 `lib/models/sandbox_file.dart`（新增，纯函数层）**：`SandboxFileKind`（§4.1 的 8 类）
  + 分类表 `kSandboxKindExtensions`（唯一出处）+ `classifySandboxFile(path)` /
  `sandboxFileExtension(path)`（自己切扩展名：`.bashrc` 算无扩展名、尾点 `weird.` 不算
  `.`、多点取最后一段）+ `SandboxFile`（绝对路径 / 相对 sandbox 路径 / 名称 / kind /
  大小 / mtime / `missing` 已失效）+ `sandboxFileMatchesQuery`（文件名 + 相对路径，
  大小写不敏感）+ `sortSandboxFiles`（**稳定**：用原始下标兜底，`List.sort` 本身不稳定；
  缺 mtime 恒排末尾）+ `groupSandboxFiles(none|kind|directory)`（恒等式
  `sum(group.count) == files.length`）+ `sandboxKindCounts`（恒含 8 类、缺项记 0）。
- **V1 `lib/data/sandbox_repository.dart`（新增，只读）**：`scan(sandbox, {includeAttachments,
  maxDepth = kSandboxScanMaxDepth(4), maxFiles = kSandboxScanMaxFiles(2000)})` →
  `SandboxScan{root, files, truncated, error}`（+ `totalBytes`/`sizeLabel`）。纪律照
  `ExternalDocRepository.scanDirectory`：只 stat 不读正文、`followLinks: false`、跳过
  `.` 开头项与 `__pycache__`/`node_modules`/`build`/`dist`、单个子目录失败只跳过、
  stat 失败标 `missing` 而不整次失败；`attachments/` 默认排除（P7）。**错误文案是真的**：
  空路径 → `会话还没有工作目录`；不存在 → `工作目录不存在：<path>`；根目录读不了 →
  `工作目录不可读：<原因>`（不退化成「还没有产出文件」）。另提供 `readTextPreview(path,
  {maxChars = kMaxTextAttachmentChars})`（V3 用；行尾归 LF、二进制给错误而不是乱码、
  超限截断标 `truncated`）。**零写接口**。
- **接线**：`AppState.sandboxRepository`（构造可注入，默认 `const SandboxRepository()`）；
  `SessionController` 加 `producedFileCount`（扫盘缓存）+ `filesViewRequested` 一次性请求
  （`requestFilesView` / `clearFilesViewRequest` / `setProducedFileCount`）。
- **V2 `lib/ui/widgets/session_files_view.dart`（新增）**：`SessionFilesView` = 返回条 38
  （`‹ 返回对话` + `Key('chat-view-back')` + 文件数/总大小/sandbox 短路径 + 重扫 + ⋮
  「打开工作目录 / 复制工作目录路径」）+ 左导航 184（类型 9 行带计数（选中 =
  `TagFilterChip.selectedColor` 蓝底白字无对钩）+ 目录段 + 「包含上传附件」开关）+
  中栏工具条 44（搜索≤230 / 分组▾ / 排序▾ / 网格⇄列表 `SegmentedButton`）+ 网格
  （`minmax(132,1fr)`、缩略区 92、圆角 12、选中主色 1.5px 描边）或列表（行 38 /
  表头 28 可点排序）+ 分组标题带计数 + 右预览 380（元数据 + 4 个动作：预览 /
  引用到对话（`stagePaths`）/ 复制路径 / 外部打开（`openInEditor`）；图片
  `InteractiveViewer` 1–6 倍；其余类型只给骨架，渲染留 V3；可收起成 40px 竖轨，
  存 `SharedPreferences: files_preview_collapsed`）。断点常量 `kFilesNavMinWidth = 1200` /
  `kFilesPreviewMinWidth = 1000`（1000–1199 → 顶部 chips + 预览 300；<1000 → 去预览栏，
  点条目进 `_FilesOverlayDialog` 覆盖层）。状态全集：骨架 / 三种空态文案不同
  （「还没有可浏览的工作目录」+真错 / 「这个会话还没有产出文件」 / 「没有匹配的文件」+
  当前筛选）/ 截断黄条 / 失效卡片置灰（`文件已不存在` + `broken_image_outlined`）。
  只用 `colorScheme.surface*` / `outlineVariant` / `primary`（截断条借用
  `tertiaryContainer`），**零新增硬编码色值**。
- **V2 入口（`home_page.dart`）**：`_Header` 第一行标题右侧 `_FilesPill`
  （`Key('chat-files-toggle')`，高 26、圆角 999、常驻，`n=0` 不带数字；计数读
  `controller.producedFileCount`，面板 `initState` 后**帧后**补扫一次，build 里不碰磁盘）；
  `_SessionMenu` 新增 `PopupMenuItem(value: 'files')`「产出文件」（与 `open_dir` 并列，
  `open_dir` 保留）→ `controller.requestFilesView()` + 选中该会话；
  `_SessionChatPanelState` 新增 `_ChatPanelView { chat, files }`，资源视图替换消息区而
  **底部 `InputArea` 保留可用**；切会话（面板 key 变）自然复位成 `chat`。
- **零改动**：`pubspec.yaml` 版号仍 **0.9.7+1**、会话 XML、`index.json`、
  `CatalogIndex.version`、依赖。

**改了哪些文件**

- 新增：`lib/models/sandbox_file.dart`、`lib/data/sandbox_repository.dart`、
  `lib/ui/widgets/session_files_view.dart`、`test/sandbox_file_test.dart`（28 例）、
  `test/sandbox_repository_test.dart`（17 例）、`test/session_files_view_test.dart`（12 例）
- 改：`lib/ui/pages/home_page.dart`（`_ChatPanelView` + `_FilesPill` + `_SessionMenu` 两项 +
  面板视图切换）、`lib/state/app_state.dart`（`sandboxRepository`）、
  `lib/session/session_controller.dart`（计数缓存 + 视图请求）、`FEATURES.md`（§7 一行）、
  `.memory/ARCHITECTURE.md`（不变量 33）、`.memory/GOTCHAS.md`（§39）、`.memory/MAP.yaml`

**怎么验证**

```sh
flutter analyze --no-pub lib test                                    # 已跑：No issues found
flutter test --no-pub test/sandbox_file_test.dart \
    test/sandbox_repository_test.dart test/session_files_view_test.dart  # 已跑：57/57
flutter test --no-pub                                                # 已跑：622 passed, 1 skipped
```

- 真机要点（需你自己跑 `dist/build_apk.sh -p` 或桌面 `flutter run`，本轮**未打包**）：
  ①进一个跑过工具 producing 文件的会话 → 标题右侧「资源 n」；②点进去 → 三栏，左导航点
  「图片」条目数与计数一致；③切列表/网格，点表头改排序；④点图片卡片 → 右栏可缩放看图，
  「引用到对话」后下方输入卡当场出现芯片；⑤收起/展开预览栏，重启后保持；⑥窗口拖到
  ~1100 / ~900 看降级。

**下一步 / 遗留问题**

- **V3**：Markdown（`markdownView()`）/ 文本代码 / Office（`extractOfficeText`）渲染 +
  整屏覆盖层（键盘 `← → + - Esc` 翻页）；现在 `_FilesOverlayDialog` 只是 820–999 的
  兜底覆盖层（元数据 + 图片），预览栏里非图片类型只有骨架。
- **V4**：每轮结束 debounce 800ms 重扫、胶囊「未读新产出」圆点、「本轮新产出」小点。
- **V5**：`_MobileChatPage` AppBar 入口 + push 全屏资源页（同 `_MobileNotePage`）。
- 待你确认的取舍：①**断点按资源视图可用宽度**量（LayoutBuilder），不是窗口宽度 ——
  窗口 1400（侧栅 288）主区≈1112 会走 chips 模式；若要按窗口量就改读 `MediaQuery`。
  ②画板⑥的「8 种类型图标色」与「不新增硬编码色值」冲突，现在统一用
  `primary`（非图片）/ 缩略图（图片）/ `onSurfaceVariant`（失效）；③「包含上传附件」
  开关只影响重新扫描（会重跑一次 I/O）；④侧栏「更多操作 → 产出文件」用
  `SessionController.filesViewRequested` 做一次性投递（面板未挂载时由 `initState` 消费），
  仓库里没有你说的那个 `_onSessionMenu`，实际入口是 `_SessionMenu._handle`；
  ⑤一期不做缩略图磁盘缓存 / 文件监听（刷新靠按钮与进视图）；
  ⑥图片缩略图与预览舞台用 `Image.file(File(path))`（与 `message_bubble` 现有写法一致）：
  不变量 2 指的是「扫盘 / 读正文走 repository」，像素解码仍由 Flutter 图像管道直接
  读文件。若要严格隔层，得给仓库加 `readImageBytes` 再换 `Image.memory`。

---

## 2026-12-09 · 设计（未实现）：**会话资源查看器** UI 布局

**需求**（用户）

在程序里设一个「会话产出文件」的资源查看器，浏览产出的图片 / 视频 / 音频 / 文档等内容；
**本轮只设计 UI 布局**，不写 Dart。

**做了什么**（零 `lib/` 改动、零依赖变更、零版号变更）

- 新增 **`docs/RESOURCE_VIEWER_DESIGN.md`**：现状盘点（现在只有「更多操作 → 打开工作目录」跳系统
  文件管理器）→ 一期范围与明确不做（跨会话资源库 / 内嵌播放 / PDF 渲染 / 重命名 全列二期）→
  类型分类表（8 类，纯函数 `classifySandboxFile` 落 `lib/models/sandbox_file.dart`，与
  `sidebar_filter.dart` 同风格）→ 扫描规则 → 入口与导航 → 三栏布局与断点表 → 交互表 →
  改动面清单 → V1–V5 分期 → **P1–P7 待拍板** → 实施必避的坑。
- 新增 **`docs/RESOURCE_VIEWER_KICKOFF.md`**：开发会话的**首轮输入提示词**（用户已确认原型没问题，
  下一步换新会话写代码）。P1–P7 按设计文档推荐值**已在提示词里拍死**（只扫盘 / 不引播放器 /
  只做删除 / 宿主是主区视图切换 / 默认隐藏 `attachments/`），范围切成 **V1 数据层 + V2 桌面浏览**
  一轮、V3–V5 后续；提示词内列出要复用的真实锚点（`_Header` / `TaskChatHeader` /
  `InputAreaState.stagePaths` / `ExternalDocRepository.scanDirectory` / `TagFilterChip` /
  `confirmDelete` / `testTheme()`）与三个新测试文件、收尾清单（analyze/test + 刷 MAP +
  不改版号不提交）。**用户已确认**：P1–P7 按推荐值执行；开发会话**不提交/不打标签/不推送**。
- **P5 随后被收紧**（用户：「实现任务不做删除相关操作」）⇒ 一期查看器**只读**：
  不删除 / 不重命名 / 不移动 / 不新建，`SandboxRepository` **不预留 delete() 接口**。
  三处已同步，避免新会话照原型把删除加回来：设计文档 §2.1/§6.3/§7/§9/§10/§11(P5)、
  原型（预览栏动作条、移动端长按表、交互流程、删掉 `.abtn.danger` 与 `i-trash` 图标）、
  交接稿（P5 / V1 接口 / V2 动作条 / 结尾「已确认项」）。
- 新增 **`docs/mockups/resource_viewer.html`**：单文件、零外部依赖、深浅色可切（沿用
  `docs/mockups/notes_ui.html` 的设计令牌与画板结构，图标全用内联 SVG）。7 块画板：
  ①桌面三栏资源视图 ②视图与状态变体（列表 / 预览栏收起 / 不可预览 / 空态 / 骨架 / 截断+无权限）
  ③四类预览 + 全屏覆盖层 ④断点降级（≥1200 / 1000–1199 / 820–999）⑤移动端四屏 ⑥尺寸规格表 ⑦交互流程。
- **核心设计结论**：
  - 入口 = 会话顶栏 `_Header` **第一行标题右侧**的「资源 n」胶囊（那行现在标题独占、右侧空着）+
    会话「更多操作」菜单项；**不往侧栏顶行加第 8 个按钮**（已挤到 288px 下限）。
  - 宿主 = `SessionChatPanel` 内部**视图切换**（对话 ⇄ 资源），返回条复用 `TaskChatHeader` 的形态；
    不新增侧栏 Tab、不新增路由（不变量 16/20 不动）。移动端才 push 全屏页（同 `_MobileNotePage`）。
  - 布局 = 返回条 38 + 左导航 184 + 中浏览区（网格 `minmax(132px,1fr)` / 列表行 38）+ 右预览 380
    （收起 40 竖轨）+ **底部 `InputArea` 保留**（「引用到对话」走已有 `InputAreaState.stagePaths`，
    芯片当场可见，不用切视图）。
  - 数据 = **只扫盘**，不写会话 XML、不进 `index.json`、不 bump `CatalogIndex.version`；
    读写全走新增的 `lib/data/sandbox_repository.dart`（不变量 2：UI 不碰 FS）。
  - 预览只有一期能力：**图片 / Markdown / 文本代码 / Office 抽文本**（复用 `markdownView()` +
    `extractOfficeText()`）；视频·音频·PDF 给元数据卡 + 外部打开，**不新增播放器依赖**。
  - 默认**隐藏 `attachments/`**（那是用户输入的附件，不算产出），左导航一个开关放行。
- 修掉设计稿自身 3 处不一致：假想的「还有 1 张」占位卡（网格本就滚动，删）、
  分组条目数与左导航计数不等（重排成 12 = 5+1+1+2+1+1+1 = 3+4+3+2）、
  预览栏写了「第 6 轮 / 来源工具」这种**一期拿不到**的元数据（改为只给磁盘 stat 可得字段，
  并按轮次归属明确标成 P4 二期）。
- 纠正文档里两处**假引用**：文本预览上限改回已有常量 `kMaxTextAttachmentChars`（不再新造
  `kMaxTextPreviewChars`）；扫描阈值说清「纪律照 `ExternalDocRepository.scanDirectory`
  （3 层 / 800 项），但深度 4 / 2000 项**故意更大**」，别写成「已对齐」。

**怎么验证**

```sh
# 纯文档，无代码改动；设计图渲染核对（沙箱 chromium 要带 --no-sandbox）
/home/yimo/.cache/ms-playwright/chromium_headless_shell-1228/chrome-headless-shell-linux64/chrome-headless-shell \
  --headless --no-sandbox --disable-gpu --hide-scrollbars --window-size=1680,20000 \
  --screenshot=/tmp/rv.png file://$PWD/docs/mockups/resource_viewer.html
```

- 已逐画板截图核对：浅色 5160px 全高无溢出/无错位，深色态同样正常（emoji 全换成内联 SVG，
  避免无字体环境出豆腐块）。
- 文中引用的符号已逐个 grep 确认真实存在：`_Header` / `TaskChatHeader` / `InputAreaState.stagePaths` /
  `markdownView()` / `isOfficeExtension` / `extractOfficeText` / `ExternalDocRepository.scanDirectory` /
  `_MobileNotePage` / `kNoteAiAutoCollapseWidth` / `AppPaths.sessionSandboxDir` / `_imageExtensions`。

**下一步 / 遗留**

- **等用户拍板 P1–P7**（宿主形态 / 是否引播放器 / PDF / 产出清单落不落 XML / 删除重命名的边界 /
  全局资源库 / `attachments/` 默认显隐），然后按 V1（数据层）→ V2（桌面浏览）→ V3（预览）→
  V4（打通对话）→ V5（移动端）分期实现。
- 未提交、未打标签；`pubspec.yaml` 仍 **0.9.7+1**。本轮新增两份 `docs/` 文件是工作区里唯一的改动
  （`.tmp/` 的渲染脚本与截图已删）。
- 一期**不做**：按轮次分组、视频首帧缩略图、缩略图磁盘缓存、文件监听自动刷新（改为每轮结束重扫）、
  跨会话聚合。这些都在文档 §2.2 / §11 里挂了号。

---

## 2026-11-26 · **v0.9.7 修订**：侧栏会话搜索框改样式 + 标签 chip 蓝底无对钩 + 搜索语法弹框

**需求**（用户）

1. 边栏会话 Tab 的搜索框样式改用边栏笔记 Tab 的搜索框样式。
2. 标签选中不加「对钩」图标，改成蓝色背景。
3. 搜索语法：在搜索框栏右侧加一个提示图标按钮，点击弹窗显示语法。

**做了什么**

- **搜索框**（`lib/ui/pages/home_page.dart` `_Sidebar._sessionList`）—— 照搬
  `note_list.dart` 的那一套：padding `(10,6,10,4)`、`style: bodyMedium`、`isDense`、
  `filled: true` + `fillColor: scheme.surfaceContainer`、`OutlineInputBorder(10)`
  + `BorderSide.none`（原来是描边框 + 手写 contentPadding）。hintText 从
  `搜索：文本=项目 · $=全局会话 · #=标签` 缩短为 `搜索项目 / 会话 / 标签`。
- **suffixIcon**（`Row(mainAxisSize: min)`）：①有输入时的清空键（`Icons.close`，
  `searchController.clear()` + `onSearchChanged()`）；②「?」语法按钮
  （`Icons.help_outline`，Key `sidebar-search-syntax`）。两个按钮都用
  `_brandRowIconStyle`（28×28）—— 默认 48px IconButton 会把 isDense 输入框撑高。
- **语法弹框**：新增 `_showSidebarSearchSyntax(context)` + `_syntaxRow(context, 语法, 含义)`；
  AlertDialog（Key `sidebar-search-syntax-dialog`）三行 `文本` / `$文本` / `#文本`
  + 一行「标签 chips 与 `#文本` 取交集」说明，关闭按钮 Key `sidebar-search-syntax-close`；
  `ConstrainedBox(maxWidth: 360)` 防窄屏溢出。
- **标签 chip 选中态**：新增 `lib/ui/widgets/tag_filter_chip.dart` 的 `TagFilterChip`
  （`FilterChip` + `showCheckmark: false` + `selectedColor = Color(0xFF1976D2)` 蓝底
  + 选中白字 + 选中时描边同蓝）；**会话 Tab 与笔记 Tab 的筛选 chips 都改用它**
  （原来靠全局 chipTheme 的 primary 14% 淡蓝 + 默认对钩）。会话/项目行上的
  `_TagBadges` badge 不变。筛选语义零改动（仍 `onTagToggle`）。
- **版号**：`dist/bump_version.sh -z 1 -c` → **0.9.7+1**（`pubspec.yaml` +
  `lib/core/app_version.dart`）。

**改了哪些文件**

- 新增：`lib/ui/widgets/tag_filter_chip.dart`
- 改：`lib/ui/pages/home_page.dart`（搜索框 + suffixIcon + `_showSidebarSearchSyntax`
  / `_syntaxRow` + chips 换组件）、`lib/ui/widgets/note_list.dart`（chips 换组件 + import）、
  `FEATURES.md`（§7「标签」/「搜索/筛选」两行）、`pubspec.yaml`、`lib/core/app_version.dart`、`.memory/*`
- 测试：`test/sidebar_search_test.dart` 新增 3 例（填充式无边框 + 清空键出现/生效；
  语法弹框打开→三行都在→关闭；chip 选中无对钩 + `selectedColor` 蓝 + 再点取消筛选）

**怎么验证**

```sh
flutter analyze --no-pub lib test                  # 已跑：No issues found
flutter test --no-pub                              # 已跑：565 passed, 1 skipped
dart run tool/gen_memory_index.dart              # 已跑：MAP.yaml 刷新（156 文件）
```

- 重点用例（本轮已单独跑）：`test/sidebar_search_test.dart` 11/11；
  `test/app_version_test.dart + sidebar_tab_test + note_folder_test + mobile_home_test + home_flow_test` 21/21。

- 真机要点：①会话 Tab 搜索框外观与笔记 Tab 一致（浅灰填充、无描边）；②输入内容后
  右侧出现 ×，点它清空并恢复完整列表；③点右侧 ? 弹出「会话搜索语法」；
  ④点标签 chip 选中后是**蓝底白字、没对钩**（会话 Tab 与笔记 Tab 都是）。

**下一步 / 遗留**

- 已提交 `558020f`（feat(sidebar): v0.9.7 …），**按用户要求未打标签、未推送**；
  版本 **0.9.7+1**（含上一节「会话继承项目标签」）。需发版时：
  `git tag -a v0.9.7 -m "v0.9.7" 558020f && git push origin main v0.9.7`
  （推 tag 会串行触发 android / linux-deb / windows 三个 build workflow 与
  `publish-gitcode`；推 main 会触发 `sync-gitcode` 镜像）。
- 会话 Tab 的 chips 仍是 `Wrap`（带「#」前缀），笔记 Tab 是固定高 32 的横向 ListView；
  本轮只对齐了**搜索框**样式（按需求），chip 行布局未统一。
- 笔记 Tab 的搜索框本身就是基准，未动；若要两边彻底收干，可再抽一个
  `SidebarSearchField` 组件（本轮不做，避免动笔记区）。

## 2026-11-26 · 按标签筛选：归属项目的会话继承项目标签

**需求**（用户）

侧栏「按标签筛选」要调整：**归属项目的会话要继承项目标签**，**自身标签不受影响**
（选中标签 / `#标签` 时，项目打了标签、会话自己没打标签的也能被筛出来；
但不要把项目标签并进会话自己的标签）。

**做了什么**

- `lib/models/sidebar_filter.dart`（匹配的唯一出处，仍是纯函数）：
  - `projectTagIndex(projects)` → 「项目 id → 项目标签」查表，**只收录有标签的项目**。
  - `effectiveSessionTags(session, projectTags:)` → 生效标签 = 自身标签（在前）
    + 所属项目标签（在后）；去空、大小写不敏感去重；无项目 / 项目不在表里 →
    直接返回 `session.tags`（**不复制、不修改**）。
  - `sessionMatchesSearch(session, q, {projectTags})` 的 tag 分支改按生效标签匹配
    （`globalSession` 分支恒要求 `projectId.isEmpty`，与继承无关）。
  - `matchesTagFilter` / `matchesTagQuery` 语义不动（它们只吃一个标签列表）。
- `lib/ui/pages/home_page.dart` `_sessionList`：`sessions.where((s) => tagOk(s.tags))`
  → `tagOk(effectiveSessionTags(s, projectTags: projectTags))`（`projectTags` 每帧
  由 `projects` 建一次）。`taggedProjects`、`allTags` chip 全集、orphan 判定、
  会话/项目行的 badge 展示均**未动**（chip 集本来就含项目标签）。
- **零数据/存储改动**：`Session.tags`、`<tags>` XML、`SessionIndexEntry.tags`、
  「编辑标签」对话框都还是会话自己的标签；不需 bump `CatalogIndex.version`。

**改了哪些文件**

- 改：`lib/models/sidebar_filter.dart`、`lib/ui/pages/home_page.dart`、
  `FEATURES.md`（§7「标签」/「搜索/筛选」两行）、`.memory/*`
- 测试：`test/sidebar_filter_test.dart`（新增 group「项目标签继承」6 例：
  查表只收有标签项目、生效标签拼接、自身在前 + 去重去空、**不写回 session.tags**、
  全局/未知/无标签项目只有自身标签、tag 模式按生效标签命中）；
  `test/sidebar_search_test.dart`（buildState 加 Gamma+t-gamma / 无标签会话
  PlainInGamma / 无标签全局会话 LooseOne；新增 2 例 widget 测试：点项目标签 chip
  后归属会话仍在项目分组里（不是孤儿图标）、全局无标签会话被筛掉、
  `#t-gamma` 同效；原 6 例不断言）

**怎么验证**

```sh
flutter analyze --no-pub lib/models/sidebar_filter.dart lib/ui/pages/home_page.dart \
    test/sidebar_filter_test.dart test/sidebar_search_test.dart   # 已跑：No issues
flutter test --no-pub test/sidebar_filter_test.dart               # 已跑：16/16
flutter test --no-pub test/sidebar_search_test.dart               # 已跑：8/8
```

- 真机要点：①给项目打标签 → 其下「自身无标签」的会话在选中该标签 chip /
  输入 `#标签` 时仍留在项目分组里；②展开项目能看到它们，且**没有**
  `folder_off_outlined` 孤儿图标；③会话行「编辑标签」里**看不到**项目标签，
  落盘的 `<tags>` 不变；④无标签的全局会话会被任何标签筛选收敛掉。

**下一步 / 遗留**

- 已随 `558020f` 提交（与 v0.9.7 侧栏 UI 修订同一提交），未打标签、未推送；
  版号已抬到 **0.9.7+1**。
- 继承**只影响筛选，不影响 badge 展示**（会话行只显自己的标签）——
  若以后要显示「来自项目的标签」，给 `_TagBadges` 加一个 inherited 集合 +
  区分样式即可，别改 `session.tags`。
- 继承只取**侧栏当前渲染的活动项目**（`_Sidebar.projects` = `state.projects`）：
  项目已归档 / XML 缺失 / 未同步过来的会话没有可继承标签（与「并进全局段的孤儿」
  同一口径，刻意保持一致）。
- 笔记标签筛选（`NoteList` 自己的 `_tagFilter`）与会话无关，本轮未动。

## 2026-11-26 · 文件类工具批量化 + 修「20K 以上大文件读不全」

**需求**（用户）

1. `read_file` / `write_file` / `edit_file` / `mv_file` 改为**批量执行**，最大批量在
   工具中设定；传给模型的 schema 同步改。
2. `read_file` 的 `max_chars` 遇到 20K 以上的文件读不全 —— 要解决。
3. 拍板：分页用 `start_line`/`end_line`（字符 `offset` 兜底）；批量时不支持分页参数；
   超批量直接 ERROR（不静默截断）。

**根因（关键发现）**

「20K 读不全」不在 `read_file` 自己身上：它默认 `max_chars = 200000` 且全文回填。
真因是 `packages/llm_api/lib/src/agent/tool_registry.dart` 的
`ToolRegistry.maxResultCharacters = 24000`，`invoke()` 对**所有**工具结果统一
`_truncate`，而 `AgentEngine` 走的就是 `registry.invoke` —— 于是 200k 的预算形同虚设。

**做了什么**

- `llm_api` 的 `ToolRegistry` 新增 `resultCharacterLimits`（per-tool 覆盖）+
  `characterLimitFor(name)`；`_truncate(value, limit)` 改为按工具名取上限。
- `file_ops.dart` 新增共享件：`kToolMaxBatchItems = 20`、
  `kReadFileMaxTotalChars = 200000`、`kWriteFileMaxTotalChars = 4M`、
  `kReadFileMaxResultChars = 240000`、`checkBatchSize()`、`batchReport()`（单项原样返回 /
  多项 `=== label ===` 分节 + `summary: N ok, N failed, N skipped`）、`sandboxLabel()`。
- `mv_file` 批量：参数 `moves[{source,destination,overwrite}]`（兼容 `source+destination`），
  逐项 `_moveOne()`，单项失败内联。
- `read_file` 批量：`paths[]`（兼容 `path`）；新增 `start_line`/`end_line`/`offset`/
  `max_total_chars`；`max_chars` 明确为**每文件**上限；截断尾注给续读参数
  （`offset=<next>` 或 `start_line=<next>`）；超总预算的文件标 `SKIPPED`。
  分页参数只在单文件时生效，批量带这些参数直接 ERROR。
- `write_file` 批量：`files[{path,content}]`；`edit_file` 批量：
  `edits[{path,old_string,new_string,replace_all}]`（同文件多次按序生效，逐次读写）。
- `AgentEngine`：创建 registry 后 `registry.resultCharacterLimits['read_file'] =
  kReadFileMaxResultChars`（否则大文件仍被 24k 截断）。
- 图片链路：`image_attach.dart` 的 `toolImagePath` → `toolImagePaths`（解析 `paths` +
  `path`，去重、只留图片扩展名）；`ToolImageAttachment` 增加 `notes`（非致命提示）；
  `_attachToolImage` 逐张校验后**一次性**交给 `_storeAttachments`（分批调用会撞名覆盖），
  部分失败只把提示**追加**到工具正文后（不替换正文）。
- 同步文案：`BuiltinTools.descriptions` 四个工具、`FEATURES.md` §5.1、`DESIGN.md` §10.1。

**改了哪些文件**

- 改：`packages/llm_api/lib/src/agent/tool_registry.dart`、
  `lib/agent/tools/file_ops.dart`、`lib/agent/tools/builtin_tools.dart`、
  `lib/agent/tools/image_attach.dart`、`lib/agent/agent_engine.dart`、
  `FEATURES.md`、`DESIGN.md`、`.memory/*`
- 新增：`test/tool_batch_test.dart`（批量读/写/编辑/移动、单项兼容、超上限、
  分页续读、总预算 SKIPPED、`toolImagePaths`、per-tool 结果上限）

**怎么验证**

```sh
flutter analyze lib test
flutter test test/tool_batch_test.dart test/file_ops_test.dart test/agent_image_attach_test.dart
```

- 真机要点：①让模型读 30K+ 的文件，应能一次读完（不再停在 20K）；②读超 `max_chars`
  的文件，尾注给出 `offset=` / `start_line=` 续读参数；③一次读 5 个文件应返回分节 +
  `summary`；④一次传 21 项应直接 ERROR；⑤批量里混入图片时图片仍能挂上。

**下一步 / 遗留**

- 已提交 `d141000`，打 annotated tag **`v0.9.6`**（`5272a64`）并推送 `origin main` +
  tag；版本 **0.9.6+1**（`dist/bump_version.sh -m 0.9.6 -c`）。
- 用户已自行验证：`flutter test test/tool_batch_test.dart` 通过（本轮未再跑）。
- `ToolRegistry.maxResultCharacters` 仍是 24000，只对 `read_file` 放开；`shell`、
  `grep_file` 等长输出工具若也遇到截断，可在同一处加 per-tool 覆盖。
- 批量执行是**串行**（按数组顺序），未并行化；`write_file`/`edit_file`/`mv_file`
  的单项失败不整体回滚（文件系统层面不做事务）。
- `mv_file` 批量结果的标签用 `source -> destination`，若 destination 是目录（实际移入
  `dir/basename`）标签不反映最终路径（正文 `OK: moved a -> dir/a` 是准的）。

## 2026-11-25 · **0.9.1**：shell 未登记命令默认 2 级（可设 2/3）+「清理/删除」任务当轮临时升 3 级

**需求**（用户）

1. shell **未登记命令**的等级由固定 3 级改为**默认 2 级**，且可在 [2,3] 之间设置。
2. 当用户对话消息里出现「清理-删除 文件/文件夹/目录/邮件/邮箱」等任务字样时，
   若未登记命令是 2 级，则**该轮**临时提到 3 级，本轮结束后调回 2 级。

**做了什么**

- `AppConfig`：`defaultToolApprovals()['shell']` 由 3 改 `kShellBaseLevelDefault`(2)；
  新增 `kShellBaseLevelMin/Max`(2/3)、`kShellBaseLevels`、getter
  `shellBaseLevel`（clamp 2..3）；`_decodeApprovals` 把 `shell` 夹到 [2,3]
  （旧配置的 0/1 读出为 2，3 保持 3）。
- `shell_policy.dart`：新增 `isCleanupDeleteTask(text)` —— 动作词
  （清理/清除/清空/删除/删掉/移除/clean/delete/remove/purge/wipe/erase/del…）与
  对象词（文件/文件夹/目录/邮件/邮箱/收件箱/file(s)/folder(s)/dir(s)/directory/
  mail/mailbox/email(s)/inbox）**同时**出现才命中；英文按 `\b` 词边界，`profile`
  不误伤 `file`。
- `AgentEngine.run`：本轮 `shellBaseLevel = config.shellBaseLevel`，命中
  `isCleanupDeleteTask` 且配置为 2 时用 3（`_shellBaseLevelFor(userText)`；`userText`
  为 null 的重发取 `SessionOps.lastUserIndex` 那条 user 消息）。**只是局部变量**，
  engine 每轮重建，所以本轮结束后自然回到 2 级，不落盘、不改配置。审批提示在
  `ShellMatch.base` 分支注明「本轮因『清理/删除』类任务临时提到 3 级」。
- `tools_page.dart`：shell 行的 ⓘ tooltip 显示当前基础等级；「shell 审批详情」
  弹层新增 `SegmentedButton`（2级 · 普通/自动审批 / 3级 · 总是审批，改动即
  `saveConfig`），并改写说明文案（含临时提级规则）；页首与「Shell 命令名单」
  说明同步；导入工具配置后把 `shell` 夹到 [2,3]。

**改了哪些文件**

- 改：`lib/models/app_config.dart`、`lib/models/shell_policy.dart`、
  `lib/agent/agent_engine.dart`、`lib/ui/pages/tools_page.dart`、
  `test/shell_policy_test.dart`（+2 组用例）、`pubspec.yaml` +
  `lib/core/app_version.dart`（**0.9.1+1**）、`FEATURES.md`（§4.3 / §5.3 / §7 /
  §8）、`.memory/*`

**怎么验证**

```sh
flutter analyze lib test
flutter test test/shell_policy_test.dart test/app_version_test.dart
```

- 单测覆盖：清理/删除类消息识别（中文/英文/词边界/反例）、默认 2 级、
  设 3 级、越界夹紧、JSON 往返与旧值 0/1 读出为 2。
- 真机要点：①「工具管理 → shell ⓘ」可切 2/3 级并即时保存；②普通模式下两者都审批；
  自动模式下 2 级**不**审批（3 级审批）；③发一条「帮我清理临时文件」→ 该轮未登记
  命令弹审批且提示「临时提到 3 级」，下一轮新消息恢复正常等级；④旧 config.json
  里 `shell: 3` 的用户不受影响。

**追加（同版 0.9.1）：发送前「提级」红色确认框**

- 新增 `lib/ui/widgets/shell_escalation_dialog.dart`：
  `needsShellEscalationPrompt(text, config)`（命中 `isCleanupDeleteTask` 且
  `config.shellBaseLevel < 3`）、`confirmShellEscalationIfNeeded(context, text:, config:)`、
  `confirmShellEscalation(context)` —— 红色警告框（error 色图标/标题/文字、红底 +
  红边、`FilledButton` 红底白字），标题「高危操作提示」，「确认并发送」/「取消」，
  按钮 Key `shell-escalation-confirm` / `shell-escalation-cancel`，弹窗 Key
  `shell-escalation-dialog`。
- `InputArea.onSend` 改为 **`Future<bool> Function(...)`**，`_send()` async 化并用
  `_sending` 挡住弹框期间的重复 Enter / 点击；只有 accepted 才清空草稿。
- 接线：会话输入栏（`home_page.dart` `_SessionChatPanel` 的 `InputArea.onSend`，
  在 `taskDone` 判断之后）与首页欢迎页（`_WelcomeViewState._send` 改为
  `Future<bool>`，在「未选专长」判断之后、建会话之前）。**取消 ⇒ 不发送**：
  会话内草稿保留，首页连会话都不会建。
- 测试：新增 `test/shell_escalation_dialog_test.dart`（判定函数 3 例 + 弹框
  取消/确认/未命中 3 例，含红色断言）。

**修（同版 0.9.1）：托管模式下删除类 shell 命令被直接执行**

- 现象：debug 版在托管模式下发 `rm todel && ls -la todel …` 直接执行；rm 不在
  1级/2级名单里。
- 根因：未登记 → base 2 级；`requiresApproval(2, managed)` = false（托管只认 3 级），
  属既有分级语义，不是名单匹配 bug。此前只有「用户消息含 清理/删除+文件…」才提到
  3 级，而这条消息是命令文本，不含中文对象词。
- 修：新增 `isDestructiveShellCommand(command)`（rm/rmdir/del/erase/shred/unlink/
  truncate/Remove-Item/`find -delete`/`git clean`，词边界），`AgentEngine` 的 shell
  分支里对**含删除动作的命令**强制 `level = 3`（不论命中名单或未登记），审批提示
  注明原因 ⇒ 托管模式也必须审批。非删除类命令的分级与基础等级**不变**。
- 测试：`test/shell_policy_test.dart` 新增一组用例（识别 + 「base 2 在托管不审批 /
  提到 3 级后必须审批」）。feat 文档见 `FEATURES.md` §5.3。
- **返工（用户纠正）**：上一节的「删除类命令强制 3 级（`isDestructiveShellCommand`）」
  与「默认名单里 rm 算已登记」的推断**都不成立**（用户环境已把 rm 从 2 级名单剔除，
  测的就是当轮提级）。已删除 `isDestructiveShellCommand` 及其用法/测试，恢复
  「2 级语义不变、提级只作用于未登记命令」。
- **提级改为单点判定**（此前 engine 自己从 `userText` 再推断一次，与 UI 弹框判定可能
  漂移）：
  - `AppConfig.shellBaseLevelFor(userMessage)`：2 级 + `isCleanupDeleteTask` → 3，否则配置值。
  - `SessionController`：`send` 用新文本、`resend` 用本轮最后一条 user 消息算出
    `_shellBaseLevelOverride`，经 `AgentEngine.shellBaseLevelOverride` 传入；
    `_run` 的 `finally` 里清空 ⇒ 该轮结束、用户能再发送时回到 2 级。
  - `AgentEngine` 删掉私有 `_shellBaseLevelFor`（不再自行推断）。
- 保留：`onApproval == null` 时 **fail-closed** 拒绝执行（不再静默放行需要审批的工具）。
- 保留：debug 版每次 shell 调用打一行
  `[shell] level=… match=level2|level1|base base=… mode=… 需/免审批`，用于判定等级来源。
- 测试：`test/shell_policy_test.dart` 的该组改为 `AppConfig.shellBaseLevelFor`
  （2 级+删除类消息→3；普通消息/命令文本/null→2；配置 3 级无副作用）与
  `requiresApproval(2/3, managed)` 的对照断言。

## 2026-11-25 · 0.9.1 补：重发也要过提级确认

**需求**（用户）：重发消息也要做删除检查并弹提权窗口。

**做了什么**（都在 `lib/ui/pages/home_page.dart` 的 `_SessionChatPanelState`）

- 新增 `_confirmShellEscalationForResend({text, taskId})`：判定文本 = 显式给的 `text`
  优先，否则取本轮范围内最后一条 user 消息（`SessionOps.lastUserIndex`），再交给
  `confirmShellEscalationIfNeeded`。
- 接入三条重发入口：①错误状态栏「重试」(`onRetry`)；②「编辑最近一次用户消息 →
  保存并重发」（用**编辑后的新文本**判定，且确认在 `editLastUser` 之前）；③任务
  「立即发送」`_startTask`（用 `标题 + 内容` 判定，确认在 `seedTaskMessage` 之前）。
- 取消 ⇒ 直接 return，不写消息、不重发。

## 2026-11-25 · 0.9.1 补：会话顶部显示「未登记 shell 等级」图标

**需求**（用户）：主区顶部「工具调用次数」那栏，在它前面用一个图标标识当前会话
未登记 shell 等级；2 级用 `gpp_good`、3 级用 `gpp_maybe`，悬停给说明。

**做了什么**

- `lib/ui/pages/home_page.dart` `_Header`：`文本「工具 n/上限」` 前插入
  `_ShellLevelIcon(baseLevel: context.watch<AppState>().config.shellBaseLevel)`。
- 新增私有 widget `_ShellLevelIcon`：`Tooltip` + `Icon(14, onSurfaceVariant)`；
  **2 级 `Icons.gpp_maybe` / 3 级 `Icons.gpp_good`**（用户指定的对应关系，与最初
  那版相反）；tooltip 说明含义、当轮临时提级规则与「工具管理 → shell ⓘ」改法；
  `semanticLabel` 供无障碍。
- **与会话同步**：`SessionController` 新增 `effectiveShellBaseLevel`
  （`_shellBaseLevelOverride ?? config.shellBaseLevel`）与 `shellEscalatedThisTurn`；
  图标读这两个值 ⇒ 红色提级框点「确认并发送」后本轮立即变 3 级图标（`gpp_good`），
  `_run` 结束后 override 清空、图标回到 2 级（`gpp_maybe`）。提级中的 tooltip
  会注明「本轮已临时提到 3 级…本轮结束后自动回到 2 级」。
- 预览用的临时文件（`test/_shell_icon_preview_test.dart`、根目录
  `shell_icon_candidates.png`）已删除。做法备忘：沙箱没有 chromium / PIL 且
  `flutter test` 默认要联网 pub get，用 `flutter test --no-pub` + `RepaintBoundary
  .toImage` 可离线渲染 PNG。

**下一步 / 遗留**

- **根因（用户日志确认）**：`[shell] level=1 match=level1 base=3 mode=托管 免审批`
  —— 提级本身生效了（base=3），但 `classifyShellCommand` 拿**整条命令**去 `hasMatch`，
  复合命令里 `ls`/`file`/`true` 命中 1 级名单 → 整条按 1 级（1 级在 base 之前判定），
  于是 rm 段也跟着免审批。
- 修：`splitShellSegments` 按 `&& || ; | & 换行` 切分（`>&`/`<&` 打码保护），
  `classifyShellCommand` 改为**逐段判定后取最严**（任一段 F → 整条拒绝；否则各段
  level 取 max）。只提「未登记」命令的语义不变：全部段都命中 1 级名单时仍是 1 级。
- 测试：`test/shell_policy_test.dart` 新增「复合命令逐段判定」组（含用户那两条命令：
  rm 段未登记 → 3 级需审批；ls+file 全 1 级 → 仍 1 级）。

**下一步 / 遗留**

- 未提交、未打标签、未推送；版本 **0.9.1+1**。
- 「自动执行」队列（`SessionController.autoRun` → `_runTaskTurn` → `resend`）**没有**
  弹提级确认框：它在 controller 里跑，没有 `BuildContext`；该轮仍会按 engine 侧提级
  到 3 级执行。如需逐项确认，得给 controller 注入一个 `Future<bool> Function()` 钩子。
- `AgentEngine.onApproval == null` 时（没有任何审批处理器，正常发送流程都会接上
  `approvalHandler`）需要审批的命令仍会直接执行——删除类命令也不例外；若以后出现
  无处理器的后台轮次，需要补兜底。
- 「清理/删除」判定是**纯文本启发式**（动作词 + 对象词同时出现），误报只会多一次
  审批；若日后要更精确（如只认「删除文件」紧邻搭配）改 `isCleanupDeleteTask` 即可。
- 临时提级按 **turn** 生效（一次 `AgentEngine.run`，含工具往返与预算续判）；
  「恢复 2 级」的时机口径 = **该轮结束、用户重新可以发送消息时**：`send`/`resend`
  会新建 `AgentEngine`，重新读 `config.shellBaseLevel` 判定；提级不写回 config、
  不缓存到 `SessionController`。任务式会话的自动执行每轮都按该轮 user 消息重新判定。

## 2026-11-25 · 修：GitHub Actions Android 构建失败（Flutter 3.50 抬高 Gradle 最低版本）

**现象**：tag 触发的 `Build Android (apk)` 在 flutter-gradle-plugin 处失败：
`Your project's Gradle version (9.1.0) is lower than Flutter's minimum supported
version of 9.3.1`。

**根因**：workflow 里写的是 `channel: stable`，CI 自己拉到了 **Flutter 3.50.0**；
它的 `DependencyVersionChecker.kt` 把最低门槛抬到 Gradle ≥ 9.3.1、AGP ≥ 9.1.1、
KGP ≥ 2.4.10，而本项目 `android/` 是**按本地 Flutter 3.47.7 的基线**生成的
（gradle 9.1.0 / AGP 9.0.1 / KGP 2.3.20，正好是 3.47.7 的 warn 阈值）。
即「CI 与本地工具链不同版」导致的漂移，不是代码问题。

**改了什么**：三个构建 workflow（android / linux-deb / windows）的
`subosito/flutter-action` 由 `channel: stable` 改为 `flutter-version: '3.47.7'`，
并在文件内注明升级时须同步 gradle wrapper 与 AGP/KGP。未改 `android/` 任何文件
（不升 gradle，避免与本地 3.47.7 不一致，也不去用 `--android-skip-build-dependency-validation`）。

**验证**：仅改 YAML；重跑 tag/workflow_dispatch 时 Android job 应直接过校验。
本地 `bash dist/build_apk.sh -p` 行为不变（版本/依赖一字未动）。

**提交状态**：已提交 `1e91c54`，打 annotated tag **`v0.9.0`**（`caeb91e`）并推送
`origin main` + tag —— tag 推送会串行触发 android / linux-deb / windows 三个 build
workflow 与 `publish-gitcode` 发布。工作区干净，`pubspec.yaml` = `0.9.0+1`。

**下一步 / 遗留**：想跟进新稳定版 Flutter 时，按 GOTCHAS §36 的三处一起升级
（gradle ≥ 9.5.0、AGP ≥ 9.3.1、KGP ≥ 2.4.20 才不会连告警都出）。


## 2026-11-25 · 修：移动端首页发送后**立即**跳会话页（不再等首轮生成完成）

**真机现象**：Android 首页发送消息后没有跳转到对应会话页。

**根因**：移动端 `_mobileHome.onSend` 里 `await _startSession(...)`，而 `_startSession`
会一直 `await controller.send(...)`（整个首轮 LLM 往返）。页面跳转被排在首轮生成
之后——网络一慢就表现为「点了没反应」，失败/超时时更永远不跳。

**改了什么**

- `_startSession` 增加 `sendFirstTurn`（默认 true，宽屏行为不变）：为 false 时
  建会话 + 落盘后立即返回；首轮发送拆成 `_sendFirstTurn(state, session, text,
  attachments)`（审批队列接线与 `controller.send` 原样搬过去）。
- 移动端首页 `onSend`：`sendFirstTurn:false` → 立刻 `_openChatOnMobile(session.id)`
  → 再后台 `await _sendFirstTurn(...)`；`_WelcomeView` 的 busy 仍覆盖整轮生成，
  不会因提前返回而可重复发送。
- `_mobileHome` 去掉未用的 `AppState` 参数。

**验证**：`flutter analyze lib test` No issues；`flutter test` 全量复跑
518 passed / 1 skipped；`test/mobile_home_test.dart`（首页发送后压栈进聊天页）通过。

**提交**：`f225362`（本节与下一节同属该提交；未打标签、未推送，版本仍 0.9.0+1）。

## 2026-11-25 · 移动端首页：窄屏新增「首页」Tab，复用桌面欢迎页（修 Android 点「首页」无反应）

**需求**（用户）

Android 端「首页」按钮点击后没有对应页面出现；以桌面版为准做移动端首页。

**根因**

窄屏（`< 820`）主区只有 `_Sidebar(compact: true)`，顶行「⌂ 回到首页」（tooltip
同名）调用 `_goHome`——它只清 `_selectedId`，而移动端的 `_selectedId` 只用于
「已打开会话」标记、不影响可见页面，所以点了没任何变化；且窄屏根本看不到桌面
`_WelcomeView`。

**做了什么**

- **底部 Tab 变三个**：`首页｜会话｜笔记`（`_mobileTabBar`），新增
  `_showHome`（初值 `true`，移动端默认落首页）。选中态：`_showHome ? 0 :
  _tab==session ? 1 : 2`；切会话/笔记会离开首页。
- **移动端首页**：新增 `_HomePageState._mobileHome`——顶行（BrandMark + 应用名 +
  审批 / 模板 / 更多，复用 `_brandRowIconStyle`/`_Sidebar._brandRowGap`）+
  **直接复用桌面 `_WelcomeView`**（问候 + 输入栏下区快捷配置 + 专长 badge），
  不另写一份内容。发送经 `_startSession` 拿到 `Session` 后压栈进
  `_MobileChatPage`；「新建会话」入口同样建好即进聊天。
- **`_goHome` 重写**：清 `_selectedId` / `_activeTaskId` 并置 `_showHome = true`
  （宽屏仍是「未选中 → 欢迎页」，不受影响）；删掉原先「已无选中就 return」的短路。
- **状态清理**：`_openSession` / `_openNote` / `_openExternal` /
  `_openExternalRoot` 都会 `_showHome = false`（从列表进详情后返回停在列表）。
- **返回值增强**：`_newSession` 返回 `Future<Session?>`；`_startSession` 返回
  `Future<Session>`（宽屏调用方忽略返回值，行为不变）。

**改了哪些文件**

- 改：`lib/ui/pages/home_page.dart`、`test/note_mobile_test.dart`、
  `test/home_flow_test.dart`、`FEATURES.md`（§7 移动端 / §9.1）、`DESIGN.md`（§12）、
  `.memory/*`
- 新增：`test/mobile_home_test.dart`（3 例：默认落首页、顶行⌂回首页、首页发送后
  压栈进聊天页）

**怎么验证**

```sh
flutter analyze lib test          # 已跑：No issues found
flutter test                     # 已跑：518 passed, 1 skipped（新增 3 例）
dart run tool/gen_memory_index.dart   # 已跑：MAP.yaml 刷新
```

- 真机要点：①冷启动落在「首页」= 桌面欢迎页内容（问候 / 输入栏 / 厂家·模型胶囊 /
  思考开关 / 专长 badge）；②底部 `首页｜会话｜笔记` 可切换；③会话列表顶行
  「⌂ 回到首页」切回首页；④在首页选专长 + 输入发送后直接进入聊天页，返回仍回首
  页；⑤未选专长发送仍弹「请选择 AI 专长」。

**下一步 / 遗留**

- 已随 `f225362` 提交；未打标签、未推送；版本仍 0.9.0+1。
- 移动端首页与桌面共用 `_WelcomeView`，但**没有**底部「会话/笔记」分段（按不变量
  20 只有一套入口）；后续若要加「最近会话」卡片到首页需另拍板。
- `_showHome` 不做持久化：每次冷启动都落首页；如需「记住上次停留 Tab」可存
  `SharedPreferences`。

## 2026-11-17 · 0.9.0 续：首页快捷配置（厂家/模型/思考强度 + 输入栏下专长）代替会话模板下拉

**需求**（用户）

在首页新增「AI专长选择 + 指定模型（含厂家 / 模型 / 思考强度）」的快捷配置，
**代替原来的「会话模板」下拉菜单**。后续调整：厂家与模型都用会话内同款胶囊样式、
补思考开关（默认 on）与思考强度（默认 low），四项放到输入栏下区「项目文件夹」右侧；
专长 badge 移到输入栏下方居中、去围框、去说明；未选专长时弹窗提示。

**做了什么**

- **欢迎页改造**（`home_page.dart` `_WelcomeView`）：删除模板选择 / 默认模板 /
  快捷会话 chips；发送时直接建会话，不再要求模板。
- **输入栏下区控件**：「项目文件夹」右侧依次是 `ProviderPicker`（厂家胶囊，同款
  模型选择布局、无 label）、`ModelPicker`（限同一厂家）、`ReasoningToggles`
  （思考开关默认 on + 思考强度默认 low）；切厂家自动重置为该厂家第一个模型、
  强度回 low。思考开关/强度图标与会话内共用同一组件。
- **专长区**：输入栏下方居中标题「AI专长」（常规字重），badge 无围框、整体居中排布，
  采用 `dense` 紧凑样式（背景 `surfaceContainerHigh`(0.7)、`labelMedium` 字号，与
  「项目文件夹」胶囊一致；选中仍为绿色填充），点击多选；去掉原「点选后…」说明。
- **未选专长拦截**：发送时若未选专长，弹「请选择 AI 专长」对话框，提供
  「选择专长」（关闭弹窗去点选）与「新建会话」（进创建向导）两个出口。
- **建会话数据流**：`_startSession` 接收 `_QuickStartConfig`（含 thinking），经
  `createSessionDraft` 创建——systemPrompt = `composeExpertisePrompt(ids)`，
  provider/model/thinking/effort 用控件值，params/tools/toolCallsLimit 取全局默认。
- **测试**：新增 `test/home_quick_config_test.dart`（4 例：默认直建、厂家/模型/
  思考参数落库、无厂家不崩溃、未选专长弹窗与新建会话入口）；`template_default_test.dart`
  只保留配置单测；删除过时的 `home_template_dialog_test.dart`。

**改了哪些文件**

- 改：`lib/ui/pages/home_page.dart`、`lib/ui/widgets/system_prompt_config.dart`、
  `FEATURES.md`（§7 / §9.1）、`DESIGN.md`（§11.1）、`.memory/*`
- 新增：`lib/ui/widgets/model_picker.dart`（含 `ProviderPicker`）、
  `lib/ui/widgets/reasoning_toggles.dart`、`test/home_quick_config_test.dart`
- 删除：`test/home_template_dialog_test.dart`
- 重写：`test/template_default_test.dart`

**怎么验证**

```sh
flutter analyze lib test          # 已跑：No issues found
flutter test                     # 已跑：515 passed, 1 skipped
```

- 新增用例覆盖：无模板也能发送、专长组合顺序、指定模型与思考强度落进会话、
  未配置厂家时不崩溃。
- 真机要点：①输入栏下区「项目文件夹」右侧依次是厂家/模型胶囊、思考开关（默认 on）、
  思考强度（默认 low）；②输入栏下方居中是 AI专长 badge，点选即生效；③未选专长发送会
  弹「请选择 AI 专长」，可去点选或进「新建会话」向导；④模板仍可从「更多 / 模板」和
  创建向导使用。

**下一步 / 遗留**

- 未提交、未打标签、未推送；版本仍 0.9.0+1。
- `config.default_template_id` / `AppState.defaultTemplate` 与设置页「默认会话模板」
  现在**不再影响欢迎页**（快捷配置完全取代）；字段与设置项暂时保留兼容，后续可清理。
- 快捷配置里的 provider/model 目前不做持久化记忆（每次进欢迎页取全局当前值）；
  如需「记住上次选择」可存 SharedPreferences。

## 2026-11-17 · 0.9.0 续：专长改为领域级（8 个）+ 管理页查看/复制

**需求**（用户）

1. 内置专长粒度太细：专长应「能胜任一个小领域多种工作」，重新划分覆盖
   编程 / 运维 / 办公 / 商业 / 生活等场景。
2. 补「教育与学习」。
3. 接受旧 id 别名兼容方案，替换为新版专长。
4. 专长管理页提供查看 / 复制专长提示词，供编写参考或提供给 Agent 使用。

**做了什么**

- **新版内置库**（`assets/expertises.json`，8 个领域级，sort 10–80）：
  编程开发 `programming`(10)、数据与数据库 `data_analysis`(20)、
  运维与基础设施 `devops`(30)、办公与写作 `office`(40)、商业与产品 `business`(50)、
  生活顾问 `life`(60)、教育与学习 `education`(70)、翻译 `translation`(80)。
  每个 prompt 改成「领域能力声明 + 任务类型清单 + 处理流程 + 输出规范 + 边界」，
  段内不再出现 `---`。
- **别名兼容**：`Expertise` 新增 `aliases`（旧 id 列表）与 `matchesId()`；
  `composeExpertisePrompt` / `selectedExpertises` / `hasUsableExpertiseSelection`
  按本体 id 或别名命中；`mergeExpertiseLibraries` 支持用别名覆盖到当前内置项。
  映射：`programming←code_review/refactoring/debugging/architecture/testing`、
  `data_analysis←sql_data`、`office←technical_writing/productivity`；`translation` 不变。
- **管理页查看/复制**（`expertise_page.dart`）：点行打开详情弹层（ID / 别名 /
  排序 / 状态 / 说明 / 完整提示词 SelectableText），操作含「复制提示词」；
  列表行内新增复制图标按钮。复制走 `Clipboard.setData`（只写不受 Android
  读取权限影响），SnackBar 反馈。

**改了哪些文件**

- 改：`assets/expertises.json`、`lib/models/expertise.dart`、
  `lib/data/expertise_repository.dart`、`lib/ui/pages/expertise_page.dart`、
  `test/expertise_test.dart`（+别名例）、`test/template_expertise_test.dart`
  （改用新 id/名称）、`test/expertise_manage_test.dart`（+查看详情/复制例）、
  `FEATURES.md`、`DESIGN.md`、`.memory/*`

**怎么验证**

```sh
flutter analyze lib test          # 已跑：No issues found
flutter test                     # 已跑：515 passed, 1 skipped
```

- 新增断言：旧 id 经别名命中且顺序仍按 sort、行内/详情复制到剪贴板、
  管理页增删改停持久化、模板页 8 个 badge 与绿色选中态。
- 真机要点：①「AI专长管理」共 8 个内置 + 自定义；②点任一专长看完整提示词并复制；
  ③模板页切 AI专长，选「编程开发」后保存，最终提示词是其完整段落；
  ④旧模板若引用 `code_review` 等旧 id，保存时会被别名解析到新专长。

**下一步 / 遗留**

- 未提交、未打标签、未推送；版本仍 0.9.0+1。
- 内置专长文案后续可继续打磨（当前每段 ~200–300 字）；如再合并/改名，
  **必须把旧 id 加进 `aliases`**，否则旧模板会静默丢内容。
- 专长库不参与局域网同步；两端各自维护。

## 2026-11-17 · 0.9.0 续：AI专长管理页 + badge 样式调整

**需求**（用户）

1. 新增「AI专长」管理页：查看 / 添加 / 编辑 / 停用 / 删除专长，入口在边栏顶部
   「☰ 更多」菜单。
2. 模板页专长 badge 用一个框围起来，尺寸与提示词文本框一致；选中改为**绿色背景、
   去掉对勾图标**；间距约 12px。

**做了什么**

- **持久化**：专长库从「只读内置 asset」升级为
  `assets/expertises.json` ⊕ `<root>/expertises.json`（`AppPaths.expertiseFile`）。
  `ExpertiseRepository.save(effective)` 整表原子写入：同 id 覆盖、新 id 追加、
  被删的内置 id 记入 `deleted` 墓碑；`load()` / `mergeExpertiseLibraries()`
  按 基础库 ⊕ 改动 合并。损坏的用户文件退化为纯内置库。
- **模型**：`Expertise` 增 `enabled`（默认 true）+ `copyWith`；`composeExpertisePrompt`
  与 `selectedExpertises` 跳过停用项；新增 `hasUsableExpertiseSelection()` 供保存校验。
- **管理页**：`lib/ui/pages/expertise_page.dart` —— 列表显示名称、说明、排序/字数、
  「内置 / 自定义 / 已停用」徽标；行内 Switch 停用启用、编辑、删除（二次确认）；
  FAB 添加；编辑页字段 = 名称 / 说明 / 提示词 / 排序序号 / 启用开关，已有 id 只读。
  经 `AppState.saveExpertises()` 落盘并刷新。
- **入口**：`home_page._moreMenu` 第一项「AI专长管理」（value `expertises`），
  `_navigate` 路由到 `ExpertisePage`。
- **AppState**：`expertiseBuiltinIds`（refreshExpertises 时由内置库算出，管理页徽标用）；
  `saveExpertises`；`ExpertiseRepository` 改为带 `AppPaths`。
- **badge 样式**：badge 包进与提示词输入框同宽、同款 `OutlineInputBorder`（圆角 4）、
  `minHeight: 96` 的容器；选中绿色 `#43A047` 填充 + 白字、无对勾；未选
  `surfaceContainerHighest` + outlineVariant 描边；`Wrap spacing/runSpacing: 12`。
  待选项过滤 `enabled`。

**改了哪些文件**

- 新增：`lib/ui/pages/expertise_page.dart`、`test/expertise_manage_test.dart`（2 例）
- 改：`lib/models/expertise.dart`、`lib/data/expertise_repository.dart`、
  `lib/core/app_paths.dart`、`lib/state/app_state.dart`、
  `lib/ui/widgets/system_prompt_config.dart`、`lib/ui/pages/home_page.dart`、
  `lib/ui/pages/templates_page.dart`、`lib/ui/pages/template_wizard_page.dart`、
  `test/expertise_test.dart`（+3 例）、`test/template_expertise_test.dart`（+1 例，
  选中态断言改颜色）、`FEATURES.md`（§7 / §9.1）、`DESIGN.md`（§11.2）、`.memory/*`

**怎么验证**

```sh
flutter analyze lib test          # 已跑：No issues found
flutter test                     # 已跑：512 passed, 1 skipped
```

- 新增用例：用户改动重载（编辑/新增/墓碑/停用）、merge 规则、坏用户文件降级；
  管理页添加→编辑→停用→删除→重读不复活；空库空状态；模板页停用项隐藏；
  badge 选中绿色、无对勾。
- 真机要点：①「☰ 更多 → AI专长管理」可增删改专长并停用；②回到模板页切 AI专长，
  停用项消失、选中项绿底无对勾；③删除内置专长后重启 App 不复活；④管理页改动即时
  影响模板可选专长。

**下一步 / 遗留**

- 未提交、未打标签、未推送。
- 专长库随 App 目录走（`<root>/expertises.json`），但**不参与局域网同步**（同步只搬
  会话/项目 XML）；两端专长需各自维护。
- 编辑已有专长时不校验 id 冲突（id 不可改）；新增 id 用 `custom_<8位随机>`，理论碰撞
  可忽略。

## 2026-11-17 · **0.9.0**：会话模板「AI专长」系统提示词配置

**需求**（用户）

在会话模板的系统提示词配置区提供两种互斥方式：**文本输入** / **AI专长**。
专长库多选 badge，按库内 `sort` 升序组合成系统提示词；切换模式不清空另一侧；
未选专长 / 专长库为空都要有明确提示。版本提到 **v0.9.0**。

**做了什么**

- **模型**：新增 `lib/models/expertise.dart` —— `SystemPromptMode`（text/expertise，
  wire=`name`，未知/缺失按 text）、`Expertise`（id/name/description/prompt/sort）、
  `composeExpertisePrompt(ids, library)`（过滤未知 id、跳过空提示词、按 `sort` 升序
  同序号按 id、段间 `\n\n---\n\n`，与点击顺序无关）、`sortExpertiseLibrary`。
- **专长库**：`assets/expertises.json`（10 个内置专长，id/name/description/prompt/sort），
  `lib/data/expertise_repository.dart` 的 `ExpertiseRepository.load()` 读 asset，
  损坏/缺失返回空列表（UI 走空状态）；支持顶层数组或 `{expertises:[…]}` 包装。
- **模板字段**：`SessionTemplate` 新增 `promptMode` / `manualPrompt` / `expertiseIds`
  （XML：`prompt_mode` 恒写、`manual_prompt` 与 `expertise_ids` 非空才写；旧档读出
  text / ''，字节不变）。`systemPrompt` 仍是**解析后的生效值**。`copyWith`/JSON 同步。
- **UI**：新增共享组件 `lib/ui/widgets/system_prompt_config.dart` ——
  `SegmentedButton`（文本输入 / AI专长）+ 文本框 + 专长说明 + badge `Wrap`
  （选中填充主题色 + 对勾，悬停/长按 Tooltip 显示说明，未选时红字
  「请至少选择一个 AI 专长。」，库空显示「暂无可用的 AI 专长。」）。
  接进 `templates_page` 编辑页与 `template_wizard_page` 第 2 步（向导的 AI 调整控件
  只在文本模式展示；`_generate` 成功后自动切回文本模式）。
- **保存规则**：两个入口都校验「专长模式未选专长」→ 拦下保存并提示；保存时
  `systemPrompt` 只由当前模式生成，另一侧写入 `manualPrompt`/`expertiseIds`。
- **AppState**：可选 `ExpertiseRepository` + `expertises` 列表（`load()` 时读取，
  `refreshExpertises()`）；模板列表副标题显示「AI专长 n」。
- **版号**：`dist/bump_version.sh -m 0.9.0 -c` → **0.9.0+1**
  （`pubspec.yaml` + `lib/core/app_version.dart`）。

**改了哪些文件**

- 新增：`lib/models/expertise.dart`、`lib/data/expertise_repository.dart`、
  `lib/ui/widgets/system_prompt_config.dart`、`assets/expertises.json`、
  `test/expertise_test.dart`（9 例）、`test/template_expertise_test.dart`（4 例）
- 改：`lib/models/session_template.dart`、`lib/data/xml/template_xml.dart`、
  `lib/state/app_state.dart`、`lib/ui/pages/templates_page.dart`、
  `lib/ui/pages/template_wizard_page.dart`、`pubspec.yaml`、
  `lib/core/app_version.dart`、`FEATURES.md`（§1.3 / §7 模板行）、
  `DESIGN.md`（§11.2）、`.memory/*`

**怎么验证**

```sh
flutter analyze lib test          # 已跑：No issues found
flutter test                     # 已跑：507 passed, 1 skipped
```

- 新增用例覆盖：asset 解析与排序、组合顺序与点击顺序无关、未知/空条目跳过、
  模板 XML 往返与旧档兼容、编辑页两模式互斥与数据保留、保存按 sort 组合、
  未选拦截、空库空状态。
- 真机要点：①模板新建/编辑 → 系统提示词区顶部有「文本输入 | AI专长」，默认文本；
  ②切 AI专长 → 文本框消失、出现全部专长 badge，点击多选（再点取消），悬停/长按看说明；
  ③先写手动文本再切专长、选几个后保存 → 切回编辑仍能看到原文与勾选；最终提示词按
  专长库顺序拼接；④不选专长直接保存 → 提示且不保存。

**下一步 / 遗留**

- 未提交、未打标签、未推送（按惯例等批次一起发版）。
- 专长库目前只有内置 asset，**没有用户自定义专长的入口**；如需扩展可加
  `<root>/expertises.json` 覆盖/追加（当前 `ExpertiseRepository.load` 只读 asset）。
- 冲突检测按需求未做（仅固定顺序拼接）；`session_wizard` 直接读模板已解析的
  `systemPrompt`，不感知模式。

## 2026-11-17 · token 消耗显示栏：累计耗时 + 缓存利用率

**需求**（用户 2 点）

1. 会话里**每个 assistant 的耗时全部累计**，在 token 消耗显示栏显示**总耗时**。
2. token 消耗的 **cache/input 计算为缓存利用率**，在 token 消耗显示栏显示。

**做了什么**

- **累计耗时**：`Session.totalAssistantDuration`（`lib/models/session.dart`）——
  各轮「最后一条 assistant.`receivedAt` − 本轮起始 user.`sentAt`」之和。
  同一轮多条 assistant（工具往返）**只按最后一条计一次**，否则前一轮时间会被
  重复累计；缺时间戳的旧存档轮次不计入（不猜），负跨度按 0。
- **正在生成的那一轮**：`SessionController.liveRoundElapsed`
  （`lib/session/session_controller.dart`）——按 `AgentRoundStarted` 起算、
  `AgentAssistantCompleted` 落盘后清零，只补未落盘部分，避免与累计值重复。
- **显示**：`UsageBadge` 新增 `duration` 入参，多一段 `耗时 2 分 5 秒`
  （`formatDuration` 从 `MessageBubble` 上移到 `usage_badge.dart`，两处共用）；
  `_Header` 传 `session.totalAssistantDuration + controller.liveRoundElapsed`
  （为 0 时不显示）。
- **缓存利用率**：`TokenUsage.cacheRate`（`lib/models/token_usage.dart`）=
  `cache/input`（0..1，input 缺失/为 0 或 cache 缺失 → `null`，超 1 夹紧）。
  `UsageBadge` 的 cache 段由原始计数改为显示百分比（`cache 75%`），
  input 缺失时退回原始计数；悬停 tooltip 给 `cache 800 / in 1,000 = 80.00%`。
  单条消息气泡与会话状态栏共用同一 badge，两处一致。

**改了哪些文件**

- 改：`lib/models/token_usage.dart`、`lib/models/session.dart`、
  `lib/session/session_controller.dart`、`lib/ui/widgets/usage_badge.dart`、
  `lib/ui/widgets/message_bubble.dart`、`lib/ui/pages/home_page.dart`、
  `test/home_flow_test.dart`（头部新增「耗时 1 分 30 秒」断言）、
  `FEATURES.md`（§9.2 用量角标）、`DESIGN.md`（§8.2 UI 行）、`.memory/*`
- 新增：`test/usage_badge_test.dart`（14 例：cacheRate、totalAssistantDuration
  单轮/多轮/多 assistant/缺时间戳/负跨度、badge 百分比与耗时）

**怎么验证**

```sh
flutter analyze lib test          # 已跑：No issues found
flutter test                     # 已跑：494 passed, 1 skipped
```

- 真机要点：①会话状态栏出现 `耗时 …`，生成过程中会随流式事件跳动，落盘后停在
  各轮之和；②cache 段显示百分比，悬停可见 `cache / in` 原始值；③旧存档（无时间戳）
  不显示耗时，不影响原显示。

**下一步 / 遗留**

- 未提交、未打标签、未推送。与 0.8.2 修订同批待发版。
- 「总耗时」按**轮**累计（含工具执行时间）；若要只算模型生成时间需另定义口径。
- 任务式会话的 `_usageText`（自动执行汇总）仍显示原始 cache 计数，未加百分比。

## 2026-11-17 · **0.8.2 修订**（笔记「最近」改「笔记」/ 自动保存间隔可配 / 收纳箱虚拟文件夹 / 续判默认提示词）

**需求**（用户 4 点）

1. 笔记边栏的 **[最近] 改为「笔记」**。
2. 笔记自动保存 = **停止输入后 10 秒**，**设置页可改**。
3. 笔记的**收纳箱 = 虚拟文件夹**：可把笔记归到一起、折叠/展开查看。
4. **默认自动续判提示词**改为
   `本轮对话已累计调用工具 {n} 次，若任务已完成请直接输出最终答复，不要再调用工具；若任务仍需继续，请发起对话继续调用工具。`
   设置页加「**设为默认自动续判提示词**」按钮（升级用户一键同步）。

**做了什么**

- **[最近]→[笔记]**：`NoteList` 分区由 `置顶 / 最近 / 归档` 改为
  `置顶 / 各收纳箱 / 笔记 / 归档`（`_sectionHeader(context, '笔记')`），每篇只出现一次。
- **收纳箱**：`Note.folder`（front-matter 白名单新 key `folder`，**非空才写**，旧文件
  字节不变；旧索引读出 `''`，**未 bump `CatalogIndex.version`**）、`NoteSummary.folder` /
  `NoteIndexEntry.folder`（`index.json` 里亦只在非空时出现）；`AppState.noteFolders` +
  `setNoteFolder` / `renameNoteFolder` / `clearNoteFolder`（后两者批量改 front-matter，
  笔记文件位置不动）。UI：`NoteList` 每个箱子一行标题（箱名 + 篇数，点标题折叠/展开，
  状态存 `SharedPreferences: notes_folders_collapsed`；右侧菜单「重命名 / 清空」），
  行菜单与笔记面板菜单都有「收纳箱…」（共用新弹层
  `lib/ui/widgets/note_folder_dialog.dart`：`showNoteFolderDialog` /
  `showNoteFolderRenameDialog`，空名 = 移出）。**磁盘上没有箱子目录**。
- **自动保存间隔**：`AppConfig.noteAutoSaveSeconds`（默认 10，clamp 1–3600，
  JSON `note_auto_save_seconds`）；设置页新增「笔记」段输入框；`NotesPanel._onBodyChanged`
  按配置计时（内部笔记与外部 md 写回共用同一条路径）。
- **续判提示词**：`kDefaultContinuePrompt` 换成新文案（只留 `{n}`，引擎仍替换
  `{limit}` 兼容老自定义）；设置页提示词下方加「设为默认自动续判提示词」按钮
  （写回 config 并提示，不覆盖其他字段）；label 改为「（{n} = 累计工具调用次数）」。
  **不做启动迁移** —— 老 config 保留旧文案，由用户点按钮同步。

**改了哪些文件**

- 改：`lib/models/note.dart`、`lib/data/xml/note_md.dart`、
  `lib/data/index_repository.dart`、`lib/state/app_state.dart`、
  `lib/models/app_config.dart`、`lib/ui/widgets/note_list.dart`、
  `lib/ui/pages/notes_panel.dart`、`lib/ui/pages/settings_page.dart`、
  `test/note_editor_test.dart`（自动保存用例改按配置推进假时钟）、
  `test/external_doc_ui_test.dart`（写回等待预算 200→400 轮）、
  `FEATURES.md`（§4.2 / §7.1 / §8）、`.memory/*`
- 新增：`lib/ui/widgets/note_folder_dialog.dart`、`test/note_folder_test.dart`
  （9 例：front-matter 往返/旧档、索引与旧索引、AppState 增删改名、NoteList 分区、
  折叠持久化、行菜单归箱、箱子改名）

**怎么验证**

```sh
flutter analyze lib test          # 已跑：No issues found
flutter test                     # 已跑：480/480 全绿
dist/build_apk.sh -p             # 真机：见下
```

- 真机要点：①笔记列表分段标题是「笔记」不是「最近」；②笔记行菜单「收纳箱…」输入
  名字 → 笔记出现在该箱（标题行显示篇数）；点箱名折叠/展开，切走再回来仍保持；
  箱子菜单可改名/清空；③编辑笔记停手 10 秒后落盘（状态条 已保存），设置页改成 1 秒
  后 1 秒即存；④设置页点「设为默认自动续判提示词」→ 提示词框变成新文案并保存。

**下一步 / 遗留**

- 未提交、未打标签、未推送；`pubspec.yaml` 仍是 **0.8.1+1**，发版先
  `dist/bump_version.sh -z 1 -c`（→ `0.8.2+1`）再 `flutter test test/app_version_test.dart`。
- 收纳箱目前一篇笔记只属于一个箱子（单 `folder` 字段）；要「一篇多箱」需改成列表语义。
- 外部 md 写回也用 10 秒静默间隔（与笔记共用），如觉得太迟可另加独立配置。

## 2026-11-17 · **0.8.1 修订**（消息时间戳 / 任务查看编辑 / 更多菜单瘦身 / 项目标签 + 侧栏搜索）

**需求**（用户 6 点）

1. user 对话卡底部加**发送日期时间**（精确到分钟）。
2. assistant 对话卡底部加**接收（最后一个字）日期时间**（精确到分钟）+ **本轮耗时**
   （= assistant 接收 − 本轮起始 user 发送）。
3. 任务式会话的**任务列表页可查看/编辑任务标题与内容**。
4. 移除顶栏「三横线」菜单第 2 段（打开 md 文件 / 打开文件夹 / 输入文件路径 /
   输入文件夹路径 / 重新扫描外部目录 / 关闭外部目录）。
5. 会话边栏的**项目 / 全局会话可设标签**；展示标签 badge；可按选中标签 badge 筛选。
6. 侧栏增加**项目 / 全局会话 / 标签搜索**：`#文本`=搜标签、`$文本`=搜全局会话、
   `文本`=搜项目。

**做了什么**

- **时间戳**：`SessionMessage` 新增 `sentAt` / `receivedAt`（XML 属性
  `sent_at` / `received_at`，**只在有值时写**，旧文件字节不变、旧档读出 `null`）。
  写入点：`AgentEngine.run`（首条 user / assistant / 预算续判合成 user / 中断抢救
  的部分 assistant）、`SessionController.seedTaskMessage`、压缩会话、向导读取消息；
  `Session._copyMessage` / `_messagesToFirstUser` 一并复制。展示在
  `MessageBubble`：user 卡 `发送 yyyy-MM-dd HH:mm`，assistant 卡
  `接收 … · 本轮耗时 …`（耗时由 `_SessionChatPanelState._turnUserAt` 往前找最近一条
  user 的 `sentAt`）。
- **任务查看/编辑**：`showTaskEditorDialog(context, {existing})` 预填并回传同 id 的
  `TaskItem`；`TaskListView` 每行加「编辑」按钮（tooltip「查看 / 编辑任务标题与内容」），
  保存即 `persistSession`。
- **「更多」菜单瘦身**：删掉第 2 段 6 个条目与其分隔线；`_externalMenuActions` /
  `_onExternalMenu` / `_askExternalPath` 一并删除（`_pickExternalFile` /
  `_pickExternalDirectory` 仍由笔记列表外部区使用）。
- **项目标签**：`Project.tags`（XML `<tags>`、`ProjectIndexEntry.tags`）、
  `AppState.setProjectTags`、项目行菜单「编辑标签」、项目/会话行展示标签 badge
  （点击 = 按该标签筛选）。
- **侧栏搜索/筛选**：新增纯函数 `lib/models/sidebar_filter.dart`
  （`parseSidebarSearch` / `projectMatchesSearch` / `sessionMatchesSearch` /
  `matchesTagFilter` / `matchesTagQuery`）；`_Sidebar._sessionList` 顶部加搜索框
  （`Key('sidebar-search')`），三种模式各自决定显示项目段 / 全局段；标签 chips 与
  `#标签` 同时作用于项目与会话。

**改了哪些文件**

- 改：`lib/models/session_message.dart`、`lib/models/session.dart`、
  `lib/models/project.dart`、`lib/models/catalog_index.dart`、
  `lib/data/xml/session_xml.dart`、`lib/data/xml/project_xml.dart`、
  `lib/agent/agent_engine.dart`、`lib/session/session_controller.dart`、
  `lib/state/app_state.dart`、`lib/ui/widgets/message_bubble.dart`、
  `lib/ui/widgets/task_session_view.dart`、`lib/ui/pages/home_page.dart`、
  `lib/ui/pages/session_wizard_page.dart`、`FEATURES.md`、本索引
- 新增：`lib/models/sidebar_filter.dart`、`test/sidebar_filter_test.dart`、
  `test/sidebar_search_test.dart`
- 测试改动：`test/session_xml_test.dart`（+时间戳往返/旧档）、
  `test/home_flow_test.dart`（消息时间戳展示）、
  `test/task_session_flow_test.dart`（+任务编辑）、
  `test/home_template_dialog_test.dart` / `test/template_default_test.dart`
  （欢迎页输入改用 `Key('welcome-input')`，因为侧栏多了搜索框，
  `find.byType(TextField).first` 不再命中）

**怎么验证**

```sh
flutter analyze lib test          # 已跑：No issues found
flutter test                     # 已跑：470/470 全绿
dist/build_apk.sh -p             # 真机：见下
```

- 真机要点：①发一条消息 → user 卡底部有「发送 日期 时间」、assistant 卡底部有
  「接收 … · 本轮耗时 …」；②任务列表行点「编辑」→ 改标题/内容 → 保存即生效；
  ③「☰ 更多」里已无外部 md 6 项；④项目行菜单「编辑标签」，项目/会话行出现 badge，
  点 badge 或 chips 筛选；⑤侧栏搜索框输入 `文本` / `$文本` / `#文本` 分别收敛。

**下一步 / 遗留**

- 未提交、未打标签、未推送、未 bump 版号（`pubspec.yaml` 仍 `0.8.0+1`）。
  发版时先 `dist/bump_version.sh -c -z 1`（→ `0.8.1+1`）再
  `flutter test test/app_version_test.dart`。
- 时间戳只在新消息上产生；旧消息不补（展示层对 `null` 不显示）。
- 「输入文件路径 / 输入文件夹路径」能力随菜单项删除而**彻底移除**（笔记列表外部区
  只剩打开 md / 打开文件夹 / 重新扫描 / 关闭目录）；如需保留需另加入口。

## 2026-11-10 · 发布 **0.8.0**（同步 + 未索引文件 + 全局会话兜底 + bump_version 增强）

**本轮改动**（工作区一次提交，未拆分成多个 commit）

1. **端到端同步**：`lib/sync/sync_service.dart`（单向链路 + host 任务队列）、
   `lib/data/sync_repository.dart`、`lib/models/sync_item.dart`、
   `lib/ui/pages/sync_page.dart`（左右两栏折叠树 / 窄屏 Tab）；见 ARCHITECTURE 不变量 28、
   GOTCHAS §30。
2. **未索引文件**（`sessions/`/`projects/` 里有、`index.json` 里没有的文件）：
   `lib/data/orphan_repository.dart`、`lib/models/orphan_file.dart`、
   `lib/ui/pages/orphans_page.dart`，入口在侧栏「☰ 更多 → 未索引文件」。
3. **全局会话兜底**：`lib/models/archive_group.dart` 的
   `buildOrphanProjectSessions` / `buildArchivedGlobalSessions(missingProjectIds:)`，
   `AppState.knownProjectIds`、`archivedGlobalSessions`；项目条目缺失的会话并入
   「全局会话」只换图标（`folder_off_outlined`）；见 ARCHITECTURE 不变量 13 补注。
4. **`dist/bump_version.sh`**：`-y/-x` 低位归零、`-f/--frozen`、`-m/--manual`、
   `-d/--direct`、构建号随版号重置为 1；`VERSIONING.md` 同步。
5. **`packages/desktop_drop/`（vendored 0.8.4）**：只为消掉 `build apk` 的 KGP 误报
   （`apply plugin: 'kotlin-android'` → `pluginManager.apply(...)`）；GOTCHAS §31。
6. 版号：**0.8.0+1**（`pubspec.yaml` + `lib/core/app_version.dart`，用户已自行提升）。

**发布状态**：已提交 `f5f2a67`、打标签 **`v0.8.0`**（annotated）并推送 `origin main` + tag
（tag 推送会触发三个 build workflow + `publish-gitcode` 串行发布）。

**怎么验证**（本轮按用户要求**不测试不编译**）

```sh
flutter analyze lib test
flutter test test/archive_group_test.dart
dist/build_apk.sh -p     # 真机：同步两端清单、未索引文件恢复/删除、侧栏全局会话里的孤儿条目
```

**下一步 / 遗留**

- 已知遗留见下面各条（附件/笔记/`.memory` 不随同步传输；`mobile_scanner` 仅
  Android/iOS/macOS；orphan 项不参与同步）。待办：项目 XML 解析失败时
  `IndexRepository._matchesDisk` 恒不匹配 → 每次 `load()` 全量重建。

## 2026-11-10 · `dist/bump_version.sh` 新增 `-d/--direct`（参数改绝对值）

**需求**（用户）：`-d` 把 `-z/-y/-x/-b` 的值从「增量」改为「实际值」，
例：`0.5.3+4` 跑 `-b 1 -d` → `0.5.3+1`。

**做了什么**（`dist/bump_version.sh`）

- 新增状态 `DIRECT` / `SET_MAJOR`；`-x` 改为可选带值（下一位是数字就吞掉，否则默认 1），
  这样 `-d -x 2` 才有「设为 2」的写法（不带 `-d` 时 `-x 2` = 主版本 +2）。
- `need_n`（>0）拆出 `need_num`（>=0）供 `-z/-y/-x` 用；解析完再校验：
  `DIRECT=0` 时 `-z/-y/-x` 给 0 直接 `die`（0 只在 `-d` 下表示「设为 0」）。
- `-d` 单独出现（没有 `-z/-y/-x/-b`）→ `die`（在默认 `-z 1` 之前判）。
- 计算段：`DIRECT` 分支下 `NEW_*` 先取原值，再按 `SET_*` 覆盖；归零改成显式布尔
  `ZERO_MINOR`/`ZERO_PATCH`，`-d` 下用「给出的值 > 原值」判断是否算一次抬升
  （`-d -y 2` 在 0.5.x 上是降级，不归零）。
- 构建号：`DIRECT && STEP_BUILD>0` → `NEW_BUILD=STEP_BUILD`（绝对值优先于「版号变→1」）；
  否则走原来的「版号变→1 / 版号不变→累加」。
- 计划输出多一行 `（-d 直接赋值：给出的段替换原值，其余保持不变）`；头注释与 usage 同步。

**验证**：`bash -n` 通过；`/tmp/bv3` 假 `pubspec.yaml` + `app_version.dart`
（`0.5.3+4`）跑：`-b 1 -d` → `0.5.3+1`（用户原例）、`-d -z 5` → `0.5.5+1`、
`-d -y 2` → `0.2.5+1`（降级不归零）、`-d -y 2 -z 3` → `0.2.3+1`、`-d -x 2` → `2.0.0+1`、
`-d -x 2 -z 9` → `2.0.9+1`、`-d -x 0 -y 0 -z 0` → `0.0.0+1`、`-d -z 6 -b 3` → `0.0.6+3`、
`-d`（报错）、`-z 0`（报错）。未在仓库真跑。

## 2026-11-10 · `dist/bump_version.sh` 构建号随版号重置为 1

**需求**（用户）：`x.y.z` 中任一段发生变化，构建号就调回 `1`。

**做了什么**（`dist/bump_version.sh`）：算完 `NEW_VER` 后加一段判定 ——
`NEW_VER != VER` → `NEW_BUILD=1` 且置 `BUILD_RESET=1`（此时若给了 `-b N` 打印
「版号已变，构建号重置为 1：忽略 -b N」）；`NEW_VER == VER` → `NEW_BUILD=BUILD+STEP_BUILD`。
`-m` 也走这条规则（版号真的变了才重置）。头注释 + `-b`/`-m` 的示例同步改写。

**语义总结**（`0.7.7+5` 为例）：`-z 1` → `0.7.8+1`；`-y 1` → `0.8.0+1`；`-x` → `1.0.0+1`；
`-b 2`（版号不变）→ `0.7.7+7`；`-y 1 -b 3` → `0.9.0+1` 且提示忽略 `-b`。
想「新版本第 2 次打包」= 先升版（`+1`）再 `-b 1`（`+2`）。

**验证**：`bash -n` 通过；`/tmp/bv2` 里用假 `pubspec.yaml` + `app_version.dart` 跑遍
`-z 1` / 无参 / `-b 2` / `-y 1` / `-y 1 -b 3` / `-z 2 -b 3` / `-x -f` / `-m 3.0.0` /
`-m 3.0.0 -b 5`（版号未变 → `+6`）/ `-m` 重复（nothing to do）/ `-b 1`，结果与文档一致。
**未在仓库真跑**（会改真实版号）。`VERSIONING.md` 的「构建号与版本号绑定」「商店构建号
必须递增」两段同步改写（后者注明改 `NEW_BUILD=1` 一行即可回到全局计数器）。

## 2026-11-10 · `dist/bump_version.sh` 补「低位归零」+ `-f/--frozen` + `-m/--manual`

**需求**（用户）：`-y` 升次版本时修订号默认归 0；`-x` 升主版本时次/修订默认归 0；
`-f/--frozen` 关掉归零；`-m x.y.z` 直接把版号设成给定值。

**做了什么**（只改 `dist/bump_version.sh` 与 `VERSIONING.md`）

- 新增 `FROZEN` / `MANUAL` / `SET_MINOR` / `SET_PATCH` / `VER_BUMP` 五个状态；
  `-z`/`-y` 打 `SET_PATCH`/`SET_MINOR`，`-z/-y/-x` 打 `VER_BUMP`（`-b` 不打）。
- 计算段：先算 `NEW_*`，再在 `FROZEN -eq 0` 时归零 ——
  `STEP_MAJOR>0` → `NEW_MINOR=0`（`SET_MINOR` 为 0 时）、`STEP_MAJOR>0||STEP_MINOR>0`
  → `NEW_PATCH=0`（`SET_PATCH` 为 0 时）。构建号从不归零。
- `-m V`：剥前导 `v`、正则校验 `x.y.z`，直接取三段；构建号 `= BUILD + STEP_BUILD`；
  与 `-z/-y/-x` 同用即 `die`（`-b` 允许，所以用 `VER_BUMP` 判）。
- 无任何升版参数时默认 `-z 1` 的条件加上 `[ -z "$MANUAL" ]`。
- 计划输出多两行提示：`（低位已归 0，加 -f 可保持递进）` / `（-m 直接指定版号，构建号 …）`。
- `usage()` 由 `sed -n '2,23p'`（硬编码行号，头部一改就截断）换成
  `awk` 逐行输出所有 `#` 注释行 —— 以后改头注释不必再同步行号。

**怎么验证**：`bash -n` 通过；在 `/tmp` 造了假 `pubspec.yaml` + `app_version.dart` 跑遍
`-s` / 无参 / `-z 3` / `-y 1` / `-y 1 -f` / `-x` / `-x -f` / `-b 2` / `-m 1.2.3` /
`-m 1.2.3 -b 4` / `-m v2.0.0` / `-m … -y 1`（应报错）/ `-y 2 -z 3`（修订号保留 +3），
结果与文档一致（0.7.7+5 → `-y 1` = 0.8.0+5、`-y 1 -f` = 0.8.7+5、`-x` = 1.0.0+5）。
**未在本仓库真跑**（会改真实版号）。

**下一步 / 遗留**

- `dist/build_apk.sh` / `build_deb.sh` / gitcode 发布脚本都从 `pubspec.yaml` 读版号，
  无需跟着改。
- 发版仍走：`dist/bump_version.sh -c [-z/-y/-x/-b/-m …]` → `flutter test test/app_version_test.dart`
  → `dist/build_apk.sh -p`。

## 2026-11-10 · 修「索引与 sessions/ 都有的会话在侧栏消失」（项目条目缺失的会话）

**真机现象**：`index.json` 与 `sessions/` 里都存在的会话（如 `aa592f91`「Coder1」、
`485c9797` 的 Coder/Coder2/Coder3、`b689162c` 的百合小说/NSFW 系列）在会话列表里看不到。

**根因**（不是索引解析）：`_Sidebar._sessionList` 只渲染两类条目 ——
① `projectId.isEmpty` 的「全局会话」；② `projects` 里**实际存在的项目分组**
（`visible.where((s) => s.projectId == project.id)`）。这些会话的 `project` 指向的项目
XML 已不存在（用户那份 index 只有 `130f55a2`/`36af0f0f` 两个项目，而会话里的
`project` 是 `485c9797`/`b689162c`），于是既不进全局、也落不进任何分组 →
**在侧栏彻底不可见，但数据完好**。归档页同类逻辑（`buildArchivedGlobalSessions` 只认
`projectId.isEmpty`）会让"项目已消失 + 已归档"的会话两边都看不到。

**拍板结论**（用户）：**不新增分组** —— 这类会话并入「全局会话」，只换图标标识。

**做了什么**

- `lib/models/archive_group.dart`：新增 `buildOrphanProjectSessions(sessions, projectIds:)`
  （所属项目不在传入集合内的会话，`projectIds` 由调用方给它**实际渲染**的 id）；
  `buildArchivedGlobalSessions` 增可选 `missingProjectIds`（默认空集，旧行为不变）。
- `lib/ui/pages/home_page.dart` `_sessionList`：`orphanIds` 用上面的 helper 算，
  `global` 改为 `projectId.isEmpty || orphanIds.contains(id)`；全局列表里这类条目的
  leading 换成 `Icons.folder_off_outlined` + Tooltip「所属项目条目缺失（已删除 /
  未同步 / 已归档）」，正常条目仍是 `Icons.chat_bubble_outline`。
  **没有新增分组段**（先前加过的「未归属项目的会话」段已撤回）。
- `lib/state/app_state.dart`：新增 `knownProjectIds`（活动 + 归档）；
  `archivedGlobalSessions` 把「项目已不存在的归档会话」并入（归档页「归档·全局」Tab 不再吞掉）。
- `lib/ui/pages/archive_page.dart`：`_ArchivedGlobalSessions` 文档同步。
- `test/archive_group_test.dart`：+3 例（缺失项目会话归全局、孤儿筛选、无项目渲染时全孤儿）。

**怎么验证**

```sh
flutter analyze lib test            # 已跑（相关 3 文件）：No issues found
flutter test test/archive_group_test.dart   # 已跑：13/13 通过
dist/build_apk.sh -p                # 真机：全局会话里应出现 Coder1 等 8 个，图标是断开的文件夹
```

**下一步 / 遗留**

- 数据侧不修（不自动改 `project` 字段）：项目 XML 若以后同步回来，分组会自动恢复。
- `SessionInfoDialog` 仍是只读，没有「重新归属到某项目」的入口；需要的话再加。
- 顺带发现：若某个项目 XML 存在但 `ProjectXml.decode` 失败，`IndexRepository._matchesDisk`
  永远不匹配 → 每次 `load()` 都整体 `rebuild()`（重解析全部会话 XML，慢），值得单独修。

## 2026-11-10 · 局域网同步改为「单向驱动 + 任务队列」（修 PC 端看不到手机清单）

**真机现象**：手机能看到两端清单，PC 端只看到自己的、对端 0 项，状态条报
`读取对端清单失败：SocketException: 连接被拒绝 (address=192.168.100.48, port=…)`。

**根因**：配对握手只能证明 **guest → host 可达**（扫码/输码的一端主动拨号）。
原实现要求反向也通（host 主动连 guest 的临时监听端口），而这一方向在真机上常见地
不通：Android/ROM 防火墙拦入站、页面重建后临时端口失效。诊断要点：
「一方能看到两栏、另一方反时报连接被拒绝」= 单向可达，不是 token/端口写错。

**改法**（只改 `lib/sync/sync_service.dart`，UI 与仓库层不动）：

- 新增 `_Role { none, host, guest }`。**host = 显示配对码的一端**（保持监听，但**从不
  主动建连**）；**guest = 扫码/输码的一端**（不需要监听、也不再起服务器）。
- 统一的动作集合落在 `_execute(action, args)`（`manifest` / `export` / `import`），两侧
  共用。`_call()` 分派：guest 直接 `POST /xchat-sync/rpc`；host 走任务队列。
- 任务队列：host 的 `_enqueue()` 生成任务 id + `Completer`（30s 超时）放进 `_tasks`；
  guest 的 `_pollLoop()` 每 700ms `POST /poll` 取任务 → 本地 `_execute` →
  `POST /result {id, ok, result|error}`；host 在 `/result` 里 complete 对应 Future。
  失败时 guest 按 1–5s 退避重试并把「与对端断开（重试中…）」显示在状态条。
- `/pair` 请求体不再需要 port（`{code, device, token}`）；host 侧 `_peerPort = 0`，
  `peerAddress` 对 host 只显示 IP。
- `_deviceLabel()`：Android 的 `Platform.localHostname` 恒为 `localhost`，这种标签没有
  区分度 → 回落成「Android 设备 / Windows 设备 / Mac / iOS 设备 / Linux 设备」。
- 断开/关页面时 `_failPending()` 让所有等待中的 host 调用立刻失败（不再干等 30s）。

**改了什么文件**：`lib/sync/sync_service.dart`（重写）、`lib/ui/pages/sync_page.dart`
（断开按钮的显示条件改为 `paired || listening`）、`.memory/ARCHITECTURE.md`（不变量 28
改写）、`.memory/GOTCHAS.md`（§30 改写）。

**怎么验证**

```sh
flutter analyze lib     # 已跑：No issues found
dist/build_apk.sh -p
```

- 真机要点：PC 生成配对码 → 手机扫码 → **两端都应显示对端清单**（PC 的「对端」由手机
  轮询取任务后回传）；PC 勾选后点「同步」→ 手机侧应在 1 秒内开始接收；把手机同步页关掉
  → PC 端应在 30s 内报「对端没有响应（它可能已离开同步页）」，重新配对即恢复。
- 只有 guest 需要 `HttpServer`（host 才监听）；Linux/Windows 端的 `mobile_scanner` 仍
  不可用，靠手输配对码 + 地址。

## 2026-11-10 · 局域网双端配对同步（会话/项目）+ 扫码配对

**做了什么**

- **协议**：两端都跑同一个 `lib/sync/sync_service.dart` 的 `SyncService`（各监听一个
  临时端口，`InternetAddress.anyIPv4`）。配对：一端 `startPairing()` 生成 6 位配对码 +
  二维码；另一端 `pair(host, port, code)` 先起自己的监听，再 `POST /xchat-sync/pair`
  （body: code / device / 自己的 port / 共享 token）——**被配对端用请求的
  `connectionInfo.remoteAddress` 记住对端地址**，所以不需要猜本机 LAN IP（只有二维码
  里的地址靠 `NetworkInterface.list` 挑私网 IPv4）。成功后两端共享随机 token，之后的
  `/manifest`（GET）、`/export`、`/import`（POST）都带 `x-sync-token` 头 —— 链路**对称**，
  两边都能拉/推。
- **清单与传输**：`lib/data/sync_repository.dart` 的 `SyncRepository.manifest()` 只读
  `index.json` 的**活动**桶（归档桶不出现）；`exportItems(keys)` 读原始 XML 发出；
  `importItems()` 先项目后会话，`updated_at` 不更新的一律跳过（两端跑一遍即收敛）。
- **两条硬规则落在 repository**：①归档的不接收（清单不含 + 导入时再判一次 `isArchived`）；
  ②工作目录不同步（项目沿用本机已有 sandbox 或 `paths.projectSandboxDir(id)`；会话用
  所属项目的 sandbox，项目不同步/不存在时 `paths.sessionSandboxDir(id)` 并把 `projectId`
  清空；系统提示词里对端的 sandbox 路径字符串被替换成本机路径）。
- **导入后刷新**：`AppState.refreshAfterSync(ids)` —— 先丢掉这些会话的内存缓存再重载
  四个列表（缓存里的副本必然过期）。被对端 `/import` 命中的一端也会自动刷新并重算清单。
- **UI**：新增 `lib/ui/pages/sync_page.dart`（侧栏「☰ 更多 → 局域网同步」进入，
  `_navigate` 的 `'sync'` 分支）。未配对：左「本机配对码」（大号 6 位数字 + `QrImageView`
  二维码 + 地址:端口）/ 右「连接另一台设备」（`mobile_scanner` 扫码 + 手输配对码/地址/端口）。
  已配对：左右两张卡片清单（`CheckboxListTile`），**复选框状态按 `kind:id` 存一份
  `Set<String> _checked`** —— 同一 id 出现在两栏时勾一边等于勾两边；底部「同步」按
  勾选集合先拉后推。宽 <760 时两栏改为上下堆叠。

**改了什么文件**

- 新增：`lib/models/sync_item.dart`（`SyncItemSummary` / `SyncItemPayload` /
  `SyncImportOutcome` / `SyncReport`）、`lib/data/sync_repository.dart`、
  `lib/sync/sync_service.dart`（含 `SyncPairTarget` 二维码编解码）、
  `lib/ui/pages/sync_page.dart`（含 `_ScanSheet`）
- 改：`lib/state/app_state.dart`（新增 `refreshAfterSync`）、
  `lib/ui/pages/home_page.dart`（☰ 菜单「局域网同步」+ `'sync'` 路由）、
  `pubspec.yaml`（`qr_flutter ^4.1.0`、`mobile_scanner ^7.4.2`）、
  `android/app/src/main/AndroidManifest.xml`（`CAMERA`）、
  `ios/Runner/Info.plist`（`NSCameraUsageDescription`）、
  `macos/Runner/Release.entitlements`（`network.server`）、`FEATURES.md`（§7 一行）
- 索引：`ARCHITECTURE.md` 不变量 28、`GOTCHAS.md` §30、`MAP.yaml`（生成器刷新）

**怎么验证**

```sh
flutter pub get --offline     # 已跑：129 依赖变更，qr_flutter/mobile_scanner 解析成功
flutter analyze lib           # 已跑：No issues found
dist/build_apk.sh -p
```

- 真机要点：两部手机同一 WiFi → A 打开「局域网同步 → 生成配对码」→ B 扫码（或手输
  6 位码 + A 屏上的地址/端口）→ 两端都出现左右两栏清单 → 勾选 → 「同步」→ 会话出现在
  另一端侧栏；把一个项目归档后重进同步页 → 该项目与其会话都不在清单里；同步过来的会话
  的 sandbox 指向**本机**目录，系统提示词里的「工作空间根目录」已改写。

**下一步 / 遗留**

- 附件（`<sandbox>/attachments/` 里的文件）**不随会话传输**，导入端只拿到路径；要同步
  附件需要再加一层文件传输。
- `.memory/` 项目记忆文件不同步（项目 XML 走了，记忆目录没走）；导入后下次启动
  `healProjectMemory` 会补骨架，但内容不会来自对端。
- 笔记（notes）不在同步范围（本轮只要求会话/项目）。
- 没有发现协议（mDNS/UDP 广播），跨网段/多网卡时二维码里的地址可能是错的，需要手输。
- token 只做「同一次配对」的鉴权，没有 TLS；仅限可信局域网。
- 同步页关闭即断开监听（`SyncService.dispose` 关服务器），没有后台常驻配对。

## 2026-11-10 · 解除类型限制 + 双体积上限（图片 / 非图片）· 发布 0.7.16

- 版本：`dist/bump_version.sh -z 2 -c` → **0.7.16+1**（`pubspec.yaml` +
  `lib/core/app_version.dart` 同步；`flutter test test/app_version_test.dart` 通过）。
- 已提交（含 `.memory/` 与生成的 plugin registrant / `pubspec.lock`）；**未打标签、未推送**。

- **不再按类型拒绝**：`AttachmentKind` 增第三态 `file` —— 图片内联 base64、文本
  （含 docx/xlsx/pptx 抽取）内联正文、**其余任意文件**只把沙箱相对路径与体积告诉模型，
  由 `read_file`/`shell` 去读（`outbound_adapter._attachmentPart` 的 `isOpaqueFile` 分支）。
- **两个体积上限**：新增 `AppConfig.maxFileAttachmentBytes`（默认 25MB，硬顶 512MB，
  `kDefaultMaxFileAttachmentBytes` / `kMaxFileAttachmentBytesCap`），图片仍用
  `maxAttachmentBytes`（默认 5MB，硬顶 64MB）。`collectAttachments` 按 kind 选阈值；
  `AgentEngine._storeAttachments` 的复制上限也按 kind 选。设置页多一个「单个非图片
  文件体积上限（MB，0=不限制）」输入框（`_maxFileAttachment` + `_mbText` / `_parseMb`）。
- intake 里删掉了 `kMaxTextAttachmentBytes` 的硬拒绝（文本改为读时截断
  `kMaxTextAttachmentChars`）；Office 抽取失败降级为 `file` 而不是拒绝。
- 改：`lib/models/app_config.dart`、`lib/models/message_attachment.dart`、
  `lib/data/attachment_intake.dart`、`lib/agent/agent_engine.dart`、
  `lib/llm/outbound_adapter.dart`、`lib/ui/pages/settings_page.dart`、
  `lib/ui/pages/home_page.dart`、`lib/ui/widgets/input_area.dart`、
  `lib/ui/widgets/message_bubble.dart`、`lib/ui/widgets/file_drop_zone.dart`、`FEATURES.md`。
- 验证：`flutter analyze lib` 无问题；`flutter test test/message_attachment_test.dart
  test/agent_image_attach_test.dart test/task_premark_test.dart test/task_session_test.dart`
  → 56/56 通过。

## 2026-11-10 · 拖拽文件到主区 → LLM 可读（含 Office 抽取 / 沙箱内不复制）

**做了什么**

- **拖拽入口**：新增 `lib/ui/widgets/file_drop_zone.dart`（`FileDropZone` 包
  `desktop_drop` 的 `DropTarget`，拖入时半透明高亮 + 文案）。`_SessionChatPanel.build`
  的整列被它包住，`InputArea` 挂 `key: _inputKey`（`_SessionChatPanelState._inputKey`），
  拖放回调 → `InputAreaState.stagePaths(paths)`。依赖新增 `desktop_drop: ^0.8.4`
  （0.8.x 要求 Android AGP 9，本仓库已是）。
- **附件两类**：`MessageAttachment.kind`（`AttachmentKind.image|text`，默认 image，
  旧 XML/旧 JSON 语义不变）、`isText`、`readText()`（`utf8.decode(allowMalformed)`）。
  XML 写 `<attachment kind="image|text" …>`，读回按 kind。
- **分类只在一处**：`lib/data/attachment_intake.dart` 的 `collectAttachments(paths,
  maxImageBytes:)` —— 图片按扩展名；`.docx/.xlsx/.pptx` 抽文本；其余按**内容**判文本
  （前 8KB 无 NUL + 基本可解 UTF-8 + 控制字符占比低）；文件夹/二进制/超限分别记入
  `unsupported / oversized` 并由 `note` 生成 SnackBar 文案。`InputArea` 的「附件」按钮
  也从 `FileType.custom(图片)` 改为 `FileType.any`，与拖拽同一条路径。
- **Office 抽取**：新增 `lib/data/office_text.dart`（`extractOfficeText`，
  `archive` + `xml`，纯 Dart）。docx 走 `word/document.xml`（`w:p`/`w:t`/`w:tab`/
  `w:br`/`w:tr`）；xlsx 走 `sharedStrings.xml` + `xl/worksheets/sheetN.xml`（按
  `t="s"` / `inlineStr` / 裸 `<v>` 三种取法，`--- 工作表：名称 ---` 分段）；
  pptx 走 `ppt/slides/slideN.xml`（`--- 幻灯片 N ---` 分段）。抽出的文本写入系统临时
  目录的 `.txt`，附件名仍是原文件名（`报告.docx`），发送时被复制进 `attachments/`。
  旧二进制格式（`.doc/.xls/.ppt`）与 `.pdf` 不支持，归 `unsupported`。
- **出站**：`outbound_adapter.dart` 的 `_imageParts` → `_attachmentParts` /
  `_attachmentPart`：`isText` → `TextPart('<file name="…">\n…\n</file>')`，否则
  base64 `image_url`；图片仍在正文之前、提问正文最后。
- **沙箱内不复制**：`AgentEngine._storeAttachments` 新增 `_sandboxPath(file)` ——
  `p.canonicalize` 后 `p.isWithin(session.sandbox, path)` 成立就**原地引用**（存绝对
  路径），不再复制进 `attachments/`；复制分支的扩展名改为优先取**源文件**的扩展名
  （Office 抽取的 `.txt` 临时文件因此不会被存成 `.docx`）。
- UI：`input_area` 的芯片按类型换图标、按钮换 `Icons.attach_file` 并提示可拖入；
  `message_bubble` 里文本附件显示文件名芯片（图片仍是缩略图）；依赖新增 `archive: ^4.1.0`。

**改了什么文件**：新增 `lib/data/attachment_intake.dart`、`lib/data/office_text.dart`、
`lib/ui/widgets/file_drop_zone.dart`；改 `pubspec.yaml`、`lib/models/message_attachment.dart`、
`lib/data/xml/session_xml.dart`、`lib/llm/outbound_adapter.dart`、`lib/agent/agent_engine.dart`、
`lib/ui/widgets/input_area.dart`、`lib/ui/widgets/message_bubble.dart`、`lib/ui/pages/home_page.dart`、
`.memory/ARCHITECTURE.md`（不变量 26/27）、`.memory/GOTCHAS.md`（§29）。

**怎么验证**（已跑部分）

```sh
flutter pub get --offline        # 已跑：126 依赖变更，desktop_drop/archive 解析成功
flutter analyze lib              # 已跑：No issues found
flutter test                     # 未跑（本轮没留测试；Office 抽取用临时脚本验过 docx/xlsx/pptx 各一份样例）
dist/build_apk.sh -p             # 未跑（改了 pubspec，需要重新出包）
```

- 临时冒烟脚本已删除：python 造的 `a.docx / b.xlsx / c.pptx` 放在 `/tmp/office_smoke/`，
  `extractOfficeText` 分别抽出「第一季度报告 / 表格行」「工作表：销售 + 两行」「幻灯片 1/2」。
- 真机/桌面要点：把 `.md`、`.png`、`.docx` 从文件管理器拖到对话区 → 高亮 → 松手 → 输入卡
  出现芯片 → 发送后 XML 里 `<attachment kind="text"|"image">`；把 sandbox 里的文件再拖回
  来 → 不再产生 `attachments/` 副本。

**下一步 / 遗留**

- `home_page.dart` 里 `FileDropZone(child: Column(...))` 那段缩进是手工补的（比同级深两格），
  该文件本来就不是 `dart format` 干净状态，没有整体格式化。
- 未支持：`.pdf`、旧二进制 Office（需真解析器）、拖入文件夹的批量导入、把文件直接放进
  sandbox 让 agent 用 `read_file` 读（当前一律走内联，零工具依赖）。
- `desktop_drop` 在 Android 上也会注册拖拽监听（少见但可用）；桌面端多窗口/弹窗遮挡时的
  误投递风险由 `FileDropZone.enable` 预留，目前恒为 true。

## 2026-11-06 · 任务标注落盘（`<user><premark>`）

**拍板结论**（用户 P1–P7 全接收，**P4 后被推翻**）：P1 存整行 `【任务：标题】`；P2 旧档出站
回退派生、**不迁移不回写**；P3 写入即**冻结**（改名不追改历史）；P4 改为「**标注跟着归属走**」
—— 删消息 / 删任务项（`Session.removeTask` 连带删其全部消息）时 `<premark>` 随消息一起从
XML 消失，且出站层 `premarkOf` 再校验任务项存在，不存在就不发标注；P5 只 user 消息存；
P6 展示层不露出；P7 不动 `buildTranscript`（压缩不带标注）。

**做了什么**

- `TaskItem.premark`（新增 getter）= `anchorTitle == null ? null : '【任务：$anchorTitle】'`
  —— 标注文本的**唯一出处**（`anchorTitle` 保留给回退派生用）。
- `SessionMessage.premark`（新增 `String?`）：`toJson` / `fromJson` / `copyWith` 同步。
- `session_xml.dart`：`<user>` 里 **在 `<attachments>`/`<content>` 之前**写
  `<premark><![CDATA[…]]></premark>`，写前 `trim()`，空值**不写**（旧文件与普通会话字节不变）；
  读回用 `readText` + `trim()`，空串归 `null`。
- 写入点：`AgentEngine.run` 的两条 user（发送/`resend` 的正文、工具预算续判的合成消息）
  → `session.taskById(taskId)?.premark`；`SessionController.seedTaskMessage` → `task.premark`。
- 出站 `outbound_adapter.dart`：删掉 `taskTitles` 映射与 `anchorOf`，改为
  `premarkOf(premark, taskId)`：**先校验归属**（`taskId` 为空或任务项不存在 → 返回
  `null`，落盘的 premark 也一并失效），否则 `premark ?? task.premark`（后者是旧档
  回退，只读）；三条出口都改用它，输出仍是 `'$premark\n$text'` /
  首个 `ContentPart.text('$premark\n')`，**请求字节与旧版逐字相同**。正文为空
  （消息被清空）时不单独发一行标注。
- 展示层零改动（`message_bubble` / 编辑框 / 复制都只读 `content`）。
- **删除连带**：单条消息删除（`SessionOps.deleteMessage`）与删任务项
  （`Session.removeTask` → 连带删该任务全部消息）都是整个 `SessionMessage` 出列，
  `<premark>` 随消息一起从 XML 消失，无需额外清理；出站层的归属校验是第二道保险
  （兜手工改过 XML、`task_id` 悬空的存档）。

**发布**：已提交 `a06f5a1`、打标签 **`v0.7.14`** 并推送 `origin main`（含此前未推的 5 个提交）；
tag 推送会触发三个 build workflow + `publish-gitcode` 串行发布。
`flutter test test/app_version_test.dart` → 通过；`test/task_premark_test.dart` +
`task_session_test.dart` + `task_auto_run_test.dart` → 49/49 通过。
`test/zz_measure_tmp_test.dart`（早前量侧栏用的临时脚本）**未提交**，留在工作区未跟踪。

**改了什么文件**

- 改：`lib/models/session_message.dart`、`lib/models/task_item.dart`、
  `lib/data/xml/session_xml.dart`、`lib/agent/agent_engine.dart`、
  `lib/session/session_controller.dart`、`lib/llm/outbound_adapter.dart`、`FEATURES.md`（§7 任务锚那行改写）
- 新增：`test/task_premark_test.dart`（13 例：模型 getter、XML 往返/多行/`]]>`/不写空值、
  出站冻结/删任务项后不发标注/正文为空不发标注/旧档回退/多模态/普通会话、
  删除连带（删消息、删任务项 → XML 里 `<premark>` 一并消失）、`seedTaskMessage` 写入点）
- 索引：`.memory/ARCHITECTURE.md`（不变量 25）、`.memory/GOTCHAS.md`（§1 新增一条）、
  `.memory/MAP.yaml`（已用 `dart run tool/gen_memory_index.dart` 刷新）
- 现有测试**不用改**：`test/task_session_test.dart` 的出站断言仍全绿（回退派生让旧写法字节相同）。

**怎么验证**

```sh
flutter analyze lib test          # 已跑：No issues found
flutter test test/task_premark_test.dart test/task_session_test.dart test/task_auto_run_test.dart
dist/build_apk.sh -p
```

- 真机要点：进任务式会话发一条 → 看会话 XML 的 `<user>` 里有 `<premark>【任务：…】</premark>`，
  对话气泡里**看不到**那行；把任务改名，历史消息的标注不变；删掉一条 user 消息 / 删掉任务项
  → XML 里对应的 `<premark>` 也消失，且再次发送的请求里不再带该任务的标注。

**下一步 / 遗留**

- 可选（本轮按 P7 没做）：`buildTranscript`（会话压缩）不带标注，压缩后的摘要里丢失任务分段；
  `docs/` 里 `TASK_SESSION_AUTORUN_PLAN.md` 仍写着「出站临时拼锚」，属历史文档未同步。
- 若以后想让"改名 → 刷新该任务历史标注"，加一个 `SessionController` 的批量回写即可
  （会破坏 P3 的冻结语义，需用户明确要求）。

---

## 2026-11-06 · 任务式会话三项改进（任务项可选 / 完成即锁发送 / 自动执行）

**拍板结论**（用户确认）：D1 弹确认框选范围、D2 默认自动勾完成、D3 报错即停且**重跑从报错项开始**、
D4 已完成不参与自动执行、D5 执行时**停留在任务列表**（只显示进度 + token，不展示文本流）、
D6 按钮在列表头、D7 不做「从这一项开始」。
方案与拍板记录：`docs/TASK_SESSION_AUTORUN_PLAN.md`。

**做了什么**

- **任务项可选**：`session_wizard_page.dart` `_finish` 删掉「至少一个任务项」的拦截；
  会话模式 hint / `_TaskDraftSection` 说明改成「可以留空，进入会话后再加」。
  存储层零改动（`session_xml.dart` 对 `kind==task` 恒写 `<tasks>`，空列表可往返）。
- **完成即锁发送**：`input_area.dart` 新增 `sendLocked` / `lockedHint` —— `_canSend` 加锁、
  `_send()` 早退（桌面 Enter 走同一路径）、提示文案替换、发送键换锁图标。
  `home_page.dart` `SessionChatPanel` 用 `session.taskById(taskId)?.done` 算出 `taskDone`：
  传给 `InputArea`，并**隐藏状态条「继续生成」**（否则绕过锁）、`_maybeStartTask` 对已完成任务不再弹窗。
  `TaskChatHeader` 完成态副标题 = 「已完成：取消勾选『完成』后才能继续对话」+ 锁图标。
- **自动执行**：状态机在 `lib/session/session_controller.dart`（跨面板存活）：
  `runTasksAuto({taskIds, markDoneWhenFinished})` / `cancelAutoRun()` /
  `seedTaskMessage(task)`（面板「立即发送」与自动执行共用），getter
  `autoRunning / autoCurrentTaskId / autoTotal / autoDoneCount / autoSkipped / autoFailure /
  autoResumeTaskId / autoUsage`。`stop()` 在自动执行期间置取消标志（停止 = 停整条链）；
  `_turnStopped` 记录用户主动停止，避免误判成「跑完」。
  候选规则在 `Session.autoRunCandidates({includeReplied})`：排除 done，默认排除已有回复的。
- **列表 UI**（`task_session_view.dart`）：`TaskListView` 改收 `SessionController`（自己 listen，
  进度/token 才能实时刷新），头部 `自动执行 / 停止自动执行`（窄屏收成图标）、副标题
  `自动执行 2/5 · 本次已用 入 xx / 出 xx`、当前行 spinner +「自动执行中…」、空态给
  新增/导入按钮、执行期间禁用勾选与删除、结束 SnackBar 汇总（完成 N 项 / 已停止 N/M / 失败原因）。
  新增 `showAutoRunDialog` + `AutoRunOptions`（范围、自动勾完成、**「从上次中断的 X 开始」**）。
- 测试注入点：`SessionController.debugTaskTurn`（`@visibleForTesting`），让编排逻辑
  不联网即可验证。

**改了什么文件**

- 新增：`docs/TASK_SESSION_AUTORUN_PLAN.md`、`test/task_auto_run_test.dart`（8 例）
- 改：`lib/session/session_controller.dart`、`lib/ui/widgets/task_session_view.dart`、
  `lib/ui/widgets/input_area.dart`、`lib/ui/pages/home_page.dart`、
  `lib/ui/pages/session_wizard_page.dart`、`lib/models/session.dart`、`lib/models/task_item.dart`、
  `FEATURES.md`（§7 任务式会话三行改写）、`.memory/STATE.md`

**怎么验证**（本轮未跑，按用户要求不编译）

```sh
flutter analyze lib test
flutter test test/task_auto_run_test.dart test/task_session_flow_test.dart
dist/build_apk.sh -p
```

- 真机要点：①任务式会话不放任务也能创建 → 列表空态点「新增任务」；②勾选「完成」→
  发送键变锁、点不动、Enter 无效；取消勾选立刻恢复；③「自动执行」→ 确认框 →
  列表停留、副标题进度与 token 递增、跑完自动打勾；中途断开网络 → 停下并提示
  「第 k 项失败」，再点「自动执行」默认从该项开始。

**下一步 / 遗留**

- `test/task_session_flow_test.dart` 里 `TaskListView` 的 `running/runningTaskId` 参数已换成
  `controller`，该测试是通过 HomePage 间接构造的，应该不受影响；跑一次确认。
- 自动执行的汇总 SnackBar 只在任务列表可见时出现（用户切走会话就看不到）。
- 自动执行期间若用户打开某个任务对话，只看到该项自己的流（D5 决定不跟随、不显示文本流）。
- 未做：跨会话排队自动执行、按任务单独重跑（D7）。

---

## 2026-11-06 · 侧栏按钮布局重排 + Android 状态栏遮挡修复

**做了什么**

- **移除侧栏底行**：删掉 `_Sidebar._bottomRow`（品牌 + 审批/模板/更多那一条）与它上面的
  `Divider`，列表直接顶到底；`_Sidebar.build` 少一行。
- **审批 / 模板 挪到顶行「刷新」左侧**：`_HomePageState._sidebarToolbar` 现在只返回
  `[_approvalBadge(), _templatesButton(context)]`，在 `_brandRow` 里排在
  `...toolbarActions` 位置（刷新/新建/回家之前）。
- **「更多」挪到标题右侧、图标换成三横线**：新增 `_Sidebar.titleMenu` 字段，
  `_moreMenu` 由 `Icon(Icons.more_vert)` 改 `Icon(Icons.menu)`，并用
  `PopupMenuButton(child: SizedBox(28,28,Icon(size:19)))`（icon 版会套 48px 按钮，撑爆顶行）。
- **顶行尺寸收紧**：`_brandRow` 内边距改 `(8,12,2,8)`、徽标 26→22、所有图标按钮
  28×28 / iconSize 17（原来是 32/40 混用），标题包
  `Expanded(Row(Flexible(Text)…))` 兜底省略号 —— 288px 侧栏放 7 个按钮不溢出。
- **Android 状态栏遮挡**：`lib/app.dart` 的 `MaterialApp.builder` 原来只预留
  `padding.bottom`，现在同时预留 `padding.top`（`removeTop: top > 0`），
  edge-to-edge 下侧栏顶行/欢迎页不再被状态栏压住。

**改了什么文件**

- `lib/ui/pages/home_page.dart`（`_sidebarToolbar` / `_templatesButton` / `_moreMenu` /
  `_approvalBadge` / `_Sidebar.titleMenu` / `_brandRow` / 删 `_bottomRow` / 两处
  `_Sidebar` 调用点补 `titleMenu:`）
- `lib/app.dart`（builder 补 top inset）
- `FEATURES.md`（§7.1 笔记左栏顶行描述）、`.memory/GOTCHAS.md`（侧栏顶行 288px 挤爆一条改写）、
  `.memory/ARCHITECTURE.md`（不变量 24：系统栏内边距只在 `XChatApp.builder` 预留）

**怎么验证**

```sh
flutter analyze lib/ui/pages/home_page.dart lib/app.dart   # 已跑：No issues found
dist/build_apk.sh -p                                      # 真机看：状态栏不再压住顶行
```

- 真机要点：侧栏只剩一行按钮；标题右侧是三横线「更多」；审批/模板在刷新左侧；
  列表底部不再有品牌行；状态栏（时间/电量）下面不再压着「XChat」标题。

### 2026-11-06 补丁（同日）：顶行图标调开 + 三横线移到标题左侧

- `_brandRow` 重排：徽标 → `?titleMenu`（☰ 三横线）→ 标题（`Expanded` 左对齐、省略号）
  → 右侧动作组；动作之间用 `_brandRowGap = 6` 的 `SizedBox` 隔开（原先 0 间距，
  所以看着挤）。审批/模板也从 30×30 收到 28×28，与刷新/新建/回家一致。
- **顶行放不下第 7 个按钮**：原「📂 打开外部 Markdown」菜单从顶行移除，整体并入
  `_moreMenu`（三横线菜单）末尾 —— 打开 md 文件 / 打开文件夹 / 输入文件路径 /
  输入文件夹路径 /（已开目录时）重新扫描·关闭目录。`_Sidebar.onExternalMenu`、
  `externalRootOpen` 两个字段随之删除（改由 `_moreMenu` 里 `_externalMenuActions`
  + `context.read<AppState>().externalRoot` 处理）。
- `flutter analyze lib/ui/pages/home_page.dart` → No issues found。

**下一步 / 遗留**

- 顶行按钮已到密度下限（28×28 + 6px 间距）—— 再加按钮只能继续往「更多」里收。
- 「打开 md 文件 / 文件夹」现在要两步（更多 → 菜单项）；若嫌深，可考虑只在笔记 Tab
  把「更多」菜单的第一组换成外部区。
- `docs/NOTES_AI_DESIGN.md` / `docs/NOTES_IMPL_PLAN.md` 里仍写着「底行工具条」，
  属历史设计文档，未同步。

---

## 2026-11-06 · 新增 `dist/bump_version.sh`（升版本一条命令）

- 两处版本号一次改：`pubspec.yaml` 的 `version:` + `lib/core/app_version.dart` 的
  `kAppVersion` / `kAppBuildNumber`，写回后自校验（不一致直接 exit 2）。
- 参数：`-s` 显示当前版号（两点不一致时打 warning）；无升版参数或只有 `-c` = 修订号 +1；
  `-z n` 修订号 +n；`-y n` 次版本号 +n；`-x` 主版本号 +1；`-b n` 构建号 +n；可组合；
  `-c` 跳过确认，无 `-c` 且非 tty → exit 2。
- 已在 `/tmp` 副本里跑过全参数组合（含无 `+build` 的旧格式、掉队检测、非法参数），
  `bash -n` 通过；**未在本仓库真跑**（`./dist/bump_version.sh -s` 只读，已跑 → 0.7.7+1）。
- `VERSIONING.md` 增补用法段。
- 以后发版：`dist/bump_version.sh -c [-z/-y/-x/-b …]` → `flutter test test/app_version_test.dart`
  → `dist/build_apk.sh -p`。

---

## 2026-11-06 · 实现 L1+L2+L4：Android 转后台不再掐断 LLM 流（保活 + 可续 + 提示）

**诊断结论**（本轮前半段只分析，未改代码）：转后台被系统冻结/LMK 回收/Doze 断网 →
进程内 SSE 连接（`IoHttpTransport`）直接死；`_sendWithRetry` 只在首字节前重试，
中途断必然抛到 `AgentEngine` 的 catch；半截内容只活在内存 → 看起来"回答消失"。
另有代码级放大器：`Stream.timeout` 的 120s 看门狗在冻结期间不走，解冻瞬间误报 stalled。

**L1（可续 + 看门狗）**

- 新增 `lib/core/app_activity.dart`：`AppActivity`（`ChangeNotifier` +
  `WidgetsBindingObserver` + 实现 `llm.ActivityClock`），记录后台区间，
  提供 `activeSince` / `wasBackgroundedSince` / `backgroundSince`；
  `main.dart` 里 `AppActivity.instance.attach()`。`inactive` 不算后台（通知栏/弹窗）。
- `packages/llm_api`：新增 `src/transport/activity_clock.dart`
  （`ActivityClock` / `AlwaysActiveClock`，已在 `llm_api.dart` 导出）；
  `IoHttpTransport` 新增 `clock` 参数，`_withIdleWatchdog` 由 `source.timeout(...)`
  改为自制定时器 + `clock.activeSince(lastActivity)` 计费 —— **后台时间不计入空闲预算**，
  不再回前台误报 `stream stalled`。`lib/llm/llm_factory.dart` 传
  `IoHttpTransport(clock: AppActivity.instance)` + `ownsTransport: true`。
- `SessionMessage.incomplete`（默认 false）：`lib/data/xml/session_xml.dart` 只在为真时写
  `incomplete="true"`（旧文件字节不变、旧读者忽略）。
- `AgentEngine.run`：`inflight` 聚合器提到循环外；异常路径把已生成内容
  （有正文才留，**丢弃半截 tool_calls** 以守住工具协议）写成 incomplete assistant 消息、
  落盘、`yield AgentAssistantCompleted`；`_describeFailure` 把失败翻成人话
  （后台约 N 分钟 / stalled / 其他），不再裸抛 `TransportException`。

**L2（前台服务保活）**

- 新增 `android/app/src/main/kotlin/com/yimo/xchat/TurnKeepAliveService.kt`
  （低优先级常驻通知「正在生成回答…」，API 34+ 用
  `ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC`）。
- `MainActivity.kt`：`MethodChannel('xchat/keep_alive')` 的 `start`/`stop`；
  启动包 try/catch（Android 12+ 后台启动 FGS 会抛
  `ForegroundServiceStartNotAllowedException`，只损失保活）。
- `AndroidManifest.xml`：`FOREGROUND_SERVICE` / `FOREGROUND_SERVICE_DATA_SYNC` /
  `POST_NOTIFICATIONS` + `<service … foregroundServiceType="dataSync">`。
- Dart 侧 `lib/core/keep_alive.dart`：引用计数的 `begin()/end()`，非 Android/iOS
  或没有 channel 时静默 no-op；`AgentEngine.run` 里 begin，`finally` 里
  `unawaited(KeepAlive.end())`。

**L4（提示）**

- `home_page.dart` `_StatusBar` 加「继续生成」按钮（`controller.error != null &&
  !isRunning` → `_controller.resend(taskId:)`：replay 历史里已含半截回答 = 接着写）。
- `_LiveStream` 在 `AppActivity.isActive == false` 时显示
  「应用在后台：系统可能中断本次生成…」。
- `message_bubble.dart`：`message.incomplete` 时在正文前挂一行
  「回答被中断，仅保留已生成部分（可点状态条「继续生成」）」。

**改了什么文件**

- 新增：`lib/core/app_activity.dart`、`lib/core/keep_alive.dart`、
  `packages/llm_api/lib/src/transport/activity_clock.dart`、
  `android/app/src/main/kotlin/com/yimo/xchat/TurnKeepAliveService.kt`
- 改：`lib/agent/agent_engine.dart`、`lib/models/session_message.dart`、
  `lib/data/xml/session_xml.dart`、`lib/llm/llm_factory.dart`、`lib/main.dart`、
  `lib/ui/pages/home_page.dart`、`lib/ui/widgets/message_bubble.dart`、
  `packages/llm_api/lib/src/transport/io_transport.dart`、
  `packages/llm_api/lib/llm_api.dart`、`android/.../MainActivity.kt`、
  `android/app/src/main/AndroidManifest.xml`、`FEATURES.md`（§7 两行 + §10 Android 行）、
  `.memory/ARCHITECTURE.md`（不变量 23）、`.memory/GOTCHAS.md`（§28）、
  `packages/llm_api/lib/src/providers/presets.dart`（删掉既有的 unused import）
- 已提交的另一次 commit（本轮开头）：`16ab336 fix(android): API Key 粘贴失败的真因…`

**怎么验证**

```sh
flutter analyze lib packages/llm_api/lib test   # 已跑：No issues found
dist/build_apk.sh -p                            # 真机验收需重新出包（改了 Kotlin + Manifest）
```

- 真机要点：发一条长回答 → 立刻切后台 → 通知栏出现「正在生成回答…」→ 回前台，
  回答应已完整（或半截 + 「已中断」+ 状态条「继续生成」）；
  `adb logcat | grep XChatKeepAlive` 可看保活启动是否被系统拒绝。
- **未跑 `flutter build` / `flutter test`**（按用户要求不编译）。

**下一步 / 遗留**

- iOS 侧没有对等实现（`KeepAlive` 在 iOS 上是 no-op；要支持需 `beginBackgroundTask`）。
- 除 `AgentEngine` 外的 LLM 调用（笔记助手 / 会话压缩 / 自动命名 / 提示词助手）
  **没有**挂 `KeepAlive`，因为都是一次性短请求；如需后台跑完要各自 begin/end。
- `incomplete` 消息目前只是"可继续"；没有"自动跳过一次工具轮"之类的收敛逻辑。
- L3（按块续传、丢弃重复前缀）按上一轮结论**未做**。
- Android 15 起 `dataSync` 类型有每 24h 总时长上限，超长生成会被系统停 FGS；
  由于 `KeepAlive` 是引用计数、只在 turn 期间存在，正常使用碰不到。

---

> **每次会话结束前必须更新本文件。** 这是新会话唯一的"上次到哪了"来源。
> 格式保持：做了什么 / 改了什么文件 / 怎么验证 / 下一步 / 遗留问题。

## 2026-11-05 · 定位并收尾：系统未给 XChat「读取剪贴板」权限（用户已开启，粘贴恢复正常）

**真因**：用户在系统里查到 **XChat 的「读取剪贴板」权限被禁用**；开启后 Base URL 与 API Key
**长按粘贴都正常**。与 Flutter 版本、`obscureText`、`autocorrect`、按钮实现、容器全部无关。

**收尾改动**（`lib/ui/pages/providers_page.dart`）

- 删掉上一轮为验证而加的 `_openPasteDialog()`（明文粘贴对话框中转），保留
  `_pasteApiKey()` + `_insertIntoApiKey()`；API Key 右侧按钮回到「从剪贴板粘贴」直接读剪贴板。
- `_pasteApiKey()` 失败提示改为指向真因：「系统没给 XChat『读取剪贴板』权限，请到系统设置里开启」，
  不再写「剪贴板为空」误导排查；读之前不抢焦点则保留（无害），读失败后仍 `requestFocus`。
- 字段本体维持与 novelwriter 同形：`TextField(controller, focusNode, obscureText: true,
  InputDecoration(labelText, suffixIcon: 粘贴按钮))`。
- 机制结论写进 `.memory/GOTCHAS.md` §27（两条粘贴路径不同、症状、判定法）。

**验证**：`flutter analyze lib test` → No issues found（已跑）。真机已由用户确认可粘贴。

**下一步 / 遗留**

- 若要在无障碍层面兜住"权限被关"的场景，可考虑首次粘贴失败时给一次性引导弹窗
  （打开系统应用权限页 `permission_handler` 的 `openAppSettings()`），本轮未做。
- 记住：以后遇到「所有输入框都贴不进」先查系统逐应用剪贴板权限（GOTCHAS §27）。


---

## 2026-11-05 · 真机测试 A/B：xchat 全应用都无法粘贴，novelwriter 可以

**测试结果（用户实测）**

- A：xchat「服务编辑」页 **Base URL（普通明文框）** 长按 → Paste → **也贴不进去**。
- B：novelwriter「编辑提供商」的 **API Key（密码框）** 长按 → 菜单里的 Paste → **能贴**。

**结论**

- 与字段类型、`obscureText`、`autocorrect`、按钮实现、容器（Scaffold/ListView vs AlertDialog）
  **全部无关**：普通框同样失败。之前的"参数对齐"方向作废。
- 差异在**应用级**：xchat 这个包读 `Clipboard.getData` 拿到的是空；novelwriter 读得到。
  同一台机、同一份 Flutter 3.47.7、同为 `adjustResize`。
- 只剩两个候选：①系统/ROM 逐应用拒绝 xchat 读剪贴板（xchat 多了
  `MANAGE_EXTERNAL_STORAGE`、`taskAffinity=""`、`launchMode="singleTop"`）；
  ②xchat 里某处把剪贴板写空了（现有 `Clipboard.setData` 全是用户主动复制，尚未发现自动触发）。

**待做的决定性判定**（不改代码）

1. 在别的 App 复制一段文字 → xchat 长按 Paste（失败）→ **不再复制** → 切到 novelwriter 长按 Paste：
   仍有内容 = ①（xchat 被拒读）；已空 = ②（xchat 清空了剪贴板）。
2. 测上一轮新增的「粘贴 API Key」明文对话框（走 IME 的 `commitText`，不依赖应用读剪贴板）——
   若那里能贴，说明应用内已有可用通道，可按此收敛。


**现象（关键）**：API Key 框长按 → 菜单里点「Paste」→ **也没有文本进框**；而 novelwriter 同款
`obscureText: true` 输入框能正常粘贴。

**结论**

- Flutter 自绘的选择工具栏「Paste」= `EditableTextState.pasteText` → `Clipboard.getData`；
  拿回空文本时它会**静默 replace 成空**，所以「点了没反应」。
- 即：**本机对 xchat 的应用级剪贴板读取整体失效**（不是按钮问题、不是密码框参数问题）。
  键盘/输入法自己的粘贴走 `InputConnection.commitText`，不经过这条限制，novelwriter 也是这样成功。
- 因此继续在 `Clipboard.getData` 上打补丁无意义。

**改了什么**（`lib/ui/pages/providers_page.dart`）

- 新增 `_openPasteDialog()`：弹出「粘贴 API Key」对话框，里面是一个**明文普通 TextField**
  （`autofocus`、3–5 行、无密码语义 → 输入法剪贴板/粘贴全可用）。用户在此粘贴 → 点「填入」
  → 经 `_insertIntoApiKey()` 写入被遮挡的 API Key 框。对话框另有「读取剪贴板」按钮保留原
  `Clipboard.getData` 路径做对照、「取消」。
- 抽出 `_insertIntoApiKey(String)`（按光标/选区插入），`_pasteApiKey()` 也复用它。
- API Key 的 suffixIcon 按钮改为打开该对话框（tooltip「粘贴 API Key（先粘到明文框）」）。

**怎么验证**：`flutter analyze lib test` → No issues found（已跑）。真机需重打包：点按钮 →
在明文框长按粘贴（或用输入法剪贴板）→ 填入 → 保存 → 测试连接。

**下一步 / 遗留**

- 若明文框里也贴不进去，说明连 IME 路径都被拦（只可能出现在极严格 ROM），那时只剩
  「从文件导入 / 手输」。
- 该 ROM 的剪贴板权限可以单独在系统设置里给 xchat 放开（novelwriter 能用说明系统本身允许）。

---

## 2026-11-05 · 真机二次回归：长按「Paste」也贴不进去 → 应用级问题，改为明文中转


---

## 2026-11-05 · 真机回归：应用内粘贴按钮报「剪贴板为空」→ 关键认知更正

**现象**：真机点 API Key 的「粘贴」按钮，提示「剪贴板为空」；而 novelwriter 的
`obscureText: true` 输入框**系统长按粘贴正常**。

**结论（推翻了上一轮的判断）**

- 「系统粘贴」与「应用内 `Clipboard.getData`」**不是同一条通道**：键盘/IME 的「粘贴」是
  IME 通过 **InputConnection.commitText** 把文本提交给 Flutter；只有 Flutter 自绘工具栏的
  `EditableTextState.pasteText` 才走 `Clipboard.getData`。
- 本机拿到的是**非 null 的 `ClipboardData` 但 `text` 为空**（所以命中「剪贴板为空」那支，
  而不是 `data == null` 那支）→ 平台层主动抹空：典型是无窗口焦点 / ROM 隐私开关 /
  应用级剪贴板读取被拒。**在这种设备上自造粘贴按钮救不活**。

**改了什么**（`lib/ui/pages/providers_page.dart` `_pasteApiKey`）

- **先读剪贴板、后 `requestFocus()`**（软键盘弹出后 IME 窗口可能抢焦点，读就变空）；
- 失败重试 2 轮（间隔 120ms），成功后 `mounted` 检查再落值；
- 失败提示按原因分三种：通道异常 / `data == null` / **有 data 但文本为空**，并且都指向
  「请长按输入框用键盘上的『粘贴』」（系统通道不受此限制）；
- `docs/API_KEY_FIELD_ALIGN_PLAN.md` §9 顶部加了更正块。

**怎么验证**：`flutter analyze lib test` → No issues found（本轮已跑）。真机需重打包复测。

**下一步 / 遗留**

- 若复测仍为空 → 该 ROM 就是不给应用读剪贴板，建议**去掉自造粘贴按钮**（回到完全对齐
  novelwriter，只靠系统长按粘贴），或把按钮降级为纯提示。
---

## 2026-11-05 · 实现：API Key 输入框（取消眼睛、保留粘贴、其余对齐 novelwriter）

**做了什么**（按用户拍板；`docs/API_KEY_FIELD_ALIGN_PLAN.md` §7–§10 已同步）

- `lib/ui/pages/providers_page.dart` `_ProviderEditorPageState`：
  - 删 `bool _obscureApiKey`；字段恒 `obscureText: true`。
  - 删 `autocorrect: false` / `enableSuggestions: true` / `keyboardType: TextInputType.text`
    三个覆盖（与 novelwriter 的 `TextField(controller, obscureText: true)` 对齐）。
  - 删「眼睛」按钮；`suffixIcon` 只剩「从剪贴板粘贴」，收紧为
    `visualDensity: compact / padding: zero / 40×40`（原两个 48px 挤压输入区与长按命中区）。
  - 新增 `FocusNode _apiKeyFocus`（`dispose` 释放），挂 `focusNode`；`_pasteApiKey()`
    先 `requestFocus()` 再读剪贴板（Android 按窗口焦点判读取权限）。
  - `_pasteApiKey()` 拆三段判定：非 `resumed` / `data == null`（系统或 ROM 限制，
    提示改用系统长按粘贴）/ `trim` 后为空 / 成功回「已从剪贴板粘贴 N 个字符」；
    平台通道异常也 try/catch 报出。不再一律说「剪贴板为空」。
- 未动 `ProviderConfig.apiKey`、`llm_factory`、`packages/llm_api`、存储与导入导出。

**怎么验证**（本轮未跑，按用户要求不编译不测试）

```sh
flutter analyze lib            # 预期 No issues（重点看 unused/deprecated）
flutter test                   # 预期全绿（该字段无现有断言）
dist/build_apk.sh -p           # 出正式包，真机验收
```

- 真机要点：点「粘贴」→ 出现「已从剪贴板粘贴 N 个字符」且框内变化 → 保存 → 测试连接通过；
  若提示「无法读取剪贴板」则按文档 §9 判定矩阵查焦点/ROM。

**下一步 / 遗留**

- 无「看明文」入口了（按拍板）；需要核对 key 时只能靠「测试连接」。
- 若某些 ROM 连前台读取都拒，唯一通道是系统长按粘贴（本项目实测 novelwriter 主流程可用）。

---

## 2026-11-05 · 规划（未改代码）：API Key 输入框对齐 novelwriter

- 对照结论：novelwriter（同一份 Flutter 3.47.7、同 `adjustResize`）的 API Key 只是
  `TextField(controller, obscureText: true)`，**无**粘贴按钮/明文切换，系统粘贴可用 →
  再次排除 SDK 版本；xchat 多出的 `autocorrect: false` / `suffixIcon` 双 IconButton /
  `_pasteApiKey()`（`Clipboard.getData`）才是差异点。
- 计划落盘：**`docs/API_KEY_FIELD_ALIGN_PLAN.md`**（P0 严格对齐：删 `_obscureApiKey`、
  `_pasteApiKey`、`services.dart` 导入、`autocorrect/enableSuggestions/keyboardType`
  覆盖，只留 `controller + obscureText: true`；P1 排查遮挡/IME；P2-B 可选「眼睛按钮 +
  强制重挂 IME」，不再用应用内 Clipboard）。
- **用户已拍板：保留「粘贴」和「眼睛」两个按钮 → 走 P2-B**（文档 §7–§10）。结论：
  `Clipboard.getData` 与框架系统粘贴是**同一条通道**，能力相同——按钮只多出"跳过 IME
  是否展示粘贴菜单"和"跳过 `_allowPaste` 的 selection 有效性要求"两点；读不到只有四种
  情形（无窗口焦点 / ROM 隐私开关 / 来源标 sensitive / 非纯文本）。改动要点：给字段加
  `FocusNode` 并在读前 `requestFocus`、把「剪贴板为空」拆成三段判定（null / 空 / 成功带字符数）、
  眼睛切换走 `unfocus → endOfFrame → requestFocus` 强制 IME 重挂、IconButton 收紧到 36×36、
  删 `autocorrect:false` 等噪音参数。
- 待用户拍板 §7 三条（文案 / 是否接受失去看明文与一键粘贴 / 是否直接走 P2-B）。
- 未改任何 `lib/` 代码，未跑 analyze/test。

---

## 2026-11-05 · 诊断（未改代码）：Android 上 API Key 密码框无法复制/粘贴

- 结论：**不是 Flutter 3.47.7 的回归**。①`obscureText` 下复制/剪切被框架禁用是
  2021 年起的既定设计（`EditableTextState.copyEnabled/cutEnabled` 恒含 `!obscureText`，
  可写遮挡字段默认 `ToolbarOptions(selectAll, paste)`）；②键盘层剪贴板消失是 Android
  IME 对 `VARIATION_PASSWORD` 输入类型的行为；③"显示密码"就地切换无效的根因是
  `EditableText.didUpdateWidget` 对 obscureText 变化**只 `updateConfig()`（且仅在已有输入
  连接时）**，Android IME 需重新 attach 才刷新——须失焦再点回；④应用内
  `ProvidersPage._pasteApiKey` 走 `Clipboard.getData`，失效与密码框无关，看焦点/ROM
  剪贴板限制或空剪贴板提示吞掉原因。详见本轮对话；用户要求**只回答不实现**。
- 未改任何 `lib/` 代码，未跑 analyze/test。

---

## 2026-11-04 · release: v0.7.6（GitCode 发布流水线重构）

- 版本号 `0.7.5+1` → **`0.7.6+1`**（`pubspec.yaml` 与 `lib/core/app_version.dart` 同步）。
- 一次性提交本轮全部改动（脚本重试/核验 + 串行 publish workflow + workflow 收紧
  + `.memory/` 索引），提交信息 `release: v0.7.6 — …`，**已打标签 `v0.7.6` 并推送
  `origin main` + tag**（GitCode 侧由 `sync-gitcode` 自动镜像）。
- 未跑 `flutter analyze` / `flutter test`（按用户要求）。
- 发版后待核对：三个 build 全绿 → `publish-gitcode` 最后一次运行传齐 6 个文件。

---

## 2026-11-04 · Release 流水线：构建并行 / GitHub 并行 / **GitCode 串行**

**做了什么**（按用户定的理想效果）

- 新增 **`.github/workflows/publish-gitcode.yml`**：GitCode Release 的**唯一**发布者。
  - 触发：`workflow_run`（三个 build workflow `completed`）+ `workflow_dispatch`（可选
    `tag` 输入，留空用当前分支名）。
  - 串行：**workflow 级** `concurrency.group = gitcode-release-<tag>`
    （`cancel-in-progress: false`）。等待位只有 1 个、后到顶掉先到这个特性本设计里
    无害——每次运行都补齐"当时已就绪"的全部产物，最后一个 build 触发的那次必然齐。
  - 收集产物：对 `build-android-apk.yml` / `build-linux-deb.yml` / `build-windows.yml`
    各取 `headBranch == TAG` 的最近一次成功 run（**不用 `--branch` 过滤**，tag 触发的
    run 查不到），`gh run download -D _dl` 后 `find _dl -mindepth 2 -type f -exec mv`
    展平到 `out/`（**不能解到 `dist/`**，那是构建脚本目录）。
  - 发布：`bash dist/gitcode_release.sh out/*`，外面仍套 3 轮整脚本重跑。
  - 条件：`workflow_dispatch`，或（`conclusion == success` 且 `headBranch` 以 `v` 开头）。
- 三个 `build-*.yml`：GitCode 那步改名 `Attach to GitCode release (manual only)`，
  `if` 收紧为 `github.event_name == 'workflow_dispatch' && inputs.gitcode_tag != ''`
  —— tag 推送的发布全部交给 publish workflow；**GitHub Release 上传保持各 build 并行**，
  构建本身仍是三路并行（未动）。
- `.memory/GOTCHAS.md` 新增 §25（脚本重试）与 §26（流水线拓扑 / workflow_run 的坑）。

**改了什么文件**

- 新增：`.github/workflows/publish-gitcode.yml`
- 改：`.github/workflows/build-android-apk.yml`、`build-linux-deb.yml`、`build-windows.yml`
  （GitCode step 的 name / if）、`.memory/GOTCHAS.md`、`.memory/STATE.md`（本节）

**怎么验证**（本轮已实际执行）

- YAML 粗检：四个文件无 TAB、缩进无异常（`>-` 折叠块与 `run: |` 内的续行除外）。
- 抽取 publish workflow 的三段 `run:` 块跑 `bash -n` → 全部 OK。
- 用假目录模拟 artifact 结构（`_dl/<artifact名>/<文件>`）验证展平命令
  → 4 个文件正确落到 `out/`。
- 临时目录已删除；**未跑** `flutter analyze` / `flutter test`；**未在真实 CI 上跑过**。

**下一步 / 遗留**

- ⚠️ `workflow_run` **只认默认分支（main）上的 workflow 定义**：必须把这两个 commit
  合到 main 之后才生效；此后打 tag 才会走到串行发布。
- 手动单平台发布仍走 build workflow 里那个 manual step（单路，不涉及串行）。
- 首次真实发版后建议核对一次：三个 build 都完成后，publish 的**最后**一次运行是否
  传齐 6 个文件（中途被 concurrency 顶掉的运行属正常）。

---

## 2026-11-04 · GitCode Release 上传加「重试 + 核验」+ workflow 整脚本重跑

**做了什么**（按上一轮的设计；未改 release 的串行收口，那步留待后续）

- `dist/gitcode_release.sh` 重构（用法与 env 完全兼容，三个 workflow 不用改就能吃到收益）：
  - 新增 `refresh_release()`：每次上传/核验前先 GET `releases/tags/:tag` 覆盖
    `RELEASE_JSON`（原实现用脚本开头那份快照判「已存在」，重试时是陈旧的）。
  - 拆 `upload_asset` → `upload_once`（取新签名 `upload_url` + PUT，记录
    `LAST_CODE` / `LAST_ERR`）+ `upload_with_retry`（默认 4 轮，退避 2s/5s/10s；
    **每轮重新取 `upload_url`**，因为预签名地址短时效）。
  - 2xx 后再 `refresh_release` **核验** `.assets[].name` 是否真的出现，避免
    「curl 退出码 0 但没落地」（OBS 回调超时的典型形态）。
  - `is_retryable()`：401（token 无效）/ 404（路径打错）直接放弃，其余（含 5xx、
    408、429、403、400、网络错误）都重试。
  - 失败**不再中断**：`FAILED` 数组收集 + 结尾汇总，有失败则 `exit 1`；文件缺失也只记
    一条不再立即退出。去掉 `curl -f`，改为显式看 `http_code`；加
    `--connect-timeout`（默认 15s）与 `--max-time`（默认 1800s，可用
    `UPLOAD_TIMEOUT` 覆盖），不再无限等。
  - 新增 env：`UPLOAD_RETRIES`(4) / `UPLOAD_TIMEOUT`(1800) / `UPLOAD_CONNECT_TIMEOUT`(15)。
- 三个 workflow 的 `Attach to GitCode release` step 由单行 `bash …` 改成
  **整脚本重跑 3 轮**（失败之间 `sleep 30`，最后一轮不再 sleep），兜住进程内重试
  救不回来的抖动（release 创建竞态、token 瞬时失效）；依靠脚本幂等保证不重复上传。
- `.memory/GOTCHAS.md` 新增 §25（upload_url TTL / 快照不可判存在 / 退出码≠落地 /
  `set -e` 中断 / 跨 workflow `concurrency` 会丢产物）。

**改了什么文件**

- 改：`dist/gitcode_release.sh`（重构）、`.github/workflows/build-android-apk.yml`、
  `.github/workflows/build-linux-deb.yml`、`.github/workflows/build-windows.yml`、
  `.memory/GOTCHAS.md`、`.memory/STATE.md`（本节）

**怎么验证**（本轮已实际执行）

- `bash -n dist/gitcode_release.sh` → 语法通过。
- 用本地假 API（`http.server` 模拟 404→创建、`upload_url`、PUT 前 N 次回 502）
  跑了三个场景，**均符合预期**：
  1. 每个文件第 1 次 PUT 502 → 第 2 轮换新 URL 上传成功，`EXIT=0`；
  2. 同一服务重跑 → 「release 已存在 / 附件已存在，跳过」，`EXIT=0`（幂等）；
  3. PUT 永久 502、`UPLOAD_RETRIES=2` → 两个文件各试 2 轮、**互相不中断**，
     结尾汇总「失败 2 个」+ `EXIT=1`。
- 临时测试目录 `.tmp_test/` 已删除，工作区无残留。
- **未跑** `flutter analyze` / `flutter test`（本轮不涉及 Dart 代码）。

**下一步 / 遗留**

- 若还要「严格串行」：把三个 build 收进一个 workflow + 单一 `needs` 收口的
  publish job（一次下载全部 artifact → 一次 GitHub Release → 一次 GitCode Release），
  详见上轮讨论；本轮**未做**。
- 三个 workflow 仍是**并发**各自建 Release / 上传（脚本层重试已能兜住抖动）。

---

## 2026-11-04 · release: v0.7.5（一次性提交 M4 + 外部 md 全部改动）

- 把本轮全部未提交改动（M4 移动端/打磨、外部 md 文件 E0–E3、`-p` 打包开关、
  版本号 0.7.5、记忆索引刷新）**一次性 commit**；按用户要求
  **不打标签、不推送/不同步、未跑 analyze/test**。
- 未改代码内容，仅提交。下一步：需要时打 `v0.7.5` 标签并推送（会连带触发三条
  build workflow + `sync-gitcode`）。

---

## 2026-11-04 · release: v0.7.5（版本号）

- `pubspec.yaml` `0.7.0+1` → **`0.7.5+1`**；`lib/core/app_version.dart`
  `kAppVersion` → `'0.7.5'`（两处必须同值，`test/app_version_test.dart` 会校验）。
- 版本号变更后 `flutter test test/app_version_test.dart` → 1/1 通过。
- **未跑打包**（按需再执行 `dist/build_apk.sh -p` / `dist/build_deb.sh -p`）。

---

## 2026-11-04 · 外部 md 文件（已实现 E0–E3）：打开文件 / 打开目录并列在笔记侧栏

**做了什么**（按 `docs/EXTERNAL_MD_DESIGN.md`；用户「全部接收」= D1–D7 全按默认取值）

- 新增 `lib/models/external_doc.dart`：`ExternalMdEntry`（侧栏项，不读正文）/
  `ExternalMdScan`（root + files + truncated + error）/ `ExternalDoc`（已打开的正文，
  带 `readOnly / loadedMtime / crlf / bom / writable / loadError`）。**不复用 `Note`**。
- 新增 `lib/data/external_doc_repository.dart`：
  - `scanDirectory`：递归 ≤3 层、≤800 个、跳过 `.` 开头与符号链接、只 `stat`；
    `notesDir` 给的目录内的文件标 `isInternalNote`；
  - `read`：UTF-8 容错、**BOM 按字节判断**（`utf8.decode` 会吃掉 BOM）、CRLF 规范成 LF、
    >4 MiB / 含 NUL 直接 `loadError`、缓存目录内的「临时副本」置 `writable=false`；
  - `write`：逐字写回（无 front-matter），行尾与 BOM 还原，走原子写，写后回填 mtime。
- 新增 `lib/data/atomic_file.dart`：`writeAtomic` 从 `NoteRepository._writeAtomic` 迁出共用。
- `lib/state/app_state.dart`：`externalDocRepository` + `externalRoot / externalScan /
  externalFile` + `loadExternalState / openExternalRoot / refreshExternalRoot /
  closeExternalRoot / openExternalFile / closeExternalFile / readExternalDoc /
  saveExternalDoc / externalDocModifiedAt / externalDocExists / internalNoteIdForPath`；
  路径持久化 `SharedPreferences: notes_external_root / notes_external_file`。
- `lib/ui/widgets/note_list.dart`：**列表最上方**新增「外部文件」区（可折叠）：
  目录头行（名称 + N 个 md + 刷新 + 关闭）、逐条文件（相对目录作副标题）、
  「单独打开」行、未开目录时的两行入口；搜索框同时过滤内外。
  **空态改成列表内软提示 `_emptyHint`**（否则空态卡片会把外部区吃掉）。
- `lib/ui/pages/home_page.dart`：`_selectedExternalPath`（与 `_selectedNoteId` 互斥）、
  `_openExternal`（落在 `notes/` 内则转内部笔记）、文件/目录选择器 + 手动输入路径、
  顶行「📂 打开 ▾」菜单（`PopupMenuButton(child:)`）、`↻` 刷新兼扫外部目录、
  `_MobileNotePage` 支持 `externalPath`。
- `lib/ui/pages/notes_panel.dart`（重写）：`externalPath` 分支 —— 只读态（纯预览、
  无档位控件、`只读` 徽标、状态条路径可点复制、外部专属菜单）、「开启编辑」确认弹窗
  （每文件每会话一次）、关闭编辑＝先保存、800ms 自动保存写回原文件、mtime 冲突弹窗、
  文件消失时「另存为笔记」、读失败视图（文件过大/非文本 → 用外部编辑器打开）、
  AI「应用」在只读态被拦下。
- `lib/ui/widgets/note_editor.dart`：新增 `readOnly`（只渲染预览，不建 TextField、不渲染工具栏）。

**改了什么文件**

- 新增：`lib/models/external_doc.dart`、`lib/data/atomic_file.dart`、
  `lib/data/external_doc_repository.dart`、`test/external_doc_test.dart`（19 例）、
  `test/external_doc_ui_test.dart`（8 例）、`docs/EXTERNAL_MD_DESIGN.md`
- 改：`lib/data/note_repository.dart`、`lib/state/app_state.dart`、
  `lib/ui/pages/home_page.dart`、`lib/ui/pages/notes_panel.dart`、
  `lib/ui/widgets/note_list.dart`、`lib/ui/widgets/note_editor.dart`、
  `FEATURES.md`（§7.1 三行）、`.memory/ARCHITECTURE.md`（不变量 22）、
  `.memory/GOTCHAS.md`（§24）、`.memory/STATE.md`（本节）
- `.memory/MAP.yaml` 已用生成器刷新。

**怎么验证**（本轮已实际执行，全绿）

```sh
flutter analyze lib test        # → No issues found
flutter test test/external_doc_test.dart     # → 19/19
flutter test test/external_doc_ui_test.dart  # → 8/8
flutter test                    # → 425 passed, 1 skipped, 0 failed
dart run tool/gen_memory_index.dart --check  # → OK
```

- 期间修掉 3 个自身问题：①`utf8.decode` 吃掉 BOM（改按字节判断）；
  ②侧栏品牌行加第 4 个按钮后 `RenderFlex overflowed by 29px`
  （`PopupMenuButton(child: 30×30)` + 刷新/首页按钮收紧到 32×32）；
  ③笔记列表空态整列替换会把外部区入口吃掉（改列表内软提示）。

**下一步 / 遗留**

- Android 上目录选择走 SAF 失败 → 用顶行菜单的「输入文件夹路径…」兜底（已在菜单里）；
  真正接 SAF 树 URI 需要额外依赖，未做。
- 外部文件没有「另存为笔记」常驻入口（只在文件消失时兜底，按 D7 默认）；
  也没有 `Ctrl+O`（按 D6 默认不做）。
- 一次只支持一个外部目录（按 D3 默认）；重启恢复目录、不自动打开单文件（按 D5 默认）。

---

## 2026-11-04 · 设计（未实现 → 已被上节实现）：打开外部 md 文件 / 打开目录并列在笔记侧栏

**做了什么**

- 用户提两项新需求：① 打开外部 md 文件；② 打开文件目录后在内边栏列出目录内 md
  文件、点击查看；③ 外部 md 文件**默认只读**，须开启编辑才能改内容。
- 本轮**只出设计**（`docs/EXTERNAL_MD_DESIGN.md`），**零 Dart 代码改动**，等拍板。
- 设计要点（都已核对现有源码后落笔）：
  - 外部文件**不写 front-matter、不进 `index.json`**；正文逐字读写（BOM / CRLF 还原）。
  - 新增 `lib/models/external_doc.dart`（`ExternalMdEntry` / `ExternalDoc`，不复用 `Note`）
    与 `lib/data/external_doc_repository.dart`（`scanDirectory` 递归 ≤3 层 / ≤800 个、
    只 stat 不读正文；`read` / `write` 原子写）；`NoteRepository._writeAtomic`
    抽成 `lib/data/atomic_file.dart` 共用。
  - `AppState` 加 `externalRoot / externalScan / externalFile` + 读写方法，
    `SharedPreferences: notes_external_root` 恢复目录（单文件不自动打开）。
  - 侧栏外部区放在笔记列表**最上方**、可折叠；**空态要改**（现在内部无笔记会整列
    替换空态卡片，会把外部区吃掉）。
  - 主区复用 `NotesPanel`（新增 `externalPath`），只读时**强制 0 档 + 隐藏档位控件**，
    `NoteEditor` 加 `readOnly`；AI 改写「应用」在只读时被拦。
  - 写回三道闸：默认只读 → 开启编辑确认（每文件每会话一次）→ 保存前 mtime 冲突弹窗；
    `notes/` 内的文件一律走内部笔记（D7，双真相问题）。
  - 平台限制：Android `file_picker` 可能返回**缓存副本**路径 → 副本不可写，强制只读；
    目录选择在 Android 一期不提供，用「手动输入路径」兜底。
- 待拍板项列在文档 §13（D1–D7：写不写 front-matter、递归深度、是否多目录、
  确认频率、重启是否恢复、`Ctrl+O`、另存为内部笔记）。

**改了什么文件**

- 新增：`docs/EXTERNAL_MD_DESIGN.md`；改：`.memory/STATE.md`（本节）
- **未改任何 `lib/` 代码**，未跑 `flutter analyze` / `flutter test`。

**下一步**

- 等用户拍板 §13 的 D1–D7 后，按文档 §10 的 E0→E3 分阶段实现
  （E0 数据层 → E1 侧栏+入口 → E2 只读主区 → E3 开启编辑与写回）。

---

## 2026-11-04 · M4 移动端 + 打磨（已实现）

**做了什么**（按 `docs/NOTES_IMPL_PLAN.md` §M4；用户逐条确认：复用 `NotesPanel`、
档位控件压缩成 `40%｜20%｜0`、820–1080 **强制**竖轨、抽屉用 `DraggableScrollableSheet`
0.7/0.4/1.0、遗留问题（临时换模型 / 问答插入附录 / 真 Ctrl+N）**不做**）

- `lib/ui/pages/home_page.dart`
  - `_Sidebar` 加 `compact`：窄屏时**不渲染**内部分段 Tab（底部 Tab 是唯一入口，D9）。
  - 窄屏（`< 820`）的根 `Scaffold` 加 `bottomNavigationBar: _mobileTabBar(theme)`
    —— `NavigationBar(会话｜笔记)`，高 58，与 `_tab` 双向同步。
  - 新增 `_openNote(context, id)`：置 `_tab = note` + `_selectedNoteId`；窄屏时
    **压栈**进 `_MobileNotePage`。`_newNote` 改走它（新建即在移动端进编辑页）。
  - 新增 `_MobileNotePage`（`Scaffold(body: SafeArea(NotesPanel(noteId, mobile: true)))`）。
  - 会话 Tab 行为不变：点会话仍 push `_MobileChatPage`。
- `lib/ui/pages/notes_panel.dart`
  - 新增 `mobile` 参数与常量 `kNoteAiAutoCollapseWidth = 1080`。
  - `build` 拆成三态：①`mobile` → 只有主区（无右侧栏，AI 走抽屉）；②窗口 `< 1080`
    → AI **强制竖轨**（`collapsed: keyed||locked`，`locked: true`）；③正常桌面。
  - 新增 `_openAiSheet()`：`showModalBottomSheet(isScrollControlled, useSafeArea)` +
    `DraggableScrollableSheet(0.7/0.4/1.0)`，带拖拽条，内嵌 `NoteAiPanel(sheet: true)`，
    关闭按钮 pop 抽屉。
  - 顶栏：移动端左侧返回箭头（紧凑 34×34）、AI 按钮改为开抽屉（生成中也允许开）、
    档位标签窄屏压成 `40%｜20%｜0`；无笔记时移动端文案「这篇笔记不存在或已删除」。
- `lib/ui/widgets/note_ai_panel.dart`
  - 新增 `sheet` / `locked` / `scrollController`：展开态宽度 `sheet ? ∞ : 320`；
    抽屉里「收起」换成「关闭」；竖轨在 `locked` 时按钮置灰 + tooltip
    「窗口太窄，AI 边栏已收起」；对话流用外部传入的滚动控制器（抽屉上拉全屏靠它）。
- `lib/ui/widgets/note_diff_dialog.dart`
  - 宽度 `< kNoteDiffFullScreenWidth`（820）→ **全屏路由**（`fullscreenDialog: true`，
    AppBar 左侧关闭 = 拒绝，标题带「N 处改动」，底部动作条不变）；
    桌面仍为 720 居中弹层。内容抽成同一份，`_NoteDiffDialog` 由 StatefulWidget 改
    StatelessWidget。
- `lib/ui/widgets/note_list.dart`：空态升级（图标 + 主文案 + 提示）：
  「还没有笔记 / 点右上角 ＋ 新建一篇」、「没有匹配的笔记 / 换个关键词，或清掉标签筛选」。
- 深色走查：diff 用 `errorContainer/tertiaryContainer` + 0.45 alpha、竖轨/抽屉用
  `surfaceContainerLow`、代码块沿用 `markdownView()` 的深色预设 —— 无硬编码色值新增。

**改了什么文件**

- 改：`lib/ui/pages/home_page.dart`、`lib/ui/pages/notes_panel.dart`、
  `lib/ui/widgets/note_ai_panel.dart`、`lib/ui/widgets/note_diff_dialog.dart`、
  `lib/ui/widgets/note_list.dart`、`test/sidebar_tab_test.dart`（空态文案改为「还没有笔记」）、
  `FEATURES.md`（§7.1 界面/移动端/窄窗口降级/空态、§9.1 笔记行）、
  `.memory/ARCHITECTURE.md`（不变量 20、21）、`.memory/GOTCHAS.md`（§23）、
  `.memory/STATE.md`（本节）
- 新增：`test/note_mobile_test.dart`（8 个用例）

**怎么验证**（本轮已实际执行，全绿）

```sh
flutter analyze lib test      # → No issues found
flutter test test/note_mobile_test.dart   # → 8/8 全绿
flutter test                  # → 398 passed, 1 skipped, 0 failed
dart run tool/gen_memory_index.dart --check   # → OK
```

- `test/note_mobile_test.dart` 覆盖：窄屏只剩一组「会话/笔记」（底部 Tab）、
  笔记 Tab 空态、新建笔记压栈进编辑页（有返回按钮）、AI 按钮唤起抽屉（含关闭）、
  900 宽强制竖轨、1400 宽默认展开、窄屏 diff 全屏路由（接受/关闭=拒绝）。
- 期间修掉两处自身问题：`ProjectRepository` 构造需 `(paths, index)` 两参；
  `_openNote` 改吃 `State.context`（原写法触发 `use_build_context_synchronously`）。
- 手工：窄屏 → 底部切「笔记」→ ＋新建 → 写 → AI 抽屉 → 预览差异（全屏）→ 接受 →
  返回；桌面把窗口拖到 900 宽看 AI 自动竖轨。（未做真机走查）

**下一步**

- 需要时：M3 的三条遗留（AI 临时换模型下拉、问答结果一键插入附录、真 `Ctrl+N` /
  `Ctrl+Shift+N`）—— 本轮按拍板**未做**。
- 发版时同步 `pubspec.yaml` 与 `lib/core/app_version.dart`。

**遗留问题**

- 移动端 AI 抽屉打开时 `body` / `selection` 是**打开那一刻**的快照（抽屉是模态的，
  正常操作不会在开着的时候改正文）；写回仍读实时缓冲，不影响正确性。
- 移动端编辑页没有「用编辑工具打开」的替代入口（桌面工具栏里的那个按钮仍在工具栏
  末尾，窄屏需横向滚动才能看到）。
- 820–1080 是**强制**竖轨，用户在该区间无法临时展开 AI 边栏（按拍板）。

---

## 2026-11-04 · 打包脚本加 `-p`：只打正式版（xchat-v*）

**做了什么**

- `dist/build_apk.sh` / `dist/build_deb.sh` 增加参数解析：`-p`（`--primary`）
  = **只打正式版**，产物仅 `dist/xchat-v*.{apk,deb}`，不打改名版（SixChat）。
  `-h/--help` 打印脚本头注释；未知参数报错退出码 2。
- 实现：解析出 `PRIMARY_ONLY`，再由
  `BUILD_VARIANT`（默认 1；`BUILD_BRAND_VARIANT=0` 或 `-p` → 0）统一控制
  改名版的两处分支（构建 + prune），不再散落判断环境变量。`-p` **优先于**
  `BRAND_VARIANT_NAME` / `BUILD_BRAND_VARIANT`。
- `docs/BRANDING.md` 补 `-p` 用法，并注明 `build_windows.ps1` 仍用
  `BUILD_BRAND_VARIANT=0`（本轮未给 ps1 加 `-p`）。

**改了什么文件**

- `dist/build_apk.sh`、`dist/build_deb.sh`、`docs/BRANDING.md`、`.memory/STATE.md`

**怎么验证**

- `bash -n` 两个脚本 → 语法通过；`--help` / `-h` 打印用法；`-x` → 退出码 2。
- **未跑实际打包**（用户要求改完不测）。

**下一步**

- 需要时给 `dist/build_windows.ps1` 加同样的 `-p` 开关。

---

## 2026-11-04 · release: v0.7.0 — 笔记功能 M1–M3 提交

**做了什么**

- 版本号 `0.6.13+1` → **`0.7.0+1`**（`pubspec.yaml` 与 `lib/core/app_version.dart` 同步）。
- 一次性提交 M0–M3 的全部改动（存储层 / 侧栏 Tab / 编辑区 / AI 助手 / 文档 /
  `test/helpers/test_theme.dart` 墨水量修复），提交 `f55c49a`
  `release: v0.7.0 — 带 AI 助手的 Markdown 笔记（M1–M3）`。
- **按用户要求：不打标签、不推送、本轮未跑 `flutter analyze` / `flutter test`**
  （用户已在本机跑过测试且可用）。

**下一步**

- M4（移动端底部 Tab `会话｜笔记`、笔记栈 列表→编辑→AI 底部抽屉、深色走查、
  820–1080 窄区间 AI 边栏自动收起）。

**遗留问题**

- 同上节 M3 的三条（AI 临时换模型、问答结果不能一键插入、移动端未接 AI 抽屉）。
- 提交尚未打标签 / 推送，需要时再执行。

---

## 2026-11-04 · M3 AI 助手（已实现）：改写 / 生成 / 问答 + diff 写回

**做了什么**（按 `docs/NOTES_IMPL_PLAN.md` §M3；不新增依赖）

- 新增 `lib/util/line_diff.dart`：**自己写的行级 LCS diff**（不引第三方依赖）。
  `diffLines(old, new)` → `DiffLine{type: equal/delete/insert, text, oldIndex, newIndex}`；
  先裁公共前后缀再做 LCS 表；表过大（> 400 万格）时退化为「全删 + 全增」；
  空文本按「没有行」处理（否则会多出一条空的删除行）。
- 新增 `lib/llm/note_assistant.dart`：
  - `buildNoteSystemPrompt` / `buildNoteUserPrompt`（按规划的 system+user 契约）；
  - `buildNoteContext`：**选区前后各 200 字**上下文；正文超过
    `notes_context_char_limit`（默认 12000）时降级为「大纲 + 选区 + 命中关键词段落」
    并置 `truncated`（界面据此提示「已按相关片段裁剪上下文」）；
    `forceFull` 对应界面上的「包含全文」开关。
  - `runNoteAssistant`（流式 + `llm.CancelToken` + 结果清洗）；
    带 `providerFactory` 注入点（测试用假 provider）。
  - `kNoteAiActions`：改写 7 个（润色/扩写/缩写/语气/翻译/纠错/格式）、
    生成 7 个（续写/摘要/标题/标签/大纲/纪要模板/复习卡片）、问答 1 个；
    温度：改写/纠错 0.3、生成 0.7、问答 0.2。
- 新增 `lib/ui/widgets/note_diff_dialog.dart`：`showNoteDiffDialog` ——
  宽 720 居中，红删/绿增 + 左侧竖条，未改行折叠成「省略 N 行」，
  底部 `[复制结果] [拒绝] [接受并应用]`。
- 新增 `lib/ui/widgets/note_ai_panel.dart`：AI 边栏两态 —— **展开 320px**
  （模型名 + 模型服务入口 + 收起按钮 / Tab「改写·生成·问答」/ 快捷动作 chips /
  对话流 / 输入区 + 「包含全文」开关 + 停止按钮），
  **收起 44px 竖轨**（AI 图标 + 生成中圆点 + 竖排「AI 助手」）。
  **生成中不允许收起**（收起按钮置灰）；未配 provider 时给引导文案（跳「模型服务」）。
- `lib/ui/widgets/note_editor.dart`：新增 `NoteEditorController`
  （读当前选区 / `replaceSelection` / `replaceAll` 写回**编辑器缓冲** → 走正常自动保存）。
- `lib/ui/pages/notes_panel.dart`：挂上 AI 边栏（右侧 320/44），顶栏的「收起 AI」
  与边栏里的收起按钮共用 `_toggleAi`；收起状态存 `SharedPreferences: notes_ai_collapsed`；
  **AI 结果一律先弹 diff**：接受后写进编辑器缓冲（`Ctrl+Z` 可撤销），
  拒绝则只关窗；「复制」类结果不改正文，只进剪贴板。

**改了什么文件**

- 新增：`lib/util/line_diff.dart`、`lib/llm/note_assistant.dart`、
  `lib/ui/widgets/note_diff_dialog.dart`、`lib/ui/widgets/note_ai_panel.dart`、
  `test/line_diff_test.dart`、`test/note_ai_test.dart`
- 改：`lib/ui/widgets/note_editor.dart`、`lib/ui/pages/notes_panel.dart`、
  `test/note_editor_test.dart`（编辑器输入框改用 `Key('note-editor')` 限定，
  否则会和 AI 边栏的输入框混淆）、`FEATURES.md`、`.memory/STATE.md`（本节）、
  `.memory/MAP.yaml`（生成器刷新）

**怎么验证**

- `flutter analyze lib test` → **No issues found**
- `flutter test test/line_diff_test.dart test/note_ai_test.dart` → **20/20 全绿**
  （diff：空输入/无变化/修改/新增/删除/整段替换/行序；
  prompt：system 带标题、user 带正文+请求+选区、选区前后 200 字、
  超限降级并带裁剪提示、「包含全文」强制全文、结果清洗；
  模型：流式收集、**中途取消 → 抛错不返回内容**、未配 provider 不请求；
  diff 弹层：接受=true / 拒绝=false；AI 面板：未配模型给引导文案、生成中不许收起；
  编辑器通道：读选区 + 写回缓冲）
- `flutter test`（全量）→ **390 passed, 1 skipped, 0 failed**
- `dart run tool/gen_memory_index.dart --check` → **OK**

**下一步**

- 进入 **M4（移动端 + 打磨）**：窄屏底部 Tab「会话｜笔记」（唯一工作区切换入口），
  笔记栈（列表 → 编辑 → AI 底部抽屉，高 70% 可上拉全屏）；
  深色走查；820–1080 窄区间 AI 边栏自动收起成竖轨；空态文案。

**遗留问题**

- 笔记页的 AI **临时切换模型**只做了「显示当前模型 + 跳模型服务页」，
  规划里的「本次临时换模型」下拉还没做（默认用 `AppState.appFeatureTarget`）。
- AI 的「问答」结果目前只能复制，不能一键「作为附录插入」（那会改正文，需走 diff）。
- 移动端还没接 AI 抽屉（M4）。

---

## 2026-11-04 · M2 笔记编辑区（已实现）：上预览 / 下编辑 + 三档高度 + 自动保存

**做了什么**（按 `docs/NOTES_IMPL_PLAN.md` §M2）

- 新增 `lib/ui/widgets/note_editor.dart`：
  - **上预览 / 下编辑**（唯一一套布局，不做模式切换）；预览走 `markdownView()`
    （GOTCHAS §8 的坑全部规避），改动后 **300ms 防抖**重渲。
  - **分隔条可拖动，拖完吸附到最近档位**（40% / 20% / 0%）；0% 档时编辑区与
    分隔条一起收起，预览占满。档位常量 `noteSplitRatios = [0, 0.2, 0.4]`。
  - **语法工具栏**：粗体/斜体/H1-H3/无序列表/任务列表/有序列表/代码块/行内码/
    链接/表格/引用/公式/图片；**有选区 → 包起来**（`**…**`、`*…*`、`` `…` ``…），
    **无选区 → 插入模板片段**（表格骨架、`![说明](图片路径)`…）。
  - `Ctrl+S`（`NoteSaveShortcut` + `NoteSaveIntent`）→ 手动保存。
  - `NoteSummaryTile`：列表行组件（标题 + preview + 置顶图标）。
- 重写 `lib/ui/pages/notes_panel.dart`（笔记主区）：
  - 顶栏：标题 / **40%·20%·收起** 三档按钮 / 「收起 AI」（M3 占位，先置灰）/
    ⋮ 菜单（重命名 · 编辑标签 · 置顶 · 归档 · 删除）。
  - 状态条：已保存 / 保存中… / 未保存 · 字数 · 标签 · 「保存」。
  - **自动保存：停写 800ms 落盘**（`Timer` 防抖）；`Ctrl+S` / 状态条按钮手动存。
  - **档位持久化**：`SharedPreferences` 键 `notes_editor_split_ratio`，值
    `40|20|0`（首次打开也落一次盘）。
  - **外部改动检测**：打开时记 mtime，保存前比对 → 变了就弹「磁盘上的笔记已变更」
    → 选「重新加载（丢弃本地）」/「保留本地（覆盖）」。
  - 「用编辑工具打开」走 `util/editor_launcher.dart` 的 `openInEditor`。
- 重写 `lib/ui/widgets/note_list.dart`（左栏列表）：搜索框 + **置顶 / 最近 /
  归档**分区 + 标签筛选 chips + 行菜单（重命名 · 标签 · 置顶 · 归档 · 删除）。
- `lib/models/app_config.dart`：新增 `notesContextCharLimit`
  （JSON `notes_context_char_limit`，默认 12000，供 M3 裁剪上下文用）。
- `lib/state/app_state.dart`：新增 `renameNote` / `setNoteTags` / `setNotePinned` /
  `noteModifiedAt`；`lib/data/note_repository.dart`：新增 `modifiedAt`。
- `lib/ui/pages/home_page.dart`：左栏笔记列表（`NoteList`）+ 主区（`NotesPanel`）接上。

**改了什么文件**

- 新增：`lib/ui/widgets/note_editor.dart`、`test/note_editor_test.dart`
- 改：`lib/ui/pages/notes_panel.dart`、`lib/ui/widgets/note_list.dart`、
  `lib/ui/pages/home_page.dart`、`lib/models/app_config.dart`、
  `lib/state/app_state.dart`、`lib/data/note_repository.dart`、
  `test/sidebar_tab_test.dart`、`test/template_max_tokens_test.dart`（等待窗口）、
  `FEATURES.md`、`.memory/STATE.md`（本节）、`.memory/MAP.yaml`（生成器刷新）

**怎么验证**

- `flutter analyze lib test` → **No issues found**
- `flutter test test/note_editor_test.dart` → **7/7 全绿**（预览渲染 Markdown、
  40% 可见 / 0% 收起、分隔条拖动吸附 0.2、粗体包选区、无选区插表格骨架、
  800ms 后自动落盘、档位写 `40/20/0`）
- `flutter test`（全量）→ **370 passed, 1 skipped, 0 failed**
- `dart run tool/gen_memory_index.dart --check` → **OK**

**踩坑**

- `NotesPanel` 里的 `InkWell`（档位按钮）报「No Material widget found」——
  面板可能被直接当 `MaterialApp.home` 用（没有 Scaffold）→ 面板自己套一层
  `Material(color: Colors.transparent)`。这个报错还会连带把 `Row` 撑成
  「overflowed by 299348 pixels」（ErrorWidget 的固有宽度）。
- 全量并发下，三个「等真实 I/O 落盘」的用例会**偶发超时**
  （`note_editor_test` 自动保存、`sidebar_tab_test` 新建笔记、
  `template_max_tokens_test` 保存）→ 单独跑必绿。已把等待预算加大
  （轮数 30→80、真实延时 10ms→20ms、sidebar 等待 10s→30s）。

**下一步**

- 进入 **M3（AI 助手）**：`lib/util/line_diff.dart`（行级 LCS，自己写）、
  `lib/llm/note_assistant.dart`（构造 prompt + 流式执行 + 上下文裁剪）、
  `lib/ui/widgets/note_ai_panel.dart`（展开 320 / 收起 44 竖轨）、
  `lib/ui/widgets/note_diff_dialog.dart`（diff 预览，接受后进编辑器缓冲）。
  默认用 `AppState.appFeatureTarget` 调模型。

**遗留问题**

- AI 边栏尚未实现（M3）；移动端底部 Tab（M4）。
- 笔记正文里的首行标题变化**不会**自动改 front-matter 的 `title`
  （当前只在重命名对话框里改）——是否要联动，留到 M3/M4 一起定。
- 下区高度档位是**全局**的（`SharedPreferences`），没做 per-note 覆盖（按拍板）。

---

## 2026-11-04 · M1 侧栏 Tab + 顶行按钮（已实现，纯 UI）

**做了什么**（按 `docs/NOTES_IMPL_PLAN.md` §M1；不碰存储层）

- `lib/ui/pages/home_page.dart`：
  - 新增私有枚举 `_WorkspaceTab { session, note }`；`_HomePageState` 加
    `_tab`（当前工作区 Tab）与 `_selectedNoteId`。
  - **左栏新增 Tab 行**（顶行下方、列表上方）：分段控件（`surfaceContainer` 底 +
    圆角 12），选中项白底 + 主色图标；切 Tab 时**左栏列表与主区同步换**
    （会话树 ↔ 笔记列表；聊天区 ↔ 笔记面板）。
  - **顶行改造（D7/D8）**：右侧依次 `↻ 刷新` → `＋ 新建`（primary 实心）→ `⌂ 回到首页`；
    「＋ 新建」会话 Tab = 新建会话、笔记 Tab = 新建笔记；
    **刷新按钮复用同一个 widget**，只按 Tab 换 tooltip（刷新会话列表 / 刷新笔记列表）
    与行为（`_refreshSessions` / `_refreshNotes`），刷新中的 spinner 逻辑沿用。
  - **删除「新建会话」行**：`_navEntries` / `_navList` / `_NavRow` 整块删掉，
    `_Sidebar` 的 `onNavigate` 参数与两个调用点一并删；`_navigate` 的死分支
    `case 'new':` 删除（`'new'` 只由 `_navEntries` 产生）。
  - 侧栏列表拆成 `_sessionList()`（原会话树内容）与 `_noteList()`（笔记列表）。
  - 笔记 Tab 的「＋新建」→ `AppState.createNote()` → 主区打开该笔记。
- 新增 `lib/ui/pages/notes_panel.dart`（笔记主区面板，**M1 为占位**，
  M2 填「上预览/下编辑」）、`lib/ui/widgets/note_list.dart`（左栏笔记列表，
  **M1 只落地空态/标题+preview 的简版**，M2 补搜索/置顶/最近/标签/归档与行菜单）。
- 未做：真 `Ctrl+N` / `Ctrl+Shift+N` 快捷键（按 D11 属**新增能力**，不在 M0–M4 范围）；
  移动端底部 Tab（M4）。

**改了什么文件**

- 改：`lib/ui/pages/home_page.dart`、`FEATURES.md`（§7.1、§9.1）、
  `.memory/STATE.md`（本节）
- 新增：`lib/ui/pages/notes_panel.dart`、`lib/ui/widgets/note_list.dart`、
  `test/sidebar_tab_test.dart`
- **未改**存储层（M0 的文件未动）

**怎么验证**

- `flutter analyze lib test` → **No issues found**
- `flutter test test/sidebar_tab_test.dart` → **6/6 全绿**
- `flutter test`（全量）→ **363 passed, 1 skipped, 0 failed**（含本轮修掉的着色器问题，
  见下「修掉的既有失败」）
- `dart run tool/gen_memory_index.dart --check` → **OK**（MAP.yaml 已刷新）
- 手工路径（未在本机跑）：点「笔记」Tab → 左栏出现笔记列表、主区出现笔记面板；
  顶行「＋」在笔记 Tab 建笔记；「新建会话」文字行已消失。

**修掉的既有失败（不是环境问题，已定位并修好）**

- 之前全量测试里长期有 9~10 条失败，报错都是
  `Asset 'shaders/ink_sparkle.frag' does not contain appropriate runtime stage data
  for current backend (SkSL). Found stages: Vulkan`。
  **根因**（见 GOTCHAS §20）：widget test 的 `defaultTargetPlatform` 是 android
  → `ThemeData` 默认用 `InkSparkle` → 要加载运行时着色器 `shaders/ink_sparkle.frag`；
  而**测试**资源包按 `TargetPlatform.tester` 只把它编译成 **Vulkan** stage，
  `flutter_tester` 却跑 SkSL 后端 → 引擎拒绝加载 → 凡是要画墨水动画的用例全炸。
- **修法**：新增 `test/helpers/test_theme.dart`（`testTheme()` = 默认主题 +
  `InkRipple.splashFactory`，不需要运行时着色器），13 个测试文件里的 17 处
  `MaterialApp` 全部改用它。**真 app 不受影响**（真机按目标平台编译着色器）。
- 试过但**走不通**的路：在 `test/flutter_test_config.dart` 里设
  `debugDefaultTargetPlatformOverride` → flutter_test 的不变量检查
  （`debugAssertAllFoundationVarsUnset`）会让**每个**用例报
  「The value of a foundation debug variable was changed by the test」。已放弃该文件。
- 副作用：这些用例的墨水动画从 sparkle 变成 ripple（仅测试环境）。

**踩坑（已记入 GOTCHAS）**

- widget test 里 `await AppPaths.init(...)` / `state.load()` 这类**真实 I/O 必须放进
  `tester.runAsync`** —— 直接 await 会**挂死**（假时钟不推进真实 I/O）。
  本轮第一次写测试就卡在这里（进程空转 4 分钟无输出），改用
  `final state = (await tester.runAsync(buildState))!;` 后正常。
  → GOTCHAS §14 已有的提醒，这里再补一条「挂死而不是假失败」的形态。

**下一步**

- 进入 **M2（笔记编辑区）**：`lib/ui/widgets/note_editor.dart`（上预览 / 下编辑 +
  分隔条拖动吸附 40%/20%/0% + 工具栏 + 300ms/800ms 防抖自动保存 + `Ctrl+S` +
  `SharedPreferences: notes_editor_split_ratio` + 外部改动 mtime 冲突弹窗）、
  扩写 `note_list.dart` 与 `notes_panel.dart`；新增 `test/note_editor_test.dart`。
  注意：预览**必须**走 `markdownView()`（GOTCHAS §8），公式走 `math_support.dart`。

**遗留问题**

- 笔记列表/编辑区/AI 边栏都还是占位（M2/M3 落地）。
- 移动端仍是「窄屏直接渲染侧栏」，底部 Tab 在 M4。
- `test/template_max_tokens_test.dart` 的「保存后落盘」用例在**全量并发**下偶发失败
  （单独跑必绿）——保存断言的等待窗口偏短，属于既有的时序脆弱点，未改。

---

## 2026-11-04 · M0 地基层（已实现）：Note 模型 / front-matter 序列化 / NoteRepository / 索引第五桶

**做了什么**（按 `docs/NOTES_IMPL_PLAN.md` §M0；**零 UI 改动**）

- 新增 `lib/models/note.dart`：`Note`（完整笔记：id/title/tags/created_at/updated_at/
  pinned/archived_at/body + `extra` 保留未知 front-matter key）、`NoteSummary`
  （列表摘要：无正文，有 preview）、`NoteIndexEntry`（index.json `notes` 桶的条目）。
- 新增 `lib/data/xml/note_md.dart`（**唯一**的笔记序列化处，纯字符串、无 IO）：
  `encodeNote` / `decodeNote` / `decodeNoteSummary` / `parseTags` / `previewFromBody` /
  `titleFromBody`；常量 `notePreviewLength = 80`、`noteHeadBytes = 4096`。
  规则：正文**逐字保留**（写回只重写 front-matter 块）；front-matter 与正文之间
  只吃掉**一个**空行；未知 key 原样保留；**裸 Markdown**（无 front-matter）按
  「无头笔记」导入（标题取正文首个 `# ` 标题），不报错。
- 新增 `lib/data/note_repository.dart`：读写 `<root>/notes/<id>.md`、tmp+rename 原子写
  （含 Windows 回落）、列表走索引（不读正文）、`read` 按需读正文。
- 改 `lib/core/app_paths.dart`：`notesDir` / `noteFile(id)`，`ensureDirs()` 加 `notesDir`。
- 改 `lib/models/catalog_index.dart`：加 `notes` 桶 + `allNoteIds`，
  **`version` 4 → 5**（旧索引被丢弃重建，既有机制）。
- 改 `lib/data/index_repository.dart`：`rebuild()` 扫 `notes/`（**只读文件头 4KB** 解析
  front-matter；头部没闭合 `---` 时回退读全文）、`_matchesDisk()` 增加 notes id 集合比对、
  新增 `upsertNote` / `removeNote`。
- 改 `lib/state/app_state.dart`：`notes` / `archivedNotes`（`List<NoteSummary>`）、
  `refreshNotes()`、`createNote()` / `readNote()` / `saveNote()` / `setNoteArchived()` /
  `deleteNote()`；`load()` 里调用 `refreshNotes()`；`indexRepository` 改 `late final`，
  `noteRepository` 与它共用同一实例（否则两边索引不是一份）。

**与计划的偏差（2 处，均已在实现中确认并按更贴规范的做法取）**

1. 计划写 `AppState.notes: List<Note>` —— 实现用 `List<NoteSummary>`：列表带元数据、
   正文懒加载是既有约定（会话同理），否则每篇笔记的正文都会被读进内存。
2. `NoteIndexEntry` 放在 `lib/models/note.dart`（而不是 `catalog_index.dart`）：
   让笔记特性的模型自成一个文件，catalog_index 只 import 它。

**改了什么文件**

- 新增：`lib/models/note.dart`、`lib/data/xml/note_md.dart`、`lib/data/note_repository.dart`、
  `test/note_storage_test.dart`
- 改：`lib/core/app_paths.dart`、`lib/models/catalog_index.dart`、
  `lib/data/index_repository.dart`、`lib/state/app_state.dart`、
  `test/task_session_test.dart`（`expect(CatalogIndex.version, 4)` → **5**）、
  `FEATURES.md`（§1.1 / §1.5 / §2 / 新增 §7.1）、
  `.memory/ARCHITECTURE.md`（新增不变量 16–18 + 落盘布局加 `notes/`）、
  `.memory/GOTCHAS.md`（新增 §18 笔记 front-matter 坑）、
  `.memory/ANNOTATIONS.yaml`（新增 `features[].notes`、更新 `data` / `data.xml` 职责）、
  `.memory/MAP.yaml`（生成器刷新）

**怎么验证**

- `flutter analyze lib test` → **No issues found**
- `flutter test test/note_storage_test.dart` → **15/15 全绿**（front-matter 往返、
  正文逐字相等、未知 key 保留、缺 key 走默认、裸 Markdown 导入、归档时间、
  仓库 CRUD、原子写无 `.tmp` 残留、4KB 头部扫描、index.json 出现 notes 桶且
  version=5、v4 旧索引被丢弃重建、索引损坏重建、外部新增笔记被校验发现、
  索引条目 JSON 往返、AppState 集成）
- `flutter test`（全量）→ **345 passed, 1 skipped, 9 failed**
- `dart run tool/gen_memory_index.dart --check` → **OK**（MAP.yaml 已用生成器刷新）
- ⚠️ 那 9 个失败是**环境性既有失败**，与本轮改动无关：`git stash` 后在干净树上跑
  同样是 9 个，报错均为
  `Asset 'shaders/ink_sparkle.frag' does not contain appropriate runtime stage data
  for current backend (SkSL). Found stages: Vulkan`
  （涉及 archive_page / home_flow / home_template_dialog / project_dialog /
  provider_max_output / session_wizard_prompt / task_session_flow /
  template_max_tokens / template_default）。**需要用户在正常环境复跑确认全绿。**
  （本轮唯一新增的真失败是 `test/task_session_test.dart` 断言了旧的
  `CatalogIndex.version == 4`，已随版本递增改为 5。）

**下一步**

- 进入 **M1（纯 UI）**：左栏「会话 | 笔记」Tab、顶行「↻ 刷新 / ＋ 新建 / ⌂ 回家」、
  移除「新建会话」行（连带删 `_navEntries` / `_navList` / `_NavRow` 与
  `_navigate` 的死分支 `case 'new':`）、刷新按钮按 Tab 复用同一 widget；
  新增 `test/sidebar_tab_test.dart`，并保持 `test/home_flow_test.dart` 不回归。

**遗留问题**

- 笔记的 UI（列表 / 编辑区 / AI 边栏）尚未存在，M0 只有存储层。
- `notes` 桶里归档笔记与活动笔记同桶（用 `archived_at` 区分），与「会话分两桶」的
  做法不同 —— 已在 `FEATURES.md §1.5` 注明。
- 上下文裁剪阈值（`notes_context_char_limit`）与下区高度档位
  （`SharedPreferences: notes_editor_split_ratio`）都还没接，M2/M3 再落。
- 那 9 个环境性 widget 测试失败未解决（与笔记无关）。

---

## 2026-11-03 · 实施规划（未实现）：新增 docs/NOTES_IMPL_PLAN.md + 两点拍板落定

**做了什么**

- 用户拍板两个悬置项：
  - **#4 移动端不保留双入口** —— 底部 Tab「会话｜笔记」是唯一工作区切换，
    不再同时提供抽屉入口。
  - **#5 刷新按钮复用** —— 同一个 widget 复用，按 Tab 只换 tooltip 与行为
    （会话列表 / 笔记列表）。
- 新增 **`docs/NOTES_IMPL_PLAN.md`**（实施规划，约 490 行）：让新会话照着做。
  内容：10 条已拍板决策（含本轮两条 + 新增 D11）、现状代码锚点表（真实符号名）、
  跨层不变量与已知坑提醒、**M0→M4 五阶段**（每阶段：目标 / 新增改文件 /
  数据契约 / 实现要点 / 测试 / 验收）、文件总表、文档与记忆索引收尾清单、
  验证口径、风险清单、**新会话开场对话提示词**（可直接复制）。
- 顺带修正一处**事实错误**（规划与设计稿里都曾按「Ctrl+N 是真快捷键」写）：
  全仓检索后确认 `Ctrl+N` **只是 `_navEntries` 里的文案标签**，
  没有任何 `Shortcuts`/`CallbackAction` 绑定（`Shortcuts` 只出现在
  `lib/ui/widgets/input_area.dart`，管 Enter/换行）。
  → 设计稿与规划都改为如实描述；「真快捷键」被降级为**新增能力**（单列任务）。
  同时补记：删 `_navEntries` 后 `_navigate` 的 `case 'new':` 变死代码，需一并删。

**改了什么文件**

- 新增：`docs/NOTES_IMPL_PLAN.md`
- 改：`docs/NOTES_AI_DESIGN.md`（§5.1.1 快捷键表述纠正）
- 改：`docs/mockups/notes_ui.html`（新建会话按钮 tooltip 去掉 `Ctrl+N`）
- 改：`.memory/STATE.md`（本节）
- **未改任何 `lib/` 代码**

**怎么验证**

- 规划里引用的代码位置逐条核对过真实源码：`_Sidebar` / `_brandRow` / `_navList` /
  `_navEntries` / `_NavRow` / `_navigate` / `_sessionArea` / `_MobileChatPage` /
  `markdownView` / `prompt_assistant._stream` / `appFeatureTarget` /
  `CatalogIndex.version` / `AppPaths.ensureDirs` / `SessionRepository._writeAtomic` /
  `TemplateRepository` / `confirmDelete` / `AppTheme` / `AppFonts`。
- 确认 `_NavRow` 仅被 `_navList` 使用；确认 `'new'` id 仅由 `_navEntries` 产生。
- 本轮**未跑** `flutter analyze` / `flutter test`（无代码改动）。

**下一步**

- 实施按 `docs/NOTES_IMPL_PLAN.md` 的 M0→M4 推进；每阶段独立提交、独立验证、
  独立更新 `.memory/STATE.md`。
- 实施时用规划 §9 的「对话提示词」开场。

**遗留问题**

- 仍待拍板（规划里已给出最小取值，实施时按此走）：
  **①** 笔记是否支持内嵌图片附件（一期按「不做」）；
  **②** AI 上下文裁剪阈值是否可配（按 `config.json` 的
  `notes_context_char_limit`，默认 12000）；
  **③** 下区高度档位按笔记存还是全局存（按全局 `SharedPreferences`，
  不做 per-note 覆盖）。
- 规划里把「真 Ctrl+N / Ctrl+Shift+N 快捷键」列为**新增能力**，
  不在 M0–M4 范围内，需另行拍板是否要做。

---

## 2026-11-03 · 设计调整（未实现）：笔记栏与会话栏合并（侧栏 Tab）+ 顶行新建按钮

**做了什么**

- 用户提了两点 UI 修改，本轮**只改 UI 设计**（mockup + 设计文档），**零 Dart 代码改动**：
  1. **「笔记栏」与「会话栏」合并，用 Tab 切换** —— 笔记不再是独立路由/独立页面，
     而是 `HomePage` 左栏的一个 Tab（`会话 | 笔记`）。切 Tab 时**左栏列表与主区同步换**：
     会话 Tab = 会话树 + 聊天区；笔记 Tab = 笔记列表 + 上预览/下编辑 + AI 边栏。
     移动端同样对齐：底部 Tab 改为 `会话 | 笔记`，笔记内部是 列表→编辑→AI抽屉 的栈。
  2. **移除侧栏「新建会话」行**，改为**顶行图标按钮**，插到「刷新会话列表」**右侧**
     （primary 实心按钮）；笔记 Tab 下同位置变「＋ 新建笔记」。
     连带影响：`_navEntries` 快捷入口列表只剩一项 → 整行取消（见 `home_page.dart`
     的 `_navEntries` / `_navList` / `_brandRow`）。
- 上一轮定的「上预览/下编辑 + 下区高度三档 + AI 边栏可收起」**保持不变**，与本次合并叠加。

**改了什么文件**

- 改：`docs/mockups/notes_ui.html`
  - 画板① 重写为「合并后的工作区 · 侧栏 Tab 切换」：态A（会话 Tab，含聊天区 + 输入区
    的新样式 `.chat-main` / `.chat-scroll` / `.composer`）与态B（笔记 Tab）上下并列
  - 新增样式：`.side-tabs`（侧栏 Tab）、`.icon-btn.primary`、`.chat-*`、`.composer`
  - 侧栏顶行改造：品牌行右侧 = 刷新 / ＋新建 / 回家；删除「＋ 新建会话」虚线行
  - 移动端画板：底部 Tab 改 `会话 | 笔记`；列表页顶行加「＋ 新建笔记」；去掉重复的 FAB
  - 画板编号：①合并工作区 ②下区高度三档&AI收起态 ③diff弹层 ④移动端 ⑤交互流程
- 改：`docs/NOTES_AI_DESIGN.md`
  - §1 范围内补「与会话合并为同一工作区的两个侧栏 Tab」
  - §3 总体方案图重画（合并后的外壳 + 合并要点）
  - §5.1 改为「入口：与『会话』并列的侧栏 Tab」；新增 §5.1.1「侧栏顶行调整」
  - §5.2 改为「桌面（≥1080px）」，画出会话 Tab / 笔记 Tab 两个外壳对照
  - §5.3 移动端改为底部 Tab `会话 | 笔记` + 笔记内部栈
  - §8 M1/M4 分期项、§10 验收标准同步
- 改：`.memory/STATE.md`（本节）
- **未改任何 `lib/` 代码**

**怎么验证**

- headless Chromium 逐块渲染截图核对：合并工作区（态A/态B）、下区三档、AI 两态、
  diff 弹层、移动端三屏、交互流程，均正常。
- 期间修掉：AI 面板「模型」标签竖排换行（`white-space:nowrap` + select 限宽）；
  移动端「新建笔记」与 FAB 重复（去掉 FAB）。
- 本轮**未跑** `flutter analyze` / `flutter test`（无代码改动）。

**下一步**

- 等用户确认后再实现。实现要点（对应真实代码位置）：
  - `lib/ui/pages/home_page.dart` 的 `_Sidebar`：`_brandRow` 加新建按钮、删掉
    `_navEntries`/`_navList` 的「新建会话」行；加 Tab 行
  - `HomePage` 增加 `_workspaceTab` 状态（会话/笔记），左栏与主区按它切换
  - 笔记主区建议放 `lib/ui/pages/notes_panel.dart`（不新增路由）
  - 移动端底部 Tab 同步改为 `会话 | 笔记`

**遗留问题**

- 沿用前两轮的待拍板点：**①** 笔记是否支持内嵌图片附件；**②** 上下文超 12k 字
  自动裁剪的阈值是否可配；**③** 高度档位存 `SharedPreferences` 还是 front-matter。
- 新增待拍板点：**④** 移动端底部 Tab 改成 `会话|笔记` 后，原来的移动端会话入口
  （抽屉）是否保留双入口（底部 Tab + 抽屉）；**⑤** 笔记 Tab 下侧栏顶行的「刷新」
  是否复用同一个 widget 还是按 Tab 换语义。

---

## 2026-11-03 · 设计调整（未实现）：笔记 UI 改为「一套布局」+ 上下分屏 + AI 边栏可收起

**做了什么**

- 用户对上一轮设计稿提了三点 UI 修改，本轮**只改 UI 设计**（mockup + 设计文档），
  **零 Dart 代码改动**、不改版本号：
  1. 「编辑 / 分屏 / 预览」三选一 → **合并为一套**：中间栏固定为
     **上下分屏，上区预览 / 下区编辑**，不再做模式切换；
  2. 下区（编辑区）高度可选 **40% / 20% / 0%**（0% = 收起编辑区，全宽预览）；
  3. AI 边栏要能 **收缩 / 展开**。
- 设计取舍（写进文档）：
  - 中栏只留一个心智模型（预览永远在上、编辑永远在下），用户只调「下区多高」这一个量；
  - 分隔条**可拖动**，拖动结果**吸附到最近档位**（40/20/0），保证持久化值只有三个；
  - 档位**按笔记持久化**（`SharedPreferences` 或 front-matter 扩展字段）；
  - AI 边栏：展开 320px / 收起 **44px 竖轨**（保留 AI 图标 + 「生成中」角标 + 竖排文字），
    收起时笔记区横向扩展占回 320px；**生成中不允许收起**（或收起后角标继续跑完）。
  - 移动端与桌面**同一套上下分屏**，只是 AI 侧栏换成底部抽屉。
- mockup 画板重构为 5 块：①桌面三栏（上下分屏）②**下区高度三档 & AI 边栏收起态**
  ③AI diff 弹层 ④移动端 ⑤交互流程。

**改了什么文件**

- 改：`docs/mockups/notes_ui.html`（布局重构：`.ed-prev`/`.ed-splitter`/`.ed-src` +
  `.editor.h20/.h0` 高度档位类；`.ai.collapsed` 44px 竖轨态；AppBar 段控换成
  「40%/20%/收起」；新增画板②；手机端编辑页改上下分屏）
- 改：`docs/NOTES_AI_DESIGN.md`（§3 总体方案图、§5.2/5.2.2/5.2.3、§5.3 移动端、
  §8 M2 分期项）
- 改：`.memory/STATE.md`（本节）
- **未改任何 `lib/` 代码**

**怎么验证**

- 用 headless Chromium（`~/.cache/ms-playwright/chromium-1228`）把 mockup 逐块
  渲染截图核对：主画板（上下分屏 + 40% 档）、画板②（三档 + AI 两态）、
  移动端三屏、交互流程，均正常；期间修掉了两个问题（编辑区 div 未闭合导致布局错位；
  手机端标题被档位控件挤没 → 改为 AppBar 图标按钮 + 状态条显示「编辑区 40%」）。
- 本轮**未跑** `flutter analyze` / `flutter test`（无代码改动）。

**下一步**

- 等用户确认这版 UI 后再进入实现；实现时按 M1 存储与列表 → M2 编辑器与预览
  （上下分屏 + 高度三档 + 拖动吸附）→ M3 AI 助手 → M4 集成与移动端。
- 实现要点提醒（来自本轮设计）：`markdownView()` 复用不变；预览在上编辑在下；
  高度吸附档位；AI 收起态用 44px 竖轨且生成中不收起。

**遗留问题**

- 上一轮留的两个待拍板点仍未决：**①** 笔记是否支持内嵌图片附件；
  **②** 上下文超 12k 字自动裁剪的阈值是否可配。
- 新增一个实现期待定项：高度档位存 `SharedPreferences` 还是 front-matter 扩展字段
  （文档里两者都写了，实现时二选一）。

---

## 2026-11-03 · 设计（未实现）：带 AI 助手的 Markdown 笔记

**做了什么**

- 需求：结合项目**已有的 Markdown 渲染能力**，设计一个带 AI 助手的 Markdown 笔记
  功能。**只出功能设计与 UI 设计图，不做实现**（本轮零 Dart 代码改动）。
- 盘点可复用点（决定设计方案的依据）：
  - `lib/ui/widgets/markdown_view.dart` 的 `markdownView()` —— 已封装代码高亮、
    行内码、引用、表格（`FlexColumnWidth`）、KaTeX 公式、选中复制保换行；
    **笔记预览直接调用它，不重写渲染器**（否则 `GOTCHAS.md` §8 的坑会全部复现）。
  - `lib/ui/widgets/math_support.dart` —— 公式语法随预览自动生效。
  - `lib/llm/prompt_assistant.dart` —— 应用级 LLM 调用的现成范式
    （`createProvider` → `provider.stream` → `onProgress` 增量 → `_unwrap` 去围栏）。
  - `lib/state/app_state.dart` 的 `appFeatureTarget` —— 笔记 AI 默认用「模型服务」页
    选的应用功能调用模型。
  - `lib/data/index_repository.dart` + `lib/models/catalog_index.dart` —— 索引缓存
    （笔记加第 5 个桶，`CatalogIndex.version` 4 → 5）。
  - `lib/ui/widgets/confirm_dialog.dart` —— 删除确认交互复用。
- 存储方案：**Markdown 文件 + front-matter**（`<root>/notes/<id>.md`），
  不是会话那套 XML —— 产物要给人读/给外部工具读，`.md` 可被外部编辑器、git、
  grep 直接消费；元数据用固定白名单 key 的 front-matter 承载。
- AI 助手三组能力：**改写**（选区/全文，产出替换文本）/ **生成**（摘要、大纲、
  标题、标签、待办骨架、复习卡片）/ **问答**（只读，基于笔记上下文）。
- **写回纪律**：任何 AI 对正文的修改都必须先过「diff 预览弹层 → 接受/拒绝」，
  接受后先进编辑器缓冲（可 `Ctrl+Z`），再走自动保存 —— 不存在静默覆盖。
- UI 设计（HTML mockup，4 块画板）：①桌面三栏（笔记列表 240 / 编辑区 / AI 侧栏 320）
  ②AI 修改 diff 弹层 ③移动端三 Tab（列表 / 编辑 / AI 底部抽屉）④交互流程。
  配色/圆角/字号沿用 `lib/ui/theme/app_theme.dart`；深浅色两套都做了。

**改了什么文件**

- 新增：`docs/NOTES_AI_DESIGN.md`（功能设计，约 400 行）
- 新增：`docs/mockups/notes_ui.html`（UI 设计图，单文件、零外部依赖、可直接浏览器打开）
- 改：`.memory/STATE.md`（本节）
- **未改任何 `lib/` 代码，未改版本号**

**怎么验证**

- 设计稿的 HTML 用 headless Chromium（`~/.cache/ms-playwright/chromium-1228`）
  渲染截图逐块核对过：桌面三栏、diff 弹层、移动端三块、深色模式均正常，
  工具栏/侧栏图标全部换成内联 SVG（emoji 在无字体环境会变成豆腐块）。
- 本轮**未跑** `flutter analyze` / `flutter test`（无代码改动，按约定不代跑）。

**下一步**

- 用户确认设计后再进入实现，建议按文档里的 M1→M4 分期：
  M1 存储与列表 → M2 编辑器与预览 → M3 AI 助手 → M4 集成与移动端打磨。
- 实现时先落 `lib/models/note.dart` + `lib/data/xml/note_md.dart`（序列化只在这层），
  再接 `NoteRepository` 与 `CatalogIndex` 第 5 桶（version 4 → 5）。

**遗留问题**

- 文档里留了两个待拍板点：**①** 笔记是否需要支持内嵌图片附件（一期只做纯 Markdown
  + 外部相对路径引用）；**②** 上下文超 12k 字时自动降级为「标题 + 大纲 + 选区 +
  关键词段落」的阈值是否可配（文档里写成可在设置里调）。
- 未做「笔记 ↔ 会话」双向集成（列为二期 M4/§7）。

---

## 2026-11-04 · 改名版打包：每次 build 多打一个「只改应用名」的 SixChat 版本

**做了什么**

- 需求：每次 build 时，除了正式版（XChat），再打一个**只改应用名字**的版本
  （XChat → SixChat），源码零改动。
- 做法：**构建期注入**显示名，代码里不再有硬编码的 "XChat"。
  - 新增 `lib/core/app_brand.dart`：`kAppBrandName` =
    `String.fromEnvironment('APP_BRAND_NAME', defaultValue: 'XChat')`（唯一来源），
    外加 `kAppBrandSlug`（产物文件名前缀）。
  - 界面文案改读它：`lib/app.dart`（MaterialApp title）、`lib/main.dart`
    （窗口标题）、`home_page.dart`（欢迎页文案 + 侧栏/底栏品牌行）、
    `settings_page.dart`（根目录 label + 关于页）、`font_test_page.dart`。
  - **Android 启动器名字**：`AndroidManifest.xml` 改 `android:label="@string/app_name"`；
    `android/app/build.gradle.kts` 从 flutter 传入的 `-Pdart-defines`（每项单独
    base64、"," 连接）解出 `APP_BRAND_NAME` → `resValue("string","app_name", …)`。
  - **桌面窗口标题**：CMake（linux/ 与 windows/）从环境变量 `APP_BRAND_NAME` 取值
    → 编译宏 `APP_BRAND_NAME`（Linux 窄串 / Windows 宽串）；
    `linux/runner/resources/com.yimo.xchat.desktop.in` 的 `Name=@APP_BRAND_NAME@`。
- **打包脚本**：三个脚本都在正式版之后多打一个改名版
  （`BRAND_VARIANT_NAME` 默认 `SixChat`，`BUILD_BRAND_VARIANT=0` 可关闭）：
  - `dist/build_apk.sh` → `dist/sixchat-vX.Y.Z.apk`
  - `dist/build_deb.sh` → `dist/sixchat-vX.Y.Z.deb`（脚本重构为 `build_deb` 函数，
    改名版构建前删 `build/linux`，强制 CMake 重新 configure）
  - `dist/build_windows.ps1` → `dist/sixchat-windows-x64-vX.Y.Z.zip`
- **CI**：三个工作流（android / linux-deb / windows）都把改名版产物一并上传 /
  附加到 Release；Windows 工作流改为直接调用 `dist/build_windows.ps1`
  （原来在 YAML 里内联打包，现在与本地同一条路径）。
- 文档：`docs/BRANDING.md`（新）、`FEATURES.md` §13、
  `.memory/ARCHITECTURE.md` 不变量 15、`.memory/GOTCHAS.md` §17。
- 版本：`0.6.12+1` → **`0.6.13+1`**（`pubspec.yaml` 与 `lib/core/app_version.dart` 同步）；
  applicationId / 包名 / 数据目录**没改**。

**改了什么文件**

- 新增：`lib/core/app_brand.dart`、`test/app_brand_test.dart`、`docs/BRANDING.md`
- 改：`lib/app.dart`、`lib/main.dart`、`lib/ui/pages/home_page.dart`、
  `lib/ui/pages/settings_page.dart`、`lib/ui/pages/font_test_page.dart`、
  `android/app/build.gradle.kts`、`android/app/src/main/AndroidManifest.xml`、
  `linux/CMakeLists.txt`、`linux/runner/CMakeLists.txt`、
  `linux/runner/my_application.cc`、`linux/runner/resources/com.yimo.xchat.desktop.in`、
  `windows/CMakeLists.txt`、`windows/runner/CMakeLists.txt`、`windows/runner/main.cpp`、
  `dist/build_apk.sh`、`dist/build_deb.sh`、`dist/build_windows.ps1`、
  `.github/workflows/build-android-apk.yml`、`.github/workflows/build-linux-deb.yml`、
  `.github/workflows/build-windows.yml`、`FEATURES.md`

**怎么验证**

- `flutter analyze lib test` → **No issues found**
- `flutter test` → **342 passed, 1 skipped**（337 + 新增 5 条品牌名守护用例）
- `flutter test --dart-define=APP_BRAND_NAME=SixChat test/app_brand_test.dart`
  → 默认名用例如期失败（Actual: 'SixChat'），证明 `--dart-define` 注入生效
- 新增用例 `test/app_brand_test.dart`：默认名 / Android `@string/app_name` +
  gradle 解 base64 / 界面读 `kAppBrandName` / 桌面原生宏 / 三个打包脚本都注入
- **构建脚本层面的验证**（没跑完整打包，只验证了「名字怎么传到各层」）：
  - Gradle：`cd android && ./gradlew --offline :app:help`（需 `JAVA_HOME=jdk17`）
    配置通过；临时打印验证：带 `-Pdart-defines=<base64(APP_BRAND_NAME=SixChat)>`
    → `appName=SixChat`，不带 → `appName=XChat`。
    （AGP 9 会报「defaultConfig contains custom resource values, but the feature
    is disabled」→ 必须在 `android { buildFeatures { resValues = true } }` 打开。）
  - CMake：`cmake -S linux -B build/cmtest`（不编译，只 configure）→
    `CXX_DEFINES` 含 `-DAPP_BRAND_NAME=\"SixChat\"`、`.desktop` 的 `Name=SixChat`；
    不设环境变量时是 `XChat`。
- **未实际编译打包**（按约定不代跑构建）：APK / deb / zip 的真机效果待用户验证

**发布（已执行）**

- 提交 `2457a9b`（release: v0.6.13）→ 打标签 `v0.6.13` → 已推送
  `origin/main` 与 `origin` 的标签。工作区干净。
- 推标签会触发三个 CI 工作流（android / linux-deb / windows），它们会**同时**
  产出 XChat 与 SixChat 两套产物并附加到 Release。
- 本轮按用户要求**未跑测试**（上一轮改动时已跑过：analyze 干净、342 passed）。

**下一步**

- 用户侧跑一次 `bash dist/build_apk.sh`，确认：
  ① `dist/sixchat-vX.Y.Z.apk` 生成；② 装到手机上启动器名字是 SixChat；
  ③ 界面里的品牌文案也是 SixChat；④ 与正式版 applicationId 相同（互相覆盖）。
- 可选后续：让改名版与正式版**可共存**（另开 applicationId / deb 包名 /
  数据目录）—— 改动面大，未做。

**遗留问题**

- 改名版与正式版**不能共存**（同 applicationId / 同包名 / 同数据目录），
  装谁覆盖谁。
- 品牌标记（侧边栏的「X」字形）与图标**没改**，改名版仍显示「X」标记；
  `windows/runner/Runner.rc` 里的 FileDescription/ProductName 仍是 "xchat"。
- Linux 正式版的窗口标题从 "xchat" 变成 "XChat"（与品牌名一致），属刻意的
  一致性调整。
- `flutter build linux` / `windows` 在改名版之前必须删构建目录，否则 CMake
  缓存里的显示名不变（脚本已代为删除）。
- **AGP 9 要显式开 `resValues`**：`defaultConfig { resValue(...) }` 会报
  「defaultConfig contains custom resource values, but the feature is disabled」，
  必须加 `android { buildFeatures { resValues = true } }`。

---

## 2026-11-04 · 修复：删除归档会话后归档页不刷新（只重建了活动列表）

**做了什么**

- 现象：归档页「归档·全局」删除会话后，行还在（重启应用才消失）。
- 根因：`AppState.deleteSession` 只调 `refreshSessions()`（重建**活动**列表），
  从没调 `refreshArchived()`；磁盘 index.json 其实已删干净（`removeSession` 会从
  `sessions` 与 `archived_sessions` 两个桶都删），所以重启后自愈。
  → 归档页读的是 `state.archivedSessions`（陈旧）→ 旧行一直显示。
- 修法（`lib/state/app_state.dart`）：
  - `deleteSession`：`await refreshArchived();` 放在 `await refreshSessions();` **之前**
    （顺序与 `setSessionArchived` 一致：先刷新归档列表，`_pruneCache` 才能用正确的
    归档集合裁剪缓存）；
  - `renameSession` / `setSessionTags`：同类问题（作用在归档会话上时，归档页显示旧
    标题/旧标签直到重启），一并改为同时刷新两个列表。
- 归档页「归档·项目」Tab 的子项删除走同一个 `deleteSession`，随本次一并修好。
- 未改版本号（0.6.12+1 不变），只发 `fix:` 提交。

**改了什么文件**

- `lib/state/app_state.dart`（`deleteSession` / `renameSession` / `setSessionTags`）
- `test/archive_page_test.dart`（新增 2 条回归用例）

**怎么验证**

- `flutter analyze lib test` → No issues found
- `flutter test` → **337 passed, 1 skipped**（335 + 新增 2）
- 新增用例：①「归档·全局」删除会话 ⇒ 行立即消失（修复前失败）；
  ②重命名归档会话 ⇒ 归档页标题立即更新。

**下一步**

- 无（等待真机确认即可）。

**遗留问题**

- 无。

---

## 2026-11-04 · 归档页重整（归档·全局 / 归档·项目）+ 项目归档级联 + 删项目连带删会话

**做了什么**（需求与拍板见文末「拍板记录」）

- 归档页（`lib/ui/pages/archive_page.dart`）从「归档会话 / 归档项目」两个平铺 Tab
  改成 **「归档·全局」/「归档·项目」**：
  - 归档·全局 = `projectId` 为空的归档会话（平铺，可恢复/删除）；
  - 归档·项目 = **父项=项目**（`ExpansionTile`，默认折叠）、**子项=该项目的归档会话**；
    父项行还有「恢复项目 / 删除项目」。
- 父项出现条件：项目自身已归档 **或** 其下有归档会话。
- 父项徽标（新增 `lib/models/archive_group.dart` 的 `ArchiveBadge`）：
  **全部** = 项目已归档且会话全归档；**部分** = 有归档会话但不满足「全部」；
  无归档会话/项目无会话 → 无徽标。分组与计数是**纯函数**（可单测）。
- **级联**（`AppState.setProjectArchived`）：归档项目 ⇒ 其下全部会话一并归档；
  恢复项目 ⇒ 其下全部会话（含此前单独归档的）一并恢复。
- **删除项目 ⇒ 连带删除其全部会话**（原语义是「脱离项目保留为独立会话」，已改）：
  `AppState.deleteProject` 逐个删 XML + 索引 + 内存态（缓存/控制器/审批队列），
  刷新四个列表。**工作目录不删**，重命名为 `_rec_<原名>`（同名再加 `_2`/`_3`…），
  失败只记日志不阻断删除。
- 删除确认：`confirmDeleteProject` —— **两次确认**：第一次明示「N 个会话会一并删除」，
  第二次「再次确认」。会话删除沿用原 `confirmDelete`（一次确认）。
  侧栏项目菜单的删除入口同步改用它。
- 版本：`0.6.11+1` → **`0.6.12+1`**（修订号 +1，构建号沿用仓库惯例保持 +1；
  `pubspec.yaml` 与 `lib/core/app_version.dart` 两处同步）。

**改了什么文件**

- 新增：`lib/models/archive_group.dart`（`ArchiveBadge` / `ArchiveProjectGroup` /
  `buildArchivedGlobalSessions` / `buildArchiveProjectGroups`）、
  `test/archive_group_test.dart`、`test/archive_page_test.dart`、
  `test/project_archive_cascade_test.dart`
- 改：`lib/state/app_state.dart`（读取器 `archivedGlobalSessions` /
  `archivedSessionsByProject` / `archivedCountOfProject` / `totalSessionsOfProject` /
  `archiveProjectGroups`；`setProjectArchived` 级联；`deleteProject` 连带删会话 +
  `_recycleSandbox` 回收工作目录）、
  `lib/ui/pages/archive_page.dart`（整页重写）、`lib/ui/widgets/confirm_dialog.dart`
  （新增 `confirmDeleteProject`）、`lib/ui/pages/home_page.dart`（侧栏删除入口）、
  `pubspec.yaml`、`lib/core/app_version.dart`、`FEATURES.md`、
  `.memory/ARCHITECTURE.md`（不变量 13/14）、`.memory/GOTCHAS.md`（§15）

**怎么验证**

- `flutter analyze lib test` → **No issues found**
- `flutter test` → **335 passed, 1 skipped**（基线 315 + 新增 20：分组/徽标纯逻辑 9、
  归档页 widget 6、级联与删除 5）
- 手工：建项目 + 3 会话 → 归档项目 → 归档·项目 Tab 父项显示「全部」、展开 3 个子项 →
  单独恢复 1 个 → 徽标变「部分」→ 恢复项目 → 3 个会话全回活动列表 →
  删除项目（两次确认）→ 项目与其会话消失、`<父目录>/_rec_<名>` 目录存在

**下一步 / 待验证**

- 用户侧真机确认归档页两个 Tab 的观感与徽标配色；`_rec_` 回收目录的清理策略
  （目前只增不减，需用户自行删除）。
- 提交/打标签/推送尚未执行（等用户确认后再做）。

**遗留问题**

- `_rec_*` 回收目录无自动清理；同名项目重复删除会产生 `_rec_x_2` 等多个副本。
- 工作目录跨文件系统或无写权限时重命名失败 → 目录原地保留（不删），仅记日志。
- 恢复项目会连带恢复此前**单独归档**的会话（按拍板执行）。
- 删除项目后其会话 XML 被真删，**不可恢复**（仅工作目录内容还在 `_rec_` 中）。

**拍板记录（勿擅自改回）**

1. 徽标「全部」= 项目自身已归档 **且** 会话全归档；「部分」= 其余有归档会话的情形。
2. 归档页只保留两个 Tab，项目本身的恢复/删除并入「归档·项目」的父项行。
3. 项目归档/恢复**级联**其会话；删除项目**连带删会话**并两次确认；工作目录不删，
   改名为 `_rec_<原名>` 回收。
4. Tab 文案用「归档·全局」/「归档·项目」；父项**默认折叠**。

---

## 2026-11-03 · 默认工具集改为空（空白会话默认不带 read_file）

**做了什么**

- 需求：定位「空白会话模板」用的工具代码后用户拍板 —— **默认工具集改为空**（方案 B，
  新旧路径统一）。
- `lib/models/app_config.dart`：
  - 构造器 `defaultTools = defaultTools ?? <String>[]`（原 `['read_file']`）；
  - `AppConfig.fromJson` 去掉 `isEmpty ? ['read_file']` 兜底，直接
    `defaultTools: asStringList(json['default_tools'])` ——**键缺失 = 空**。
- → 空白会话（`SessionWizardPage` 的「空白」chip → `_applyDefaults()` 取
  `config.defaultTools`）落盘 `<tools>` 为空，`AgentEngine` 的 `enabledTools` 为空，
  模型纯对话；会话信息对话框显示「（未启用）」。
- 老 `config.json` 若没有 `default_tools` 键，升级后也会变成「无工具」（这是本次
  有意接受的语义变更，不是 bug）。新建会话页**没有**工具勾选 UI，要给工具只能走
  模板或直接改会话 XML。

**改了什么文件**

- `lib/models/app_config.dart`（两处：构造器默认值、`fromJson`）

**怎么验证**

- 用户要求**只改不测**，本轮未跑 `flutter analyze` / `flutter test`。
  建议：`flutter analyze lib test`；`flutter test` 预计无红（`test/compress_test.dart`
  显式传了 `['read_file']`，无用例断言 `fromJson({}).defaultTools`）。
- 手工：删/改 `config.json` 的 `default_tools` → 新建「空白」会话 → 会话信息里
  「启动的工具」应为「（未启用）」。

**下一步**

- 若日后要给空白会话配工具，需要补一个 UI 入口（当前只有模板页 / 模板向导的
  FilterChip 列表，遍历 `BuiltinTools.descriptions.keys`）。

**补充（同日）：任务锚（每条 user 消息首行带任务标题）**

- 需求演进：先把标题塞进首条 user 消息（`promptText`），评估后改为**出站层注入**——
  标题的唯一出处仍是任务项，消息只存 `task_id`，发请求时按 id 反查。
- `lib/llm/outbound_adapter.dart` 的 `buildChatMessages`：
  - 先建 `taskTitles`（`task.anchorTitle`，即标题或内容首行；空任务没有锚）；
  - 每条 `user` 消息首行加 `【任务：<标题>】`：纯文本走 `ChatMessage.user`，
    多模态走 `userParts` 的第一个 `ContentPart.text`；工具图片合成的 user 消息取
    `pendingToolImages.first.taskId` 的锚；
  - 任务项已被删除 → 查不到 → **不加锚**；普通会话（无 tasks / 无 task_id）逐字不变。
- `TaskItem.promptText` 回退为**纯内容**（避免首条双标题）；新增 `TaskItem.anchorTitle`。
- 为什么这样最好（决策依据）：XML 零改动、界面/编辑框是用户原文、任务改名后历史消息
  自动用新标题，同时给方案 B 的扁平历史加了低成本分段标签（≈10 tokens/条）。

**遗留问题**

- 默认工具集无任何 UI 入口（只能改 `config.json` 或建会话后改 XML）。

---

## 2026-11-02 · 任务式会话（任务项分组 + 按任务显示）

**做了什么**（需求与拍板：4 条决策见本节末）

- 新增第三种「会话形态」：`Session.kind = SessionKind.task` + `Session.tasks[]`
  （`TaskItem{id,title,content,done}`）。普通会话文件格式**一字未变**（不写 `kind`/`tasks`），
  旧文件读出来就是 `normal`。
- 消息归属：`SessionMessage.taskId`。**同一次 turn 的 user/assistant/tool 消息同 taskId**，
  由 `AgentEngine(taskId:)` 统一打标；`system` 永不带。
- **上下文是方案 B**：出站历史仍是整个会话（`buildChatMessages(session)` 未改），
  `task_id` 只做显示过滤。这是本轮最容易踩反的地方（见 ARCHITECTURE 不变量 11/12）。
- 展示：`SessionChatPanel(taskId:)` 过滤消息 + 「返回任务列表」条（`TaskChatHeader`，
  带手动「完成」开关）+ `TaskListView`（标题 / 消息数 / 未开始 / 尚无回复 / 完成勾选 / 删除）。
  侧栏 tile 对任务式会话显示清单图标与 `已完成/总数`。
- 串行：一个会话仍只有一个 controller（`runningTaskId` 暴露给 UI）；有任务在跑时
  列表禁止切到别的任务/删除（提示先停止），流式区只在所属任务的视图里显示。
- 新任务（该项下**没有 assistant 消息**）进入对话时弹窗「开始这个任务？」：
  `立即发送` → 若还没有 user 消息则把 `## 任务标题` + 任务内容写成第一条 user 消息，然后
  `controller.resend(taskId:)` 跑一轮；`稍后（先看任务）` → 只看不发。
- 会话内可「新增任务 / 批量导入（`## 标题` 分段，`parseTaskMarkdown`）/ 勾选完成 / 删除」；
  删除**连同该项全部消息**并二次确认（`Session.removeTask`）。
- 创建：`SessionWizardPage` 增加「会话模式：普通 / 任务式」+ 任务项草稿编辑（逐项新增、
  批量导入、移除）；任务式至少一项才允许创建。**任务项小节的位置在工作目录（sandbox）
  之后**（`_TaskDraftSection`），会话模式的选项仍紧跟在「会话模式」标题下。
- 索引：`SessionIndexEntry` 增加 `kind` / `taskCount` / `taskDoneCount`，`CatalogIndex.version`
  3 → 4（缺 `kind` 的旧索引会重建；任务标题不进索引，打开会话时读 XML）。

**四条拍板决定（勿擅自改回）**

1. 上下文 = **方案 B**（整会话历史都发，任务项只是分组/显示维度）。
2. 新任务（无 assistant 消息）→ **弹窗问是否发送**，用户确认后任务内容作为首条 user 消息。
3. **串行**：不按任务拆 controller（同一 XML 不做并发写）。
4. 支持**新增/删除**（删除连带消息 + 二次确认）+ **手动标记完成** + **Markdown `##` 批量导入**。

**改了什么文件**

- 新增：`lib/models/task_item.dart`（`TaskItem` + `parseTaskMarkdown`）、
  `lib/ui/widgets/task_session_view.dart`（`TaskListView` / `TaskChatHeader` /
  `showTaskEditorDialog` / `showTaskImportDialog`）、`test/task_session_test.dart`、
  `test/task_session_flow_test.dart`
- 改：`lib/models/session.dart`（`SessionKind`、`tasks`、`taskById`/`taskMessages`/
  `taskHasReply`/`removeTask`、clone 带 kind+tasks）、`lib/models/session_message.dart`（`taskId`）、
  `lib/models/catalog_index.dart`（kind/计数 + version 4）、
  `lib/data/xml/session_xml.dart`（`kind` 属性、`<tasks>`、消息 `task_id`）、
  `lib/session/session_ops.dart`（`onlyTaskId` 限定 + 只删本任务的 tool 结果）、
  `lib/session/session_controller.dart`（`send/resend(taskId:)`、`runningTaskId`）、
  `lib/agent/agent_engine.dart`（`taskId` 打标）、`lib/state/app_state.dart`
  （`createSession/createSessionDraft(kind:, tasks:)`）、`lib/ui/pages/home_page.dart`
  （`_activeTaskId` + `_sessionArea` + 面板过滤/任务条/开始任务弹窗 + 移动端同样两段式 +
  侧栏 tile 徽标）、`lib/ui/pages/session_wizard_page.dart`（模式选择 + 任务项草稿）
- 文档：`FEATURES.md`（§1.2 XML 契约、§1.5 索引、§2 模型表、§7 功能表）、
  `.memory/ARCHITECTURE.md`（不变量 11/12）、`.memory/ANNOTATIONS.yaml`（`task_sessions`）

**怎么验证**

- `flutter analyze lib test` → **No issues found**（中途修掉一条 `prefer_interpolation_to_compose_strings`）
- `flutter test` → **315 passed, 1 skipped**（基线 287 + 新增 28：XML 往返 / 旧文件兼容 /
  索引计数 / 按任务删改不越界 / Markdown 解析 / TaskItem 回落与锚 / 出站锚 6 条 / 两条界面流程）
- `dart run tool/gen_memory_index.dart --check` → OK
- 建议手工路径：任务式会话建 2 项 → 打开列表 → 点第 1 项（弹窗）→ 立即发送 →
  回复只出现在第 1 项 → 返回列表看「1 条/未开始」计数 → 点第 2 项「稍后」→ 列表勾完成 →
  重启 App 确认 `kind/tasks/task_id/done` 都在。老会话打开应仍是普通对话（kind=normal）。

**下一步 / 待验证**

- 版本：`0.6.1+1` → **`0.6.11+1`**（修订号 +10，构建号沿用仓库惯例保持 +1；
  发版时两处同步改：`pubspec.yaml` 的 `version:` 与 `lib/core/app_version.dart`）。
- 用户侧只做真机体验确认：①「稍后」后再进入仍会再次询问（当前设计）；
  ②编辑重发/删除消息在任务视图里只影响本任务（`SessionOps(onlyTaskId:)`）；
  ③真实模型下逐项跑任务、切任务时的串行提示。

**遗留问题**

- 任务项**不能编辑标题/内容、不能排序**（拍板只要新增/删除）。
- 任务式会话的 `压缩会话` 仍按整会话生成（不按任务），产物是新会话、任务列表被 clone 但消息不带
  语义对齐 → 视为已知限制。
- 没有「按任务统计 token」；用量仍按整会话累计（`<system>` 属性）。
- 侧栏 tile 的 `已完成/总数` 徽标依赖会话对象里的 `tasks`：只从 index 建出来的
  `Session`（尚未打开过）`tasks` 为空，徽标要等首次打开（`reloadSession`）后才出现；
  索引里其实已有 `task_count/task_done_count`，但对齐它需要给 `Session` 加冗余计数，
  本轮没做。
- 任务式会话内**不能编辑任务的标题/内容**（拍板只要求新增/删除），要改只能编辑会话 XML。

---

## 当前快照

| 项 | 值 |
|---|---|
| 应用版本 | 0.7.0 (build 1) |
| 最近提交 | `dcc13fe` release: v0.6.11 — 任务式会话（已提交 + 打标签 + 推送 origin/main） |
| 工作区 | 干净（除两处与本轮无关的本地改动：`lib/models/app_config.dart` 的 defaultTools 默认值、未跟踪的 `.VSCodeCounter/`） |
| 记忆索引 | 已建立并在用：`.memory/`（7 个文件）+ `tool/gen_memory_index.dart`（MAP 已刷新） |

## 2026-10-30 · release: v0.6.1 — 输出上限按思考档位 / 模板显式指定

**做了什么**

两个功能点（细节见下面两节，不在此重复）：

1. **输出上限可按思考档位分别设置**（服务商配置）→
   见「输出上限（max_tokens）可按思考档位分别设置」
2. **会话模板显式指定「最大输出 tokens」** + 思考强度按钮 tooltip 显示生效上限 →
   见「会话模板显式「最大输出 tokens」+ 思考强度按钮 tooltip」

- 版本 0.6.0+1 → 0.6.1+1（构建号沿用仓库惯例保持 +1，见 `VERSIONING.md`）

**怎么验证**

- `flutter analyze lib test` → No issues found
- `flutter test` → 287 passed（新增 21 条）
- `dart run tool/gen_memory_index.dart --check` → OK

**下一步**

- 用户侧验证见下面两节的「下一步」。

---

## 2026-10-30 · 会话模板显式「最大输出 tokens」+ 思考强度按钮 tooltip

**做了什么**

- 会话模板（模板页直接编辑 + 模板向导）新增「最大输出 tokens」输入框：
  - **留空** = 不显式指定 → 用**模型服务商**的配置（可按思考档位分别设置，
    见上一节）；
  - **填了值** = 用这个显式值（盖过服务配置与档位表）。
- 落盘位置复用已有的 `SessionParams.maxTokens`（模板 XML 的
  `meta/params/max_tokens`，`template_xml` 的 `_paramsKeys` 本来就含它），
  新会话从模板创建时经 `createSessionDraft(params: template.params.copyWith())`
  继承；新建会话页同样继承（`(_template?.params ?? SessionParams()).copyWith()`）。
  → **存量模板/会话零迁移**。
- 优先级链（唯一出处）：**会话显式 max_tokens > 服务按档位算出的值 >
  服务固定值**；都没有 → 不限制（请求体不带输出上限参数）。
- 输入区下栏的「思考强度」按钮 tooltip 现在同时显示生效的输出上限：
  `思考强度：high · 最大输出tokens：3840`（不限制时显示「不限制」）。
  计算口径与请求体一致：会话显式值优先，否则
  `ProviderConfig.maxOutputTokensFor(会话 reasoning_effort)`。

**改了什么文件**

- `lib/ui/pages/templates_page.dart`（模板编辑：输入框 + 保存到
  `template.params.maxTokens`）
- `lib/ui/pages/template_wizard_page.dart`（向导同字段，落到新建模板的 params）
- `lib/ui/pages/home_page.dart`（`_ReasoningControls._maxTokensLabel` + tooltip 文案）
- `test/template_max_tokens_test.dart`（新增：模板→会话继承 / 留空=用服务配置 /
  显式值优先 / 编辑页输入并保存）
- `FEATURES.md`（§6 模板页行）、`.memory/ANNOTATIONS.yaml`（providers 契约）

**怎么验证**

- `flutter analyze lib test` → No issues found
- `flutter test` → **287 passed**（新增 4 条：模板→会话继承 / 留空=用服务配置 /
  显式值优先 / 编辑页输入并保存）
- 踩坑（已记入 `GOTCHAS.md §14`）：widget test 里「点保存 → 断言落盘」必须让
  **假时钟（`pump`）与真实事件循环（`runAsync`）交替**让行，
  只用 `pumpAndSettle` 会在保存完成前就断言 → 假失败。

**下一步**

- 用户侧验证：模板编辑 → 填「最大输出 tokens = 4096」→ 用该模板建会话 →
  输入区悬停思考强度按钮应显示「最大输出tokens：4096」；把模板里该字段清空 →
  显示服务配置算出的值（未配则「不限制」）。

**遗留问题**

- 会话运行中无法直接改输出上限（只有模板/会话参数里的 `max_tokens`），要改仍得
  改模板或 XML 编辑器。

---

## 2026-10-30 · 输出上限（max_tokens）可按思考档位分别设置

**做了什么**

- 模型服务页的「最大输出 tokens」输入框现在支持**两种写法**：
  - 固定值（`4096`）——与之前一致；
  - **按思考档位的规格串**：`{档位}:{长度}`，各档位用 `/` 分隔，
    如 `low:1280/medium:2560/high:3840/xhigh:5120`。
- 语义（与需求一致）：**当前思考档位命中 → 用该档位的长度；没有匹配的档位
  （含未选档位）→ 不限制**（请求体不带输出上限参数）。档位名不区分大小写。
- 数据流：
  `ProviderConfig.maxOutputTokensByEffort`（JSON `max_output_tokens_by_effort`）
  → `parseMaxTokensByEffort()` 解析成表 → `ProviderConfig.maxOutputTokensFor(effort)`
  → `llm_factory.buildOpenAiConfig(config, reasoningEffort: …)` 的
  `OpenAiCompatibleConfig.defaultMaxTokens` → 请求体 `max_tokens` /
  `max_completion_tokens`（参数名仍由 `useMaxCompletionTokens` 决定）。
- **会话级 `max_tokens` 仍然优先**（llm_api 里 `request.maxTokens ?? defaultMaxTokens`）；
  配了档位表就**取代**固定值（两者同时存在时以档位表为准）。
- 档位表只在**有思考档位**时生效：`AgentEngine` 建 provider 时把
  `session.params.reasoningEffort` 传进去；应用功能调用（自动命名、提示词润色）
  没有档位 → 不限制。
- 非法项被丢弃（`low:abc` / `bad` / `high:0`）；固定值 ≤0 仍按不限制处理。
  存量 `config.json` 不受影响（未设置时新键不落盘）。

**改了什么文件**

- `lib/models/provider_config.dart`（`maxOutputTokensByEffort` 字段 + JSON 往返 +
  `maxOutputTokensFor` + 顶层 `parseMaxTokensByEffort`）
- `lib/llm/llm_factory.dart`（`createProvider` / `buildOpenAiConfig` 增加
  `reasoningEffort` 参数，用 `maxOutputTokensFor` 解析上限）
- `lib/agent/agent_engine.dart`（建 provider 时传会话的思考档位）
- `lib/ui/pages/providers_page.dart`（输入框接受数值或规格串 + helper 文案 +
  保存时分类落到两个字段）
- `test/provider_max_output_test.dart`（新增 17 条：档位命中/未命中/未选档位/
  取代固定值/参数名/会话优先/解析容错/配置往返/编辑页保存）
- `FEATURES.md`（§2 ProviderConfig、§6 模型服务页）、`.memory/ANNOTATIONS.yaml`（providers 契约）

**怎么验证**

- 本轮 **shell 被托管模式拒绝**，`flutter analyze` / `flutter test` 未执行，
  需要用户侧跑一遍：
  ```sh
  flutter analyze lib test
  flutter test
  ```
- 预期：新增用例全绿，存量 268 条不变。

**下一步**

- 用户侧验证：模型服务页 → 「最大输出 tokens」填
  `low:1280/medium:2560/high:3840/xhigh:5120` → 会话里把思考强度切到
  `high` → 抓包/日志确认请求体带 `max_tokens: 3840`；切到 `minimal` → 该参数消失。
- 若要跑 `dart run tool/gen_memory_index.dart` 刷新 `.memory/MAP.yaml`
  （本次新增了 `parseMaxTokensByEffort` / `maxOutputTokensFor` 等符号，MAP 已过期）。

**遗留问题**

- 档位名按**字面**匹配：会话用 `max` 而表里写 `xhigh` 不会命中（= 不限制）。
  是否要做 `max`↔`xhigh` 别名映射，待定。
- 会话级 `max_tokens` 仍是**单一数值**，不能按档位；它一有值就压过档位表。
- 应用功能调用（自动命名 / 提示词润色）没有思考档位 → 配了档位表后它们不受限。

---

## 2026-10-30 · release: v0.6.0 — 项目记忆索引（.memory/）机制

**做了什么**

- 给「应用内创建的项目」加了记忆索引机制，结构与本仓库的 `.memory/` 同构：
  项目工作目录下维护 `.memory/`，含 `README.md` / `STATE.md` / `ARCHITECTURE.md` /
  `GOTCHAS.md` / `MAP.yaml` / `PROMPT.md` 六个文件。
- 骨架模板放在 `lib/core/memory_protocol.dart` 的 `memorySkeletonTemplates`，
  **语言无关**（应用内项目可能是任意语言，故没有生成器；事实层 `MAP.yaml`
  由 agent 用 glob/grep 自行维护）。
- 注入块 `memoryProtocolBlock` 自包含（约 200–400 tokens）：读哪些文件、
  收尾更新什么、三条红线（索引是路由不是内容 / 不写行号 / 事实只存一处）。
  `PROMPT.md` 骨架里引用同一份文本，协议正文只在 `.memory/README.md` §2/§4。
- 落盘位置：`<项目 sandbox>/.memory/`（随项目走，可提交到版本库，agent 的
  `read/write/glob/grep` 工具天然可达）。**不放在 App 数据根**——项目可指向
  外部文件夹，记忆必须跟着项目走。
- 开关与生命周期：
  - `Project.memoryEnabled`（项目 XML `<memory_enabled>`）是**三态**：
    `null` = 从未设置（老项目）→ 只有 `.memory/` 目录已存在才按「已启用」自愈，
    老项目行为不变；显式 `true`/`false` 遵从用户意图（**显式关掉的项目即使
    目录还在也不注入协议**——否则「关掉开关」会被自愈规则推翻）。
  - 建项目时自动生成骨架；`MemoryRepository.ensureSkeleton` **只补缺失文件**，
    绝不覆盖 agent 已写的内容。
  - 项目编辑对话框有「启用项目记忆（.memory/ 索引）」开关 + 状态行 +
    「初始化 / 补齐」按钮。
  - 新建会话页新增「④ 项目记忆协议」开关，默认跟随项目。
- **注入点唯一**：`AppState.createSessionDraft` 拼装系统提示词时追加
  （欢迎页「发送即建会话」、模板会话、向导页三条路径都经过它），并支持
  `useMemoryProtocol` 显式覆盖。
- 目录索引 `CatalogIndex.version` 升到 **3**：老 index.json 缺
  `memory_enabled`，不重建会静默关掉所有项目的记忆。
- **没有 `.memory/` 的项目如何补齐**（三条路径）：
  1. 单个：项目新建/编辑对话框的「初始化 / 补齐」按钮；或打开开关后确定
     （保存时自动补齐）。
  2. 全部：设置页「项目记忆索引」区 →「一键补齐全部项目」——遍历活动+归档
     项目，缺目录的补骨架并**显式启用**（`AppState.backfillProjectMemory`）。
  3. 自动：App 启动加载项目后 `AppState.healProjectMemory()`——对「已启用但
     目录被误删/从旧备份恢复」的项目重建骨架。
  三条路径都**只补缺失文件**，绝不覆盖 agent 已写的内容。

**改了什么文件**

- 新增 `lib/core/memory_protocol.dart`（协议块/marker/指针/骨架模板）、
  `lib/data/memory_repository.dart`、
  `lib/models/memory_status.dart`
- `lib/core/prompt_utils.dart`（`injectMemoryProtocol`：幂等 + 顶部指针）
- `lib/models/project.dart`、`lib/models/catalog_index.dart`、
  `lib/data/xml/project_xml.dart`（`memory_enabled`）
- `lib/state/app_state.dart`（`memoryRepository`、`createProject(memoryEnabled:)`、
  `ensureProjectMemory`、`projectMemoryStatus`、注入点）
- `lib/ui/pages/home_page.dart`（项目对话框的开关/状态行/初始化按钮）
- `lib/ui/pages/session_wizard_page.dart`（④ 记忆协议开关）
- `lib/ui/pages/settings_page.dart`（「项目记忆索引」运维区 + 一键批量补齐）
- `lib/ui/widgets/project_dialog.dart`（**新增**：项目对话框独立成 widget，
  自持控制器，修掉「used after being disposed」）
- 测试：`test/memory_protocol_test.dart`、`test/memory_repository_test.dart`、
  `test/project_memory_test.dart`、`test/project_memory_flow_test.dart`、
  `test/project_dialog_test.dart`（新增）；
  `test/session_wizard_prompt_test.dart`（向导多了一个开关，定位方式改为按标题找）
- 文档：`FEATURES.md`（§1.2/§1.3/§7/§9.1）、本文件、`.memory/ANNOTATIONS.yaml`

**怎么验证**

- `flutter analyze lib test` → No issues found
- `flutter test` → 268 passed（新增 47 条：模板内容 / 注入块 / 骨架非破坏 /
  XML 与索引往返 / 三态语义 / 显式关掉优先 / 目录已存在自愈 / 批量补齐 /
  启动自愈 / 会话级开关）
- `dart run tool/gen_memory_index.dart --check` → OK

**下一步**

- 用户侧验证：新建项目 → 确认工作目录出现 `.memory/`（6 个文件）→ 在该项目
  里新建会话 → 发一句话让 agent 读 `.memory/README.md` → 收尾后看
  `.memory/STATE.md` 是否被更新。

**协议说明强化（同日追加）**

- 问题：`.memory/` 的职责要不要在系统提示词里明确说明？——**要**，且已在说明。
  系统提示词是 agent 唯一可靠接收「行为规则」的通道；文件里的协议只有
  「agent 已经知道该读」时才有用（鸡生蛋）。
- 复查发现并修掉 3 个问题：
  1. **压缩会话重复注入**：`compressSession` 把已含协议块的 `source.systemPrompt`
     传回 `createSession` → 又追加一次，协议块出现两遍。修法：协议块以固定
     marker `【记忆索引 · .memory/】` 开头，注入前先查 marker → **幂等**
     （「一次注入 = 一个 marker」，指针行不许重复 marker）。
  2. **位置**：协议块原来只在末尾。改为「工作空间根目录」行之后插一行指针
     （先读 STATE.md，收尾更新 STATE.md），完整职责仍放末尾（长提示词下也
     看得见；收尾义务靠近对话，recency 效应）。
  3. **工具前提**：协议写明需 read_file/write_file（建议 glob/grep）；未启用时
     让 agent 直接提示用户去会话工具里开启，不要假装更新过索引。
- 顺手优化：开场只读 `STATE.md`，需要路由表/协议全文时再读 `README.md`
  （每个会话省一次工具调用）；骨架 README 的启动协议同步改成同一顺序。

**修复（同日追加）**

- 用户报：旧项目点「初始化 .memory」后报错
  `A TextEditingController was used after being disposed` + 两条框架断言。
- 根因：`_showProjectDialog` 在 `showDialog` 返回后**立刻** `dispose()` 了四个
  TextEditingController，而对话框的退出动画还在挂载着这些 TextField → 重建时
  访问已释放的 controller。
- 修法（标准写法）：把对话框抽成独立 widget
  `lib/ui/widgets/project_dialog.dart`（`ProjectDialog` + `ProjectDialogResult`），
  控制器由它自己持有、在自己的 `dispose()` 里释放——即路由真正移除后才释放。
  顺带把 `home_page.dart`（3000+ 行）里的一段挪走。
- 回归测试 `test/project_dialog_test.dart`：注入旧写法（pop 后立刻 dispose）
  会复现同一条报错，修好后通过。

**遗留问题**

- 记忆更新是**软约束**：agent 可能不写回 `.memory/`；二期可做「turn 结束检查
  STATE.md 是否被更新」的提醒。
- 补齐是**一次性**动作：项目被整体拷贝/迁移时 `.memory/` 跟着目录走；若有人
  只拷了源码没拷 `.memory/`，该目录会被当作「从未设置过」的项目（不注入）。
- 项目改名/换工作目录后 `.memory/` 不迁移（它属于目录，不属于项目记录）。
- `MAP.yaml` 没有生成器，靠 agent 手维护，准确性取决于 agent。

## 2026-10-29 · 提供商页「max_completion_tokens」改为可输入数值

**做了什么**

- 问题：模型服务页的「使用 max_completion_tokens」只是个开关，只能开/关；**全 App
  没有任何地方能填「输出多少 tokens」**——`SessionParams.maxTokens` 没有 UI 入口
  （设置页「默认参数」只有思考开关），所以请求体的输出上限一直是空的。
- 修法（拆成两个正交控件）：
  - 新增 `ProviderConfig.maxOutputTokens`（JSON 键 `max_output_tokens`）：
    **最大输出 tokens** 数值输入框，留空 = 不限制。
  - 原来的开关换成下拉「输出上限参数名」：`max_tokens`（通用）/
    `max_completion_tokens`（OpenAI o 系列 / gpt-5 只接受这个）；底层仍是
    `use_max_completion_tokens`，**存量 config.json 无需迁移**。
- 传递链路（保证真的传到 LLM）：
  `ProviderConfig.maxOutputTokens` → `llm_factory.buildOpenAiConfig` 的
  `OpenAiCompatibleConfig.defaultMaxTokens` → `OpenAiCompatibleProvider.buildRequestBody`
  的 `request.maxTokens ?? config.defaultMaxTokens` → 按参数名写入
  `max_tokens` / `max_completion_tokens`。
  **会话级 `max_tokens` 优先于服务级上限**。
- `llm_factory` 拆出 `buildOpenAiConfig(ProviderConfig)`，单测可直接检查请求体。

**改了什么文件**

- `lib/models/provider_config.dart`（`maxOutputTokens` 字段 + JSON 往返）
- `lib/llm/llm_factory.dart`（`buildOpenAiConfig` + `defaultMaxTokens`）
- `lib/ui/pages/providers_page.dart`（数值输入框 + 参数名下拉）
- `packages/llm_api/lib/src/providers/openai_compatible.dart`（`defaultMaxTokens`）
- `packages/llm_api/test/openai_compatible_test.dart`、`test/provider_max_output_test.dart`（新增用例）
- `FEATURES.md`（§2 ProviderConfig 字段、§6 模型服务页）、`.memory/ANNOTATIONS.yaml`（providers 契约）

**怎么验证**

- `flutter analyze lib test` → No issues found
- `flutter test` → 221 passed（新增 7 条：参数名两种、缺省不传、会话优先、JSON 往返、
  编辑页输入数值并保存）
- `cd packages/llm_api && dart test` → 66 passed
- `dart run tool/gen_memory_index.dart --check` → OK

**下一步**

- 用户侧验证：模型服务页填「最大输出 tokens = 4096」、参数名选 `max_completion_tokens`，
  发一条消息，确认请求体里有 `max_completion_tokens: 4096`。

**遗留问题**

- 会话级 `max_tokens` 仍无 UI 入口（只能靠模板 XML / `config.json` 的 `default_params`）；
  本次只补了服务级入口。要按会话覆盖，需在新建会话页/设置页补字段。

## 2026-10-29 · 新建会话页提示词三段式（会话 / 项目 / 新增）

**做了什么**

- 新建会话页（`lib/ui/pages/session_wizard_page.dart`）的系统提示词拆成三段：
  **① 会话提示词**（原字段，模板带入或手写）、**② 项目提示词**（开关「启用项目提示词」
  控制，来自所选项目）、**③ 新增提示词**（本次会话临时追加）。
- 拼装规则写死在 `lib/core/prompt_utils.dart` 的 `composePromptSections`：
  顺序固定，**空段丢弃**，段间用 `\n---\n` 分隔；`工作空间根目录` 行仍由
  `injectWorkspaceRoot` 写在最上面。
- 项目提示词落在项目上：`Project.systemPrompt` → 项目 XML 的 `<system_prompt>`（CDATA）→
  `ProjectIndexEntry.system_prompt`（index.json 版本 1 → **2**，旧索引自动重建，
  否则老索引会静默丢掉所有项目提示词）。
- 编辑入口放在**项目编辑面板**：`home_page.dart` 的新建/编辑项目对话框新增「项目提示词」
  多行输入框（对话框加了滚动 + 固定宽度，避免小屏溢出）。
- 选了带提示词的项目时开关默认打开（可再关掉）；项目无提示词时开关置灰不可用。

**改了什么文件**

- `lib/core/prompt_utils.dart`（`kPromptSectionSeparator` + `composePromptSections`）
- `lib/models/project.dart`、`lib/models/catalog_index.dart`（`systemPrompt` 字段 + JSON）
- `lib/data/xml/project_xml.dart`（`<system_prompt>` 编解码）
- `lib/state/app_state.dart`（`createProject(systemPrompt:)`）
- `lib/ui/pages/home_page.dart`（项目编辑面板 + 提示词字段）
- `lib/ui/pages/session_wizard_page.dart`（三段式 UI + 拼装）
- `test/project_prompt_test.dart`、`test/session_wizard_prompt_test.dart`（新增）
- `FEATURES.md`（§1.3 项目字段、§7 会话功能两行）

**怎么验证**

- `flutter analyze lib test` → No issues found
- `flutter test` → 214 passed（新增 10 条用例：拼装顺序 / 空段 / XML 往返 / 索引往返 /
  向导页开关默认态与关闭态）
- `dart run tool/gen_memory_index.dart --check` → OK

**下一步**

- 用户侧验证：真机建项目 → 写项目提示词 → 项目内新建会话，确认开关默认打开、
  落盘的 `<system>` 内容里三段以 `---` 分隔。

**遗留问题**

- 欢迎页「发送即建会话」的路径（`home_page.dart` 的 `_startSession`）走
  `createFromTemplateDraft`，**不经过新建会话页**，因此不会并入项目提示词；
  若希望该路径也带上项目提示词，需要在 `AppState` 层再补一次拼装。

---

## 2026-10-28 · 收敛提示词层（AGENTS.md 指针 + 协议单一出处）

**做了什么**

- 新增仓库根 `AGENTS.md`（1 行），让支持该约定的 harness 自动把索引协议带进系统提示词。
- 发现原来的 `PROMPT.md` 完整版与本文件 §2/§4 重复，改协议要改两处 → 会漂移。
  现改为：`AGENTS.md`（指针）→ `.memory/README.md` §2/§4（**协议权威出处**），
  `PROMPT.md` 只留注入块与场景说明。
- `README.md` §2 补上【红线】（索引是路由不是内容 / 不写行号 / 不擅自改设计结论）。

**改了什么文件**

- `AGENTS.md`（新增，1 行）
- `.memory/PROMPT.md`（瘦身：完整协议副本 → 注入块 + 场景说明）
- `.memory/README.md`（§2 标注权威出处 + 补红线）

**怎么验证**

- 注入块与 `AGENTS.md` 原文逐字一致（`diff` 复核）
- `dart run tool/gen_memory_index.dart --check` → OK

**下一步**

- XChat 应用内使用时：确认会话工作目录能解析到仓库，否则注入块要写绝对路径。

## 2026-10-28 · 删除 AGENTS.md，提示词改走 XChat 原生机制

**做了什么**

- 复核后发现：本项目唯一的 agent 就是 XChat 自己，`lib/` 84 个文件里**没有任何读取
  `AGENTS.md` 的代码** —— 那行文件对主场景零功能价值。
- 更关键的是认知危害：曾把「仓库级自动注入（已启用）」当作生效方案写进 `PROMPT.md`，
  而那条路径根本不工作。已删除 `AGENTS.md`，并在 `PROMPT.md` 写清删除理由与恢复方式。
- 注入块改为**不依赖 AGENTS.md 约定**：利用 XChat 既有机制 —— `injectWorkspaceRoot`
  会把 `工作空间根目录: <绝对路径>` 写在系统提示词首行，注入块据此把 `.memory/`
  解析为相对仓库根的路径。
- XChat 的原生自动入口是**会话模板的系统提示词**（`system_prompt`，随模板存盘），
  从模板建会话即自动带上，已写进 `PROMPT.md` 场景表。

**改了什么文件**

- 删除 `AGENTS.md`
- `.memory/PROMPT.md`（重写：注入块 + 场景表 + 删除理由）
- `.memory/README.md`（§2 注释改为指向 `PROMPT.md`）

**怎么验证**

- `grep -rn "AGENTS" .memory/` → 仅剩「按需临时创建」的说明
- `dart run tool/gen_memory_index.dart --check` → OK

**下一步**

- 想在 XChat 里自动生效：新建一个会话模板，系统提示词填注入块，工作目录指向仓库根。

## 2026-10-29 · 修复「代码围栏之后文本选不中」（方案 A）

**做了什么**

- 定位并修复回归：v0.5.6 的「修复复制丢换行」补丁会让**代码围栏之后的所有段落
  无法被选中复制**（用户报「靠后的文本选不中」）。
- 根因（详见 `GOTCHAS.md` §8.1）：`_selectableBlock` 给每个文本块追加的隐藏
  `SizedBox(height: 0, child: Text('\n'))`，经 `_SafeCodeBlockNode` 里的
  `ProxyRichText` 进入了代码围栏的 `WidgetSpan` 子树。`Text('\n')` 宽高都是 0，
  包围盒退化，破坏了 `SelectionArea` 串联选区时的屏幕顺序比较，选区扩展到围栏处即中断。
  实测：列表 / 引用 / 标题 / 表格 / 公式 / 分隔线都不触发，**只有代码围栏触发**。
- 修法（方案 A）：围栏内部不再走 `richTextBuilder`，直接拼 `Text.rich`。
  围栏与后续段落之间的换行由该块在顶层拿到的 break 提供。

**改了什么文件**

- `lib/ui/widgets/markdown_view.dart`（`_SafeCodeBlockNode.build()` 内部渲染）
- `test/markdown_copy_test.dart`（新增回归用例
  "text after a code fence stays selectable"）
- `.memory/GOTCHAS.md`（§8.1 补修法与推论）、`.memory/STATE.md`（本节）

**怎么验证**

- A/B（真实 `markdownView`，拖选整段后读剪贴板）：

| 文档 | 修复前 | 修复后 |
|---|---|---|
| 围栏在中间 | `alpha one\nvar a = 1;\nvar b = 2;`（尾部丢失） | `alpha one\nvar a = 1;\nvar b = 2;\nomega two\n` |
| 围栏在最前 | `var a = 1;`（尾部丢失） | `var a = 1;\nomega two\n` |
| 围栏在最后 | `alpha one\nvar a = 1;\nvar b = 2;` | `alpha one\nvar a = 1;\nvar b = 2;\n` |
| 普通段落 / 列表 / 表格 | 不变 | 不变 |

- `flutter analyze lib test` → No issues found
- `flutter test` → 202 passed

**下一步**

- 用户侧验证：真实 App 里拖选一段含代码围栏的消息，确认围栏前后都能选中、
  粘贴换行正常。
- 未做的更大项（方案 D，需另行拍板）：让围栏 / 表格 / 列表不再渲染成
  `WidgetSpan`，以实现**跨块完全连续选中**（当前跨 `WidgetSpan` 是 Flutter
  框架级限制）。

**遗留问题**

- `math_support.dart` 的公式也是 `WidgetSpan`：行内公式所在段落之后的内容仍可选，
  但公式本身与前后文之间的**连续选择**做不到（框架限制，未处理）。

## 2026-10-28 · 建立记忆索引

**做了什么**

- 建 `.memory/` 索引：`README.md`（入口路由）、`ARCHITECTURE.md`（分层与不变量）、
  `GOTCHAS.md`（雷区）、`STATE.md`（本文件）、`MAP.yaml`（机读事实）、
  `ANNOTATIONS.yaml`（职责/风险/功能→文件映射）。
- 写 `tool/gen_memory_index.dart`：扫描 `lib/` 与 `packages/llm_api/lib/`，
  产出模块→文件→顶层符号、模块依赖图、测试清单；支持 `--check` 检测过期。
- 事实层全部由扫描得出（相对 import 解析 + 最长前缀模块归属），不手抄。

**改了什么文件**

- 新增 `tool/gen_memory_index.dart`
- 新增 `.memory/*`（7 个文件）
- 新增仓库根 `AGENTS.md`（一行，指向 `.memory/README.md`，供 harness 自动注入）—— 同日已删除，见下节
- 未改动任何 `lib/` 代码

**怎么验证**

```sh
dart run tool/gen_memory_index.dart --check   # 期望：OK .memory/MAP.yaml 与代码一致
flutter test                                   # 回归（本次未动 lib/，应全绿）
```

**下一步**

- 待补：把 `features[].files` 与真实改动对齐（目前是首版推断，需在实际改代码时校正）。
- 待补：`GOTCHAS.md` 里 Android 共享存储目录、`DESIGN.md §19` 的脚本合并优先级尚未逐行核对。

**遗留问题**

- `home_page.dart` 2940 行，尚未拆分；索引只能标出它大，没法细分内部结构。
- `pkg.llm_api` 是 vendor 代码，索引把它当普通模块处理，但它有自己的 pubspec 与测试。

---

## 模板（复制到新一节）

```markdown
## YYYY-MM-DD · 本次标题

**做了什么**

**改了什么文件**

**怎么验证**

**下一步**

**遗留问题**
```
