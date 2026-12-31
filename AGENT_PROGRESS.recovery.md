# XChat 全能智能体实施进度

**当前阶段**　R1–R4 阶段记录见文末。　M1–M8、M10 已通过分组测试，M9 已接入千问真实协议并通过本地模拟验收，尚未进行线上实测，M11 已完成本地回归，未发布。源码基线 `14dbaff`。

设计依据见 [AGENT_DESIGN.md](AGENT_DESIGN.md)。需求以第 1 节为准，接入点见第 2 节，A1–A10 是第 10 节的验收场景。下面按工程依赖组织同一个全能智能体的实现。勾选表示功能已实现并有验证记录。

## M1 实施核对表

1. 执行 `git status --short`、`git rev-parse --short HEAD`，核对当前改动与设计基线间的差异，保留工作区已有修改。阅读 [Session](lib/models/session.dart)、[TaskItem](lib/models/task_item.dart)、[SessionXml](lib/data/xml/session_xml.dart)、[SessionRepository](lib/data/session_repository.dart)、[AppPaths](lib/core/app_paths.dart)、[索引](lib/data/index_repository.dart)。
2. 用临时数据根编写测试。创建一个默认智能体、两个独立工作项目、两个工作任务、一个全局会话、两个工作会话和一个子会话。重建仓库后按 ID 找回归属、约束、目录快照、执行状态及父子关系；同名项目不能混淆。测试普通索引重建后零内部记录。
3. 实现最小数据模型和持久化，补原始时间线、事件去重、接续指针与重载失败测试。新增模型名避免占用 AgentMode、TaskItem 和原有清单 taskId。优先沿用 XML 会话，智能体元数据带版本。
4. 核实 SessionController 与 AgentEngine 的仓库使用点。当前仅需持久化接口提供 paths、write。提取接口时验证普通控制器行为和扩展注入。独立内部仓库不得调用普通 write 后再从界面隐藏。
5. 跑 M1 相关测试，记下实测命令和结果。完成后更新此文件，再按依赖推进。M1 不依赖决策模型密钥或线上模型。

## 里程碑与完成条件

- [x] **M0 设计交接**　核对会话、项目、索引、UI、审批、压缩及工具注册入口，建立设计和进度文档。
- [x] **M1 身份与持久化**　按上节实现。核对同步、重建索引、孤立文件与数据迁移边界；测试历史 XML 兼容和重载。验收 A2。
- [x] **M2 工作模式与独立边栏**　实现左键反转、返回笔记前的模式、智能体项目任务树、活动区、全局输入框、范围标记。覆盖宽窄屏、键盘、焦点和草稿。验收 A1。
- [x] **M3 全局主会话**　接入真实 SessionController 和可替换模型，建立独立暂存目录、应用级控制器、统一时间线与串行收件箱。主会话忙时再发消息不能丢失。控制器创建时绑定审批和扩展。覆盖 A10 的消息顺序。
- [x] **M4 项目及目录**　建立、选择、重新定位、只读访问、解除外部关联。验证目录消失、别名及共享引用。普通托管项目原有回收测试保留，另测受保护的外部路径不被普通项目回收。验收 A3。
- [x] **M5 异步工作任务**　实现主会话管理工具、创建收据、工作长会话、独立任务 ID、进度和结果。先用明确范围与受限能力验证一条端到端链路。主会话能在任务运行期间回答问题，创建重试不重复派发。
- [x] **M6 多任务与恢复**　实现任务控制、消息投递、事件去重、审批归属、并发资源协调和中断恢复。先验证资源边界再开放并发修改。验收 A4、A5、A6、A8、A10。
- [x] **M7 子会话**　实现 delegate_task、受限工具和预算继承、独立上下文、结果回传、取消传播。验证父会话能查原始证据且不携带全量日志。
- [x] **M8 上下文与接续**　覆盖全局和工作两种角色。实现历史选取、摘要、交接校验、指针提交、失败回退。用小窗口和故障注入验证 A7、A8。
- [ ] **M9 决策模型及能力筛选**　协议、设置、按需路由、用量与 A5、A9 本地模拟验证已完成。待授权环境实测千问线上效果、时间及计量。
- [x] **M10 分层记忆与历史恢复**　管理全局、项目和任务信息，保留证据引用。跨项目查询只取授权摘要。覆盖历史任务恢复、记忆更正、重复接续及多项目汇报。
- [ ] **M11 集成与发布验证**　运行 A1–A10，做全量回归、平台验证、成本与延迟对照。同步设计、功能清单、README 和使用教程，列出剩余限制。

## 验证命令

使用临时目录、假响应和可控的异步事件，避免触及用户真实工作文件。执行结果写入下方交接记录。

~~~bash
flutter test --no-pub test/{agent_store,session_xml,task_session,index_repository,session_extension_wiring}_test.dart
flutter test --no-pub test/{agent_panel,sidebar_tab,desktop_sidebar,mobile_home,home_quick_config,task_session_flow}_test.dart
flutter test --no-pub test/{agent_conversation,agent_store,agent_panel,session_extension_wiring}_test.dart
flutter test --no-pub test/{agent_directory,project_archive_cascade,project_dialog,project_memory_flow,attachment_migration,shell_policy}_test.dart
flutter test test/compress_test.dart test/skill_wiring_test.dart test/skill_security_test.dart test/memory_protocol_test.dart test/memory_repository_test.dart
flutter analyze
flutter test
~~~

## 已知风险及待核实信息

| 范围 | 接手时注意 |
|---|---|
| 任务与审批 | 现有 SessionKind.task、AgentMode 各自有兼容语义。后台会话不能依赖用户先打开聊天面板来绑定审批 |
| 外部目录 | 普通项目回收工作目录。智能体关联用户目录不得复用该删除流程。每轮执行前校验目录 |
| 迁移与平台 | 内部会话路径不在现有 relocateXml 匹配范围。移动端目录持久访问、数据根迁移、外部盘断开需实际验证 |
| 决策服务 | 已知模型 ID 和输入报价，协议与计量待核实。无凭据时仍可完成离线开发，不能把模拟结果记作线上验证 |
| 性能 | 并发数、模型窗口和预算采用可测试配置。记录首字延迟、决策次数、缓存命中、能力补充次数、任务完成率与费用 |

## 交接记录

### M0

- 产物为 [设计书](AGENT_DESIGN.md) 与本文件。已核对已有实现和测试入口，未变更业务代码。
- 后续记录需包含完成范围、主要文件、实测命令和结果、失败原因、偏离设计的依据、下一项可执行工作。运行受阻时明确写出未验证范围。

### M1
- AgentStore 用 agents/state.json 一次提交默认身份、关联、指针和时间线，降低跨文件不一致风险。内部 XML 先写后校验，SessionPersistence 保留普通仓库路径。普通索引、孤立扫描及同步只认原目录或索引。跨根迁移仍待实现，目录不符拒绝打开，未重写外部路径。
- 首次编译误用实例访问静态校验器，修正后上方第 1 组 37 项通过。损坏快照保留原件并拒绝加载，单记录隔离、大时间线分段、跨进程写锁待补。下一项 M2。

### M2
- HomePage 与 AgentPanel 共用应用级草稿和范围。窄屏采用上下分区，保留首页。第 2 组 22 项通过，覆盖笔记返回、缩放、首页返回与草稿。键盘专项和实机读屏待验。下一项 M3。

### M3
- AgentConversation 由 AppState 持有，调用 SessionController，使用当前模型，注入审批和扩展。全局禁用文件工具。时间线同时作为收件箱，回复与确认一起提交。重启打开智能体时处理积压，已领取未确认的标中断。
- 第 3 组 6 项通过，模型顺序及失败由注入回调测试，未调用线上 API。下一项 M4。

### M4
- AgentPanel 关联已有路径，AgentStore 保存规范路径并串行检查普通项目回收。AgentEngine 对内部会话校验目录，不自动创建。活动任务存在时拒绝修改绑定。原进度文件出现 I/O 错误，根据开工时读取的全文和实测记录恢复。
- 第 4 组 44 项通过。覆盖普通回收、嵌套别名、解除关联、丢失目录、附件和项目记忆。移动端持久授权仍待实机验证。下一步 M5。

### M5
- AgentEngine 和 SessionController 按轮注入独立工具。TaskManager 只对明确选择的项目开放顶层清点，单条请求按稳定命令 ID 去重，工作控制器只获 inventory_root。最多 500 项，超限不报成功。结果与状态原子提交。尚未开放任意读写或通用任务。
- flutter test --no-pub test/{agent_task,agent_directory,agent_store,agent_panel,agent_conversation,session_extension_wiring}_test.dart 9 项通过。另跑 test/agent_inventory_test.dart 1 项通过，本地 HTTP 假模型验证真实模型请求工具列表、创建、工作调用、结果和目录原样保留。下一步 M6。

### M6（第一轮）
- TaskManager 最大并发 2，只开放只读任务。支持运行中暂停、取消、按新批次恢复、运行中断标记与旧 runId 拒绝。工作模型仅收到顶层条目数量，不传文件名或正文。发送时固定项目版本，重新定位后拒绝旧请求。支持 Ctrl+Shift+J 切换工作模式。
- 首次修复样式时侧栏花括号位置有误，改正后 flutter test --no-pub test/agent*_test.dart 最终 23 项通过。包括可控阻塞任务、并发上限、迟到回调、恢复、排队时目录重绑定和键盘操作。
- 下一项为持久任务收件箱，按显式 workTaskId 投递补充消息，在工具边界核对未处理约束。继续补充审批批次、排队任务控制、资源冲突与异常恢复。未完成 A4/A5/A6/A8/A10，暂不开放并发写入。子会话与接续仅实现存储和只读任务恢复所需部分，M7、M8 未完成。
- M9 前置接口位于 lib/agent/workspace/decision_provider.dart。用假服务验证禁止外发、超时、越权候选与项目匹配。未接入线上协议或自动调度，置信阈值 0.8 为临时值。
- 手工验证入口为切换到智能体，关联已有测试目录并关注项目，使用支持工具调用的模型请求「清点顶层目录」。切换到笔记后返回，检查报告、目录和原文件。实机验收待执行。

### 本轮回归
- flutter test --no-pub -r expanded 全量 829 项通过、4 项跳过、0 项失败。全量运行期间补充键盘和目录版本保护，另跑上述 23 项智能体测试覆盖最新改动。最终 flutter analyze --no-pub 无问题，git diff --check 通过。
- AGENT_PROGRESS.md 在 M4 时发生持续的系统 I/O 错误，读取、追加、改名及替换均失败。本副本依据本轮最初读取的内容及实测结果整理。待文件系统恢复后核对合并，不要直接丢弃原文件。

### M6 第二轮 · 受限任务调度
- 原 AGENT_PROGRESS.md 仍报 I/O 错误，未覆盖。AgentStore 同一事务保存范围与投递标记，按任务 ID 领取补充要求，晚到消息阻止旧报告提交。只有只读清点可重新排队。等待审批绑定项目、任务、批次和物理会话，取消撤销审批，重启转中断。支持排队暂停和取消。
- WorkspaceResources 在文件操作期间按真实路径协调共享读取及嵌套排他请求，获取后重新检查版本。写入冲突只用临时目录模拟，尚未对模型开放写工具。跨进程写锁、任意任务和自然语言指代不在本阶段验收范围。
- flutter test --no-pub -r expanded test/agent*_test.dart 25 项通过。包含同名任务隔离、重启与迟到消息、审批撤销及失效版本拒绝。下一步 M7，先限定单次只读独立复核。

### M7 · 只读子会话
- 工作模型可调用 delegate_task，独立控制器与 XML 仅获得 inventory_root。审批使用子会话 ID 与父任务批次。取消和补充消息停止父子调用。子会话回传计数、状态与 sessionId，父任务比对实际计数。每批次最多一次委派，累计 12 次任务工具调用（暂定），不支持递归。
- flutter test --no-pub -r expanded test/agent*_test.dart 25 项通过。本地 HTTP 模拟模型走通父级清点、子级审批、独立复核、归属及预算检查。尚未开放任意文件处理。下一步 M8。

### M8 · 全局和工作接续
- ContextManager 在轮次开始前估算历史、输入和预留，复用 compressSessionContent 分块生成摘要。记录旧会话引用、消息数量、任务约束、目录版本、预算和时间线位置。提交前核对旧 XML、revision 与活动指针，独立 XML 回读后提交。未闭合工具调用拒绝自动压缩，摘要失败保留旧指针。
- flutter test --no-pub -r expanded test/agent*_test.dart test/compress_test.dart 34 项通过。小窗口模拟全局和工作交接期间新消息、空摘要失败、重载及历史保留。估算采用 UTF-8 字节上界，超长输入和超过 32 段的历史保守拒绝，实机窗口与摘要质量待测。下一步 M9。

### M9 · 离线阶段
- AgentRouter 接入决策接口，默认 LocalDecision 本地处理。明确范围优先，遇到同名项目要求用户指定。候选仅含授权项目、活动任务、启用专长、受限工具和经 checkedCatalog 校验的内置技能，执行前再次校验。内部禁止技能脚本。创建时持久保存能力集与已知决策用量。
- 初次编译发现可空变量在异常分支失去类型提升，分离待领取记录和已路由记录后，flutter test --no-pub -r expanded test/agent*_test.dart test/skill_wiring_test.dart test/skill_security_test.dart 共 32 项通过、2 项跳过。
- 供应商协议、线上成本、跨轮能力扩充及中文指代准确率未验，保留未勾选。下一步 M10。

### M10 · 分层记忆与执行历史
- 全局、项目及任务的用户备注保存在本机智能体元数据，按范围动态注入，不改写历史或关联目录的 .memory。项目换绑清除旧项目记忆。项目内记忆自动导入暂未开启。新增执行记录回看、报告引用、记忆编辑与清除。
- flutter test --no-pub -r expanded test/agent*_test.dart test/{memory_protocol,memory_repository,project_memory_flow}_test.dart 67 项通过。覆盖记忆隔离、更正、重载、清除和普通项目回归。下一步 M11 全量验证。

### M11 · 本地集成回归与下一步

- flutter test --no-pub -r expanded 全量 836 项通过，4 项跳过，0 项失败。运行中进一步修正中断竞态，最新状态另跑 flutter test --no-pub -r expanded test/agent*_test.dart 30 项通过。随后新增 test/agent_parallel_test.dart 单跑 1 项通过。测试组有重叠，不相加。
- 首次 flutter analyze --no-pub 提示 4 处缺少花括号，修复后复跑无问题。git diff --check 通过。同步 DESIGN.md、FEATURES.md、README.md 和 XChat-使用教程.html（原仓库忽略此 HTML，发布时需单独携带）。
- 用户暂停和取消写入 stopRequest 后停止父子控制器，迟到成功被拒绝。工具轮次因补充要求中断后重新排队的只读任务会创建新物理会话，避免未配对调用混入下一轮。保留旧 XML 和最终状态。
- 再次检查 AGENT_PROGRESS.md 仍返回 Input/output error。继续使用本文件，待文件可读后对照合并。

| 验收 | 本轮证据与限制 |
|---|---|
| A1 | agent_panel 测试覆盖宽窄屏、首页、笔记、键盘、草稿、历史和记忆入口。读屏待实机 |
| A2 | agent_store 和普通索引、归档、模板回归。内部 XML 不进入普通同步清单 |
| A3 | agent_directory、agent_inventory、agent_context 测试覆盖嵌套别名、父子和接续快照、目录丢失。移动端长期授权待验 |
| A4 | agent_parallel 用模拟执行者验证跨项目审批和一次投递。R4 已覆盖分句分工，真实模型的开发和财务效果仍待验证 |
| A5 | agent_routing 覆盖同名项目澄清和明确范围。报告引用可保存来源，复杂自然语言指代待验 |
| A6 | agent_scheduling 模拟嵌套写冲突和版本失效。R3 已接入受审的新报告导出，尚无覆盖写入 |
| A7 | 本地 HTTP 模型测试子会话，agent_context 模拟交接并发输入。真实长窗口与费用待验 |
| A8 | 审批取消、过期结果拒绝、重复收据与重载模拟通过。未做设备断电及远程副作用测试 |
| A9 | 假决策服务覆盖未知能力、超时和禁止外发，已实现真实适配器，尚未发送线上请求 |
| A10 | 串行收件箱与归属测试通过。多任务完成与长流交错仍需实机压力验证 |

**R1 开工前计划（历史）**　优先把当前清点专用执行器扩展为通用只读工作执行器，按授权候选与模型支持加载实际工具和技能。在开放写操作前补齐作用范围、外部编辑版本校验、审批与故障恢复的端到端验证。补做跨数据根迁移和移动端授权测试。决策协议明确后再接服务，记录真实延迟、费用和召回。M9 与 M11 暂不勾选。

### R1 · 通用只读执行器
- AGENT_PROGRESS.md 仍返回 I/O 错误，保留原文件。WorkKind 按用户原文选择清点、代码分析、文档检索、内容统计和项目理解。工作控制器复用 SessionController、技能校验与审批，批次读取先说明模型、范围及外发内容。
- WorkFiles 共用 PathGuard、globToRegExp 和从普通 read_file 提取的 textPage 分页逻辑。只读工作扫描普通文本，拒绝链接、越界、隐藏文件及常见敏感名称。统计由程序计算，完成报告附文件依据，缺少证据不能成功。默认单文件 2 MiB，单次检索最多 500 文件、16 MiB。
- 初次编译修正构造参数后 flutter test --no-pub -r expanded test/agent*_test.dart test/file_ops_test.dart 共 57 项通过。本地 HTTP 假模型验证四种任务从全局输入到真实文件工具再到报告，不代表线上分析质量。下一步动态授权。

### R2 动态能力授权
已接入 request_capabilities、逐轮工具注册和任务级授权持久化。仅允许候选只读工具和通过校验的内置技能，沿用审批中心，下一轮生效。工作任务、决策、技能及扩展测试 13 通过、2 跳过（/tmp/xgrants）。下一步实现独立审批的新报告写入。

### R3 安全写入
只接受原始请求末尾明确指定的根目录 .md/.txt 报告。独立预览审批后加写锁，复查已读内容 SHA-256、目录和批次，记录写入意图、排他新建、记录完成。未确认的目标需人工核查，不自动重放。未开放覆盖、删除和任意路径写入。工作文件、并发与存储测试 14 通过，涵盖拒绝、同名冲突、源变化与成功落盘。下一步为明确的多项目请求分工。

### R4 多项目自动分工
全局消息用分号或换行明确分隔 2–6 个不同项目的独立只读请求时，在发送时记录绑定版本，以一次 create_task 调用提交整组任务元数据。共享请求 ID，各自保留收据、约束、会话和审批，沿用最多两个并发槽位。歧义时请求选择项目。路由、并发、调度和任务测试共 9 项通过，含重复调用和重载隔离。下一步为全量回归和使用说明。

### R1–R4 复核与后续

- 全量 flutter test --no-pub -r expanded 850 项通过、4 项跳过、1 项失败。extensions_page_test 的 MCP 导入部署断言未看到 maps_geo，未改动该测试或扩展实现，单独重跑该文件 12 项全部通过。尚未确认首次失败原因。
- 最后把项目读取审批提前到可能发送历史摘要之前，并在创建首个工作会话前预检整组目录版本。新增绑定变更与未知写入结果恢复用例。flutter test --no-pub -r expanded test/agent*_test.dart test/file_ops_test.dart 67 项通过，flutter analyze --no-pub 与 git diff --check 通过。测试组重叠，数字不相加。
- 已更新 DESIGN、FEATURES、README 及本地 HTML 教程。原进度文件再次 stat 仍为 Input/output error，未覆盖或合并。待可读后对照合并。
- 后续验证多项目调度与真实模型、移动端目录授权、设备中断和跨数据根迁移。扩展复杂依赖任务拆分前需验证约束传递。写入仅限新建报告，不自动修改已有文件。M9 真实决策协议及 M11 发布验收仍待完成。

### M9.1 千问决策协议

原进度文件仍无法读取，继续使用恢复副本。新增 QianwenDecision，修正测试中小数语法后协议与决策测试 4 项通过，覆盖三类响应、未知选项、低置信度、用量与禁用外发。下一步接入配置和统计。

### M9.2 专项设置与计量

完成模型服务入口、专项设置、连接测试、用量累计与清空。配置和协议测试 6 项通过。下一步按需路由、本地回退和真实 HTTP 模拟验证。

### M9.3 按需路由

协议、配置与路由共 10 项通过。移除测试绑定对本地 HTTP 的拦截后，回环服务验证真实请求、热更新、503、低置信度、已知及未知用量和移除服务后的本地处理。下一步加强中文指代、超时、凭据保护及回归。

### M9.4 中文追问与服务边界

智能体、模型配置、服务商输出参数测试共 81 项通过。涵盖中文追问投递、连接超时、重定向、鉴权失败和错误脱敏。下一步继续全量回归和 A5、A9 验证。

### M9.5 引用报告的导出范围

A5 同名报告、明确引用、新旧目录隔离与工作文件、决策及会话专项测试共 21 项通过。导出历史快照不重新读取项目源文件，仍单独预览审批。下一步核对全量结果及线上用量边界。

### M9 本轮回归与下一步

- flutter test --no-pub -r expanded --concurrency=4 全量 861 项通过、4 项跳过、0 项失败，包含上次单跑通过的 MCP 导入部署用例。全量启动后补入的引用导出另跑 21 项专项测试，组间有重叠，不累加。最终 flutter analyze --no-pub 无问题，git diff --check 通过。
- 默认关闭远程决策。协议模拟及回环 HTTP 未调用用户真实账号。接入代码已实现，线上准确率、实际计费、地域权限与响应延迟未验证。价格 0.30 元/百万输入 Token 是沿用设计的可修改假设。
- 同步 AGENT_DESIGN、DESIGN、FEATURES、README 及本地 HTML 教程。AGENT_PROGRESS.md 仍报 Input/output error，未覆盖，待恢复可读后合并。
- 后续在授权测试环境进行 M9 线上验收，继续 M11 移动端目录授权、真实负载和跨数据根兼容验证。多项目自动分工仍由本地明确分句规则处理，模型复杂依赖规划及子任务自动评分待后续验证。
