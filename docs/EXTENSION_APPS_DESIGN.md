# XChat · 扩展应用（外部 API / MCP 对接）设计

> **本轮范围**：产品方案 + UI 设计（概念、规则、交互、状态、安全不变量、画板）。
> **本轮不做**：代码框架设计（不指定类名 / 模块划分 / 分层与注入方式 / 文件清单）。
> 配套 UI 原型：**`docs/mockups/extension_apps.html`**（单文件，浏览器直接打开，可切深浅色）。
> 参考依赖：MCP 的 Dart SDK [`mcp_dart`](https://pub.dev/packages/mcp_dart)。

---

## 0. 一句话方案

把「外部能力」做成一个个**可安装、可停用、可导入导出**的 **扩展应用**：

```
扩展应用 = 能力清单（给 Agent 哪些工具） + 环境变量槽位表（它需要什么密钥/配置）
```

真实密钥**只住在环境变量层**（系统 `export` 或应用内保管库），由 **XChat 在调用侧注入**；
模型侧永远只看到 `${AMAP_MAPS_API_KEY}` 这**个名字**、看不到值 —— 于是密钥天然不会进入任何一条
会话消息，也不会被发到 LLM API。

---

## 1. 现状与缺口（为什么必须这么做）

| 现状 | 缺口 |
|---|---|
| 工具**全部内置写死**：`BuiltinTools.descriptions` 共 17 个（`lib/agent/tools/builtin_tools.dart`），会话按 `<tools>` 名单裁剪（`lib/data/xml/session_xml.dart`） | 接一个新接口 = 改代码 + 重新打包发版；用户无法自助 |
| 已有 API Key 概念，但那是**模型服务商**的 `ProviderConfig.apiKey`（存 `config.json`） | 「Agent 调用第三方 API 用的凭据」**完全没有位置** |
| `http_fetch` / `webview_fetch` 已能让模型抓网页 | 让模型自己拼鉴权头 ⇒ **key 必然出现在出站消息里** |
| 审批体系成熟：`config.toolApprovals[tool]` 0..3 × `AgentMode`（普通/自动/托管，`requiresApproval`） | 外部工具没有登记入口，进不了这套审批 |

**密钥进消息的代价**（这是本设计要消灭的东西）：被 LLM 服务商日志记录、计入 token 与缓存、
写进 `sessions/<uuid>.xml` 长期存档、随「局域网同步 / 导出」跑到另一台设备、下一轮又被回发。

---

## 2. 概念模型（四个词）

| 概念 | 含义 | 用户在哪里看到 |
|---|---|---|
| **扩展应用** | 一个外部能力源的完整配置（名称 / slug / 类型 / 槽位 / 工具清单 / 审批策略） | 「扩展应用」页的列表行 |
| **槽位 slot** | 一个**具名的环境变量**（`AMAP_MAPS_API_KEY`），带 `密钥?` / `必需?` / 说明 | 详情页「密钥与环境」表 |
| **工具** | 扩展暴露给 Agent 的一个动作（MCP tool 或一个 REST 接口） | 详情页「工具」表 → 模型侧 schema |
| **保管库 vault** | XChat 为本机保存的槽位值（`<root>/extensions/vault.json`） | 槽位行上的「来源：应用内保管库」徽标 |

### 2.1 三种扩展类型（界面上**同权**：都能启用/停用、配槽位、列工具、走审批）

| 类型 | 何时用 | 需要用户填什么 |
|---|---|---|
| **MCP · 本机进程（stdio）** | 官方/社区 MCP server（`npx -y @amap/amap-maps-mcp-server`、`uvx mcp-server-fetch`…） | 可执行文件 + 参数 + 注入的环境变量 |
| **MCP · 远程服务（HTTP/SSE）** | 云端 MCP 端点 | URL + 鉴权 Header（`Authorization: Bearer ${KEY}`） |
| **HTTP API 封装（声明式）** | 对方**不是** MCP server，只有一个 REST 接口 | 每个接口一行：工具名 / 说明 / method / URL 模板 / 参数表 / 鉴权位 |

> 移动端限制（必须写进设计）：**「MCP · 本机进程」在 Android/iOS 上不可用**（无法 spawn 子进程）⇒
> 该类型的「新建」入口在移动端置灰并从列表里标注「桌面端专用」；远程类型与 HTTP 封装移动端可用。

### 2.2 命名空间与工具名

模型侧工具名要满足 `^[a-zA-Z0-9_-]{1,64}$`，因此规则定为：

```
<扩展 slug>__<server 工具名>        例：amap__maps_geo
```

- slug 唯一、导入时冲突即报错并要求改名（**P2 待拍板**，见 §9）；
- 清洗必须**幂等且稳定**：同一个 server 重连后工具名不许变（否则历史会话 XML 里的 `toolName` 失去对应）；
- UI 一律显示人话：`高德地图 · 地理编码`，`amap__maps_geo` 只在「查看发给 Agent 的说明」里出现。

### 2.3 状态机（列表徽标 + 详情状态条同一套口径）

```
disabled 已停用 ──启用──▶ unconfigured 缺密钥 ──填好──▶ idle 就绪
   ▲                                                  │连接
   └────────────── disable ◀── installing 安装中/ connecting 连接中 ──┘
                                    │成功                │失败
                                    ▼                    ▼
                              running 运行中        error 失败（带人话原因）
```

状态词固定 8 个，颜色只用 `colorScheme` 派生（不新增硬编码色值）。

---

## 3. 鉴权设计（核心：环境变量把真实值挡在消息之外）

### 3.1 槽位声明

槽位字段：`name`（变量名，大写下划线）· `kind`（`secret|text|bool|url`）· `required` ·
`label`（人话名）· `help`（去哪拿这个 key）· `defaultValue`（**仅非 secret 允许有默认值**）。

解析顺序（**同名时**，UI 必须显示命中的来源）：

```
① 系统环境变量  Platform.environment            ← 桌面主推，密钥完全不落 XChat 盘
② 应用内保管库  <root>/extensions/vault.json     ← 移动端/图标启动的兜底
③ 槽位默认值    defaultValue                    ← 仅非敏感项
```

### 3.2 占位符语法

扩展配置里所有会被送出去或注入进去的字符串（`args` / `url` / header 值 / env 值 / body）都支持 `${VAR}`：

- `${AMAP_MAPS_API_KEY}` → 取该槽位当前解析值；
- **解析不到值 = 调用直接失败并回明确错误**（「扩展「高德地图」缺少环境变量 `AMAP_MAPS_API_KEY`」+
  按钮「去配置」）；**绝不允许静默替换成空串** —— 空串会让外部服务回 401，用户以为扩展坏了，
  排查成本极高（这是本项目 `shellCommandsConfigured` 那类「空名单即禁用工具」的同类纪律）；
- 未写 `${}` 但槽位存在 → stdio 类型仍然把它注入子进程 env（大量现成 server 是读自身 env 的）；
- **不做** shell 展开、不做嵌套 `${${A}}`、不做默认值语法 `${A:-x}`（歧义大于便利）。

### 3.3 七条安全不变量（实现与验收都必须过，UI 必须能自证）

| # | 不变量 | 界面上怎么体现 |
|---|---|---|
| **I1** | 密钥不进 schema：模型看到的工具说明与参数 schema 里不含任何槽位值。server 返回的 tool 描述若疑似含密钥（长度 ≥16 的高熵串命中已知 secret）→ 入库前脱敏并在详情页挂黄标警告 | 「查看发给 Agent 的说明」弹层（与工具管理页同款） |
| **I2** | **密钥不是参数**：schema 里出现 `api_key`/`apikey`/`token`/`secret`/`password`/`authorization`/`access_key` 之类的字段 → 从模型可见的 schema 中**剔除**，并在工具说明里声明「鉴权由宿主注入」；模型若在 arguments 里塞了这类字段 → 宿主丢弃该字段并在工具结果里回一句「鉴权字段已由宿主注入，无需提供」 | 工具行右侧「宿主注入鉴权」小徽标 |
| **I3** | 结果回显脱敏：外部返回的文本进 `tool` 消息**之前**，扫描全部已解析的 secret 值（长度 ≥ 8）→ 替换成 `‹已脱敏:AMAP_MAPS_API_KEY›`。很多服务的 4xx 响应会原样回显 key，这是最现实的泄漏面 | 日志行显示「已脱敏 1 处」 |
| **I4** | 展示与剪贴板：UI **恒掩码**（`••••••••3f2a` + `长度 32`），只有「复制变量名」，**没有**「复制值」按钮；填写框 `obscureText` | 槽位行 |
| **I5** | 落盘与传输：vault 仅存本机（`0600`，Windows 无 POSIX 权限时给显式提示）；**一律不参与** ①工具配置导出（导出只带 `${VAR}` 引用）②局域网同步（不变量 28 只搬 XML，扩展不进同步清单）③会话 XML ④`logs/` | 导出对话框明说「N 个密钥值不会被导出」 |
| **I6** | 出网面受限：HTTP API 封装必须声明 **host allowlist**；URL 模板的 host/path 段由用户声明、模型只能填**已声明的参数位**，参数按类型校验并百分号编码 ⇒ 挡住「模型改 URL」型 SSRF / 越权 | 表单里的「允许的主机」只读展示 |
| **I7** | 判定「已配置」只看**解析成功且去空白后非空**，不许用「字段存在」或「长度 > 0」 | 状态徽标 |

**自证入口（重要产品点）**：详情页顶部「**密钥泄漏自检**」按钮 —— 扫描
`<root>/sessions/*.xml`、`<root>/logs/`、以及**当前会话将要发出的请求体**，查找本机所有 secret
的字面出现，报告「命中 0 处 / 命中 N 处 + 定位」。把抽象承诺变成用户点一下就能看到的东西。

### 3.4 平台差异（写死在文案里，别让用户猜）

- **桌面（Linux/macOS/Windows）**：`Platform.environment` 读得到用户 `export` 的变量 ⇒ 主推；
  来源徽标显示「系统环境变量」，此时 XChat **完全不落盘**该值。
- **Android / iOS**：应用进程拿不到用户设置的环境变量（`Platform.environment` 在移动端近似空表，
  **接入首轮需真机复核**）⇒ 走「应用内保管库」，但界面上**术语仍是「环境变量槽位」**，
  只是来源徽标写「应用内保管库」，不让用户面对两套概念。
- **Linux 桌面从图标启动**：不经过 login shell，`export` 的变量可能读不到 ⇒
  「来源=缺失」时的提示卡给三条出口（在终端里 `export` 后用 `flutter run`/命令行启动、
  用 `~/.config/environment.d/`、或直接把值填进保管库）。

### 3.5 填写密钥的交互（沿用已踩过的坑）

`GOTCHAS §27` 的结论必须复用：某些 ROM 上应用级 `Clipboard.getData` 返回空。因此：

1. 槽位行点「填写」→ 弹层里一个 `obscureText` 输入框 + 「从剪贴板粘贴」；
2. 粘贴失败提示指向真因（「系统没给 XChat 读取剪贴板权限」）并给「**粘贴到明文框**」中转
   （`providers_page` 已验证可行的路径）；
3. 提交后**立即掩码**，弹层不显示第二次明文（只回「已保存 32 个字符」）。

---

## 4. 扩展应用页（主 UI）

### 4.1 入口与导航

- 侧栏 **☰ 更多 → 「扩展应用」**（与「AI专长管理 / 工具管理 / pip 库管理 / 模型服务」同一族，
  `home_page._moreMenu` + `_navigate` 新增一个目标；**不新增侧栏 Tab**，守不变量 16/20）。
- 快捷入口：会话里因「缺密钥」失败的工具调用卡 → 按钮「去配置」直达该扩展详情（带来源会话）。
- 移动端：push 全屏页（同 `_MobileNotePage` / 各管理页），**不动底部 `首页｜会话｜笔记` Tab**。

### 4.2 桌面布局（≥1100 双栏）

```
┌ AppBar: ‹返回  扩展应用                     [导入 ▾] [新建 ▾] ┐
├───────────────┬──────────────────────────────────────────────┤
│ 左列 300      │ 右详情（滚动）                                │
│ 搜索框         │  头卡：图标·名称·slug·类型徽标·描述·开关·重连·删除 │
│ 筛选 chips     │  状态条：●运行中 · 3/21 工具已启用 · 上次握手 12s │
│ 扩展行 ×N      │        · 端点/PID · [查看日志] [密钥泄漏自检]      │
│  · 名称        │  ▸ 密钥与环境（槽位表 + 添加槽位 + 说明条）        │
│  · 副标题       │  ▸ 工具（逐工具启用/审批等级/查看说明/调用统计）     │
│  · 状态徽标     │  ▸ 端点与高级（折叠：命令/URL/超时/常驻/结果上限）   │
│ 底部：残留进程   │  ▸ 最近调用（时间·工具·结果·耗时·脱敏计数）         │
└───────────────┴──────────────────────────────────────────────┘
```

断点降级（与资源查看器同纪律，按**可用宽度**量）：

| 可用宽度 | 表现 |
|---|---|
| ≥1100 | 双栏（左 300 列表 / 右详情） |
| 820–1099 | 单栏列表，点行 **push** 详情页（返回保留列表滚动位置） |
| <820（手机） | 同单栏；「端点与高级」默认折叠为一行摘要；std 类型的填写弹层改为底部抽屉 |

### 4.3 「密钥与环境」小节（本页的重心）

```
[说明条] 真实值只在本机解析。它不会出现在对话消息里，也不会发给模型。
┌ 变量名(mono)          来源              值             必需   操作              ┐
│ AMAP_MAPS_API_KEY   ● 系统环境变量     ••••••••3f2a    必需   填写·清除·测试     │
│ AMAP_QUOTA_TOKEN    ○ 应用内保管库     ••••••••••b71c   可选   填写·清除·测试     │
│ AMAP_BASE_URL       ○ 默认值           https://…       可选   编辑              │
│ TAVILY_API_KEY      ✕ 缺失             —— 未解析 ——     必需   填写             │
└ 提示：变量名可复制（不复制值）· 检测到 1 个槽位未解析 ⇒ 相关工具暂不可调用 [+ 添加槽位]
```

- 来源徽标三种真实态 + 缺失态，颜色只用 `primary / onSurfaceVariant / error` 派生；
- 每行右侧「测试」= 用当前解析值打一次最小请求（stdio 做 `initialize`、远程做握手、REST 做 HEAD/健康检查），
  结果就地回显（`✓ 200 · 340ms` / `✕ 401 key 无效` / `✕ 未检测到 node/npx`）；
- **缺失即警告**：只要有 `required` 槽位未解析，列表行状态 = 「缺密钥」，
  且该扩展的所有工具在会话里**不出现在工具列表**（宁可不给模型，也别给一个必挂的工具）。

### 4.4 「工具」小节

- 表：`启用▢ · 工具名 · 说明（server 原文，可覆写） · 审批等级▾ · 本机会话累计调用 · 查看说明`；
- 顶部动作：`全选 / 全不选 / 同步工具清单（重跑 list_tools）`；
  有变更时给黄条「新增 4 个、下线 1 个工具」，**下线**的工具只标记「已从服务端消失」，
  不静默删（历史会话要能对上号）；
- 底部统计条：`已启用 3/21 · 约占上下文 1.2k tokens`（估算口径 = schema+说明的字符数/4）；
- **首次连接后默认全不启用**，并弹「选择要启用的工具」（P4）。理由：现成 MCP server 动辄 20+ 工具，
  全量注入 schema 既吃上下文又是无谓的攻击面。

### 4.5 新建 / 编辑表单（三种类型共用外壳）

`SegmentedButton` 切类型，字段按类型出现/隐藏；右侧常驻「**`${VAR}` 检测**」面板：

```
检测到 2 个环境变量引用
 AMAP_MAPS_API_KEY   ← 参数 -e、Header Authorization     [填写] [设为可选]
 NO_PROXY            ← 参数 --env                        ○ 已由系统环境变量提供
```

即：**用户不用先想"要声明哪些槽位"**，写完命令/URL 由 XChat 扫 `${}` 自动登记，
再逐条补值 —— 这是把「配密钥」这一步的成本压到最低的关键交互。

HTTP API 封装表单额外要求：`host allowlist`（从 URL 模板自动带出、只读）、
参数表（名称/位置 path|query|body/类型/必填/枚举）、响应取正文的 JSONPath（一期只给「整体 JSON 文本」）。

### 4.6 从 `mcp.json` 导入（Claude Desktop / Cursor 格式）

> **v0.10.16 补**：MCP（本地 stdio / 远程 HTTP-SSE）也有给 Agent 的编写提示词
> （`kMcpStdioAgentPrompt` / `kMcpRemoteAgentPrompt`，内嵌示例可被 `parseMcpJson` 一次解析），
> 入口在扩展页顶栏提示词菜单与 MCP 导入弹窗；`parseMcpJson` 容忍代码围栏 / 前后说明文字；
> 导入弹窗新增「导入并部署」= 创建后连接 server、同步工具清单并启用全部工具。
> 另有 `kExtensionAgentImportSystemPrompt`（生成扩展应用导入提示词的系统提示词）：
> 设为会话系统提示词后在会话里描述目标服务，Agent 按类型输出可复制给另一 Agent 的「目标提示词」。

`AppBar → 导入 ▾ → 从 MCP 配置导入（mcp.json）`：粘贴或选文件 → 解析 `mcpServers`
（`command/args/env` 与 `url/headers` 两种形态都认）→ 逐条预览：

```
☑ amap   npx -y @amap/amap-maps-mcp-server
         ⚠ 检测到 1 处明文密钥：env.AMAP_MAPS_API_KEY = "2f9a…c1"
           ☑ 提取为环境变量槽位（原位置替换为 ${AMAP_MAPS_API_KEY}）
☑ tavily https://mcp.tavily.com/…?tavilyApiKey=tvly-3x…
         ⚠ 密钥出现在 URL 查询串里 ⇒ 导入后 URL 改写为 …?tavilyApiKey=${TAVILY_API_KEY}
```

**默认勾选「提取为槽位」**：导入动作本身就该顺手把裸 key 从配置里抠出来（配置里只留 `${VAR}`），
值写进保管库（并提示「建议改用系统环境变量，值不会落 XChat 磁盘」）。

---

## 5. 会话内的可见性（用户怎么确认没泄漏）

1. **输入栏下区新增「扩展 n」胶囊**（与项目文件夹 / 执行模式 / 联网 同款 `ToolbarPill`）：
   点开 = 本会话启用的扩展列表 + 逐扩展**会话级临时停用**（不写全局配置），
   并显示「本会话由扩展提供的工具：3 个」。
2. 模板页与创建向导的**工具勾选区**出现分组 `内置工具 / 扩展应用`
   （现在只遍历 `BuiltinTools.descriptions.keys`，见 `templates_page.dart` /
   `template_wizard_page.dart`）；会话 XML 的 `<tools>` 仍存同一份名单 ⇒
   **存储层零新语义**（不变量 10）。
3. **工具调用卡**：`高德地图 · 地理编码`；参数摘要（无密钥）；结果字节数与耗时；
   失败态给「去配置」。
4. **审批弹窗**（复用 `ApprovalCenter` 的两栏形态）：在现有「允许执行工具「amap__maps_geo」？」下
   补一行 note：「来自扩展「高德地图」（MCP · 本机进程）· 将访问外部网络 ·
   鉴权由宿主注入，密钥不出现在参数与请求日志里」；详情区显示**解析后的目标**，
   密钥位显示 `${AMAP_MAPS_API_KEY}（已注入）`，**不显示值**。
5. **结果体积**：沿用 `ToolRegistry` 的全局 24k 字符截断，扩展详情「高级」里可按工具调
   （先例：`read_file` 用 `resultCharacterLimits` 单独放开）。
6. **图片结果**：MCP 返回 image content → 走已有 `attach_image` 那条沙箱落盘 + 图像 part 链路（E3）。

---

## 6. `mcp_dart` 能力对照（**已按 2.4.5 核对，见 §14**）

已落依赖：`mcp_dart: ^2.4.5`。下表是首轮核对结果（✅ = 已确认可用并有测试覆盖），
**任何一条拿不到就要回来改这份设计**，而不是绕过去自己写协议：

| 需要它提供 | 用在哪 | 核对点 |
|---|---|---|
| stdio 客户端 transport（可传 `environment`） | MCP · 本机进程 | 能否覆盖而非合并父进程 env；Windows 下 `npx.cmd` 的引号坑（对照 `shell_exec.dart` 的既有教训） |
| Streamable HTTP / SSE 客户端 transport（可传自定义 header） | MCP · 远程服务 | header 注入点、重连与 session id 维护 |
| `initialize` 握手 + 超时 + 能力协商 | 详情页「测试」 | 握手失败时错误是否可读（要能翻成人话） |
| `list_tools` / `call_tool` | 工具清单与调用 | schema 原样转成模型侧工具定义的字段映射；arguments 的 JSON 类型保真 |
| `notifications/tools/list_changed` | 「同步工具清单」 | 一期只做手动按钮，二期订阅 |
| 结果内容类型 `text / image / embedded resource` | 工具结果 | 非文本内容的降级策略（一期：只取 text + image 落沙箱，其余标注「不支持的内容类型」） |
| 进程与连接 dispose 语义 | 空闲回收 / 退出清理 | **App 崩溃后的僵尸进程**如何检出（记录 PID） |
| 平台可用性 | 移动端 | 移动端只能跑远程/HTTP 封装；此结论要真机确认 |
| 采样 / elicitation / roots | — | **一期不做**（列为二期），但确认 SDK 不会因为我们不实现就报错 |

> 依赖引入本身是一次拍板：**新增 `mcp_dart` 依赖**（版本由 `pub get` 解析后 pin），
> 与项目既有纪律一致（`qr_flutter` / `mobile_scanner` 都是按需新增依赖的先例）。

---

## 7. 与现有机制的复用（不另造一套）

| 现成机制 | 扩展应用怎么用 |
|---|---|
| `config.toolApprovals[tool]` 0..3 + `requiresApproval(level, mode)` | 扩展工具走**同一张审批表**，key 用模型侧工具名；默认等级见 P3 |
| 审批中心顶行角标 + 两栏弹窗 | 直接显示扩展工具调用（标题用「扩展 · 工具」人话名） |
| 会话 `<tools>` 名单 | 扩展工具名与内置工具名同列表存储，**不加新字段** |
| 工具管理页导入/导出 JSON | 扩展定义可并入同一份导出（**只带 `${VAR}`，不带值**，I5） |
| `AppPaths` 落盘布局 | 新增 `<root>/extensions/`（定义 + vault + 缓存 + 日志） |
| 工具结果截断（`ToolRegistry`） | 复用 per-tool 上限 |
| `confirmDelete` 二次确认 / `TagFilterChip` / `ToolbarPill` | 删除确认、筛选 chips、输入栏胶囊 |
| 断点降级 + 只用 `colorScheme` 派生色 | 同资源查看器纪律（不新增硬编码色值） |
| 局域网同步 | **一期明确不同步扩展与密钥**（见 §10） |

---

## 8. 分期

| 阶段 | 内容 | 完成定义 |
|---|---|---|
| **E1** | 扩展应用页骨架 + 槽位/保管库 + `${VAR}` 解析与缺失硬失败 + **MCP · 本机进程**接通 + 工具注册与审批 + 「查看发给 Agent 的说明」 | 装一个 `npx` MCP server，会话里能调到它的工具；`sessions/*.xml` 里搜不到密钥 |
| **E2** | MCP · 远程（HTTP/SSE）+ **从 mcp.json 导入（含明文密钥提取向导）** + 导出脱敏 + **密钥泄漏自检** + I3 结果脱敏 | 导入一份带裸 key 的真实 mcp.json，配置与消息里只剩 `${VAR}` |
| **E3** | **HTTP API 封装**类型（含 host allowlist / I2 字段剔除 / I6 校验）+ 图片结果 + 会话级临时停用 + 调用统计 | 把任意一个鉴权 REST 接口配成工具并调通 |
| **E4** | 移动端（远程 + API 封装）+ 内置模板（离线的扩展定义清单，一键新建）+ prompts/resources 通道 + `tools/list_changed` 订阅 | 手机能远程调 MCP；桌面「从模板新建」出 5 个可用扩展 |

---

## 9. 待拍板（P1–P12，括号内是推荐值）

| # | 问题 | 推荐 |
|---|---|---|
| **P1** | 一期先做哪几种类型？ | E1 只做 MCP stdio；远程与 REST 封装分列 E2/E3（避免第一轮三头都碰） |
| **P2** | 模型侧工具名分隔符 | `__`（`amap__maps_geo`）：合法、可读、冲突可判 |
| **P3** | 扩展工具的默认审批等级 | **2**（普通/自动都要确认，托管放行）+ 逐工具可覆盖；「读类」工具允许用户自行降到 1/0 |
| **P4** | 连上之后工具默认启用还是默认停用？ | **默认全不启用** + 弹「选择要启用的工具」（上下文成本与攻击面） |
| **P5** | 连接生命周期 | **按需启动 + 空闲 5 分钟回收**；详情「高级」里可设「常驻」；App 退出全部终止 |
| **P6** | 密钥存储强度 | 一期 `vault.json`（0600）+ 提示「想不落盘请用系统环境变量」；**二期**再评估系统钥匙串（新增依赖需拍板） |
| **P7** | 移动端怎么办 | 保管库跨平台可用；stdio 类型移动端禁用并标注「桌面端专用」 |
| **P8** | 导出/同步是否带扩展 | 导出带定义**不带值**；局域网同步一期**完全不带**扩展（与「附件/笔记不同步」同口径） |
| **P9** | 结果脱敏（I3）能否关闭 | **不能关**（默认恒开）；只允许加「例外字段」白名单 |
| **P10** | REST 封装是否允许模型填 POST body | 允许，但强制 schema 校验 + 敏感字段剔除 + 不填时回落用户设定的固定值 |
| **P11** | 内置模板（预置扩展定义）要不要做 | **E4** 再做，先离线 JSON（高德 / Tavily / Figma / GitHub / Filesystem 五个） |
| **P12** | stdio 的工作目录 | 默认 = 当前会话 sandbox（可在「高级」覆写）；这样 server 若写文件仍受 `PathGuard` 那套目录约束 |

---

## 10. 一期明确不做（挂账）

应用市场/在线安装与更新检查；扩展之间的依赖与互相调用；MCP 的 `prompts` / `resources` 通道；
`sampling` / `elicitation` / `roots`；OAuth 授权流（动态注册、浏览器回跳）；
同一扩展多实例（两份 key 并存）；密钥有效期/轮换提醒；调用审计报表导出；
扩展参与局域网同步；跨设备搬运 vault；扩展工具的「模型自动发现」（`search_tools` 之类的懒加载）。

---

## 11. 风险与必避坑

1. **`mcp_dart` 未经本仓库验证**（连 pub 缓存都没有）⇒ E1 第一步必须是「最小握手跑通」，
   不要先写 UI。§6 那张核对表就是这一步的验收单。
2. **`npx -y` 冷启动 30–120 秒**：详情页需要「安装/预热」按钮 + 进度 + 可调超时（默认建议 90s），
   否则用户第一次点工具就看到「连接超时」并以为方案不成立。
3. **僵尸进程**：App 崩溃 / 热重载（开发态）后子进程残留 ⇒ 记录 PID + 启动时检出「N 个残留进程」
   并提供清理（这条不写进 UI 就等于把排查成本转给用户）。
4. **运行时缺失**：没装 node/npx/uvx/python 时，提示要**指名缺哪个**并给安装指引，
   不能只说「连接失败」（与 pip 管理页同一体验标准）。
5. **工具名清洗不可预测**：同一 server 两次连接给出不同名字 ⇒ 历史 `toolName` 断链；
   清洗函数必须纯且稳定，并在「下线工具」上保留标记而不是删除。
6. **上下文失控**：20+ 工具 × 长描述会把输入撑大并压低缓存命中。统计条 + 默认停用是硬要求。
7. **脱敏漏网之鱼**：①错误信息（含 4xx 响应体）②审批弹窗里的 arguments ③`logs/`
   ④调试 `debugPrint` —— 这四条路径必须走**同一个**脱敏函数，别在各处手写替换。
8. **模型绕道**：给了 `shell` / `http_fetch` 的会话，模型可能自己去 `curl` 那个 API
   （并在命令里编一个假 key）。设计上不拦，但详情页文案要提醒「若要严格收口，
   在工具管理里停用 `shell`/`http_fetch`」。
9. **别把密钥当「配置项」混排**：`kind=text` 的槽位（如 base URL）可以有默认值、可明文编辑；
   `kind=secret` 恒掩码、恒无默认值。两类混在一个表里但**行为必须不同**，否则「掩码」会挡住
   用户改 URL 的正常需求。
10. **不要用「能读到值」判定「已配置」**：见 I7；空串/纯空白要按缺失处理并给出可复制的变量名。
11. **移动端 env 的结论必须真机复核**（本文按「拿不到用户 env」设计兜底；若某平台能读到，
    只是多一个来源徽标态，不影响其余设计）。

---

## 12. 验收清单（实现会话照此自查）

```sh
flutter analyze lib test
flutter test
# 手工（桌面）
#  ①☰ 更多 → 扩展应用 → 新建「MCP · 本机进程」：npx -y <某个 echo server>
#  ②槽位 TIKV_KEY 在 shell 里 export → 详情页来源 = 系统环境变量；不填保管库也能连通
#  ③同步工具清单 → 默认全不启用 → 勾 2 个 → 「查看发给 Agent 的说明」里搜不到 key 明文
#  ④会话里调用该工具 → 审批弹窗显示 ${TIKV_KEY}（已注入）而非值
#  ⑤让外部服务返回一次 401（故意填错 key）→ sessions/<id>.xml 里搜不到错 key 的字面值
#  ⑥点「密钥泄漏自检」→ 报告命中 0 处
#  ⑦导出工具配置 → JSON 里只有 ${VAR}，无值
#  ⑧未 export 该变量的机器上 → 列表状态「缺密钥」，会话里该扩展工具不出现，失败卡给「去配置」
```

---

## 13. 画板索引（对应 `docs/mockups/extension_apps.html`）

| 画板 | 内容 |
|---|---|
| ① | 桌面主页面：左列表 + 右详情（状态条 / 密钥与环境 / 工具 / 高级 / 最近调用） |
| ② | 新建与编辑：三种类型的表单 + `${VAR}` 检测侧栏 |
| ③ | 密钥槽位的四种状态 + 填写弹层（剪贴板两条路径）+ 泄漏自检结果 |
| ④ | 从 `mcp.json` 导入向导（明文密钥提取为槽位） |
| ⑤ | 会话内效果：输入栏「扩展」胶囊、工具调用卡（成功/缺密钥）、审批弹窗、发给 Agent 的说明 |
| ⑥ | 状态与异常态合集（8 种） |
| ⑦ | 移动端两屏 |
| ⑧ | 尺寸规格表 + 徽标规范 + 交互流程 + 安全不变量表 |

---

## 14. E1 实现状态与偏差（2026-12-10）

E1 已落地：`lib/models/extension_app.dart`（模型 + 全部纯逻辑）、
`lib/agent/mcp/mcp_client.dart`（最小 MCP stdio 客户端）、`lib/agent/mcp/extension_hub.dart`
（连接管理 + 工具注册 + 脱敏）、`lib/data/extension_repository.dart`（apps.json / vault.json /
密钥自检）、`lib/ui/pages/extensions_page.dart`（管理页 + 编辑器 + 密钥弹层 + 会话工具勾选），
接线在 `AppState` / `SessionController` / `AgentEngine` / `home_page` / 模板页与向导。

**与本文档的偏差（都是实现时按现场情况定的，别再照文档去找不存在的东西）**：

1. **`mcp_dart` 已接入**：`pubspec.yaml` 加 `mcp_dart: ^2.4.5`，其余 129 个依赖的锁定版本一字未改。
   （首轮我误判成「装不上」—— 一次 `curl` 失败 + `ss | head` 把代理监听那行截断了，网络其实是通的。）
   于是 `lib/agent/mcp/mcp_client.dart` 从「自写 JSON-RPC 客户端」改成**对 SDK 的薄封装**：只暴露
   `McpSession`（`listTools / callTool / ping / close / isClosed / serverName / pid`），把 `Tool` /
   `Content` 转成 `Map`，把 `McpError` / `TimeoutException` / `ProcessException` 翻成 `McpException`
   并附 stderr 尾部（`stderrMode: normal` 才拿得到）。握手、`server/discover` 与老 server 的
   `initialize` 回落、server 反向请求的应答全部由 SDK 负责，我们不再自己实现。
   §6 核对表的结论：`initialize` / `tools/list`（含 cursor 翻页）/ `tools/call` / `ping` /
   stdio 的 `environment` + `includeParentEnvironment` + `workingDirectory` 都可用；
   已用 python 写的假 server 跑真进程集成测试（`test/extension_hub_test.dart` 最后一例，
   找不到 python3 时自动 skip），同时验证了密钥确实注入到子进程 env、结果里的密钥在上层被脱敏。
   唯一缺口：**SDK 不暴露子进程 pid** ⇒ 状态条不显示 PID，「残留进程检出」仍留在 E2。

2. **保管库是扁平的「变量名 → 值」**（等价一份只在本机生效的 `.env`），不是「每扩展一份」。
   理由：同一个 key 被多个扩展引用时不该填两次，且更贴近「环境变量」的心智模型。
   UI 术语不变（仍叫环境变量槽位，来源徽标区分系统环境变量 / 应用内保管库 / 默认值）。
3. **状态枚举 7 态**：把设计里的「安装中」并入「连接中」（`npx -y` 预热期间就是连接中），
   另加「本机不可用」（移动端 / 未接通类型）。徽标文案在 `ExtensionStatus.label` 一处定义。
4. **会话侧入口做在「会话更多操作 → 扩展应用工具」**（勾选直接写 `session.tools`），
   输入栏的「扩展 n」胶囊挪到 E2 —— 一期不动 `InputArea` 的构造签名，避免波及既有测试。
5. **`mcp.json` 导入向导（含明文密钥提取）与导出脱敏弹窗**属 E2；E1 只做了「导出定义」
   （已保证不含任何值）与「密钥泄漏自检」。
6. **图片结果降级成一行说明**（`[图片内容 image/png：本版本未内联…]`），图像通道属 E3。
7. 设计里「详情页显示残留进程数」E1 **未做**（只记 PID 与断开动作），属 E2 收尾项。

验收对照（§12）：①–⑤、⑦ 已具备（⑤⑦ 由 `test/extension_hub_test.dart` 与
`test/extensions_page_test.dart` 覆盖到「值不进定义文件 / 不进 schema / 结果被脱敏」），
⑥「泄漏自检」按钮在详情页状态条上，⑧ 缺密钥时工具不注入且失败卡给「去配置」在会话里未做
（E2 与输入栏胶囊同批）。

---

## 15. E2 / E3 实现状态与偏差（2026-12-10）

E2（远程 MCP + mcp.json 导入 + 导出脱敏确认）与 E3（HTTP API 封装 + 图片结果 + 会话级临时停用 +
调用统计）已落地，**版号未动**（仍 0.10.0+1）。

**新增 / 改动的落点**

- **模型**：`ExtensionApp` 增 `url` / `headers`；`ExtensionToolState` 增 `httpMethod` /
  `urlTemplate` / `params`（`HttpParamSpec`：name / location(path|query|body) / type / required /
  enum / description）/ `bodyTemplate`（MCP 工具这些字段恒为默认值，旧文件字节不变）。
- **纯逻辑**：`lib/models/extension_http.dart`（`httpToolInputSchema` / `effectiveToolSchema` /
  `httpHostAllowlist` / `resolveHttpHeaders` / `buildHttpRequestSpec` / `HttpApiException`）；
  `lib/models/mcp_config_import.dart`（`parseMcpJson` / `McpImportEntry` / `McpImportSecret` /
  `snakeUpper` / `sanitizeVarName`）。
- **运行时** `lib/agent/mcp/extension_hub.dart`：`sessionFor` 按 kind 分派（stdio / 远程）；
  远程用 `openRemoteSession`（Streamable HTTP 优先 → 失败回落 legacy SSE）；
  HTTP 封装**不走连接**（`_callHttp`：`package:http` 发请求、结果脱敏、非 2xx 记失败）；
  `buildTools(sessionId:)` 过滤**会话级临时停用**（`setSessionToolDisabled`，只在内存）；
  `ExtensionToolBundle` 增 image outbox（`addImages` / `takeImages`）。
- **图像通道**：`AgentEngine` 把 `extBundle.takeImages()` 的 base64 图转成 `MessageAttachment`
  交给 `_attachToolImage(..., extra:)`，与路径图片一起进 `_storeAttachments`（沙箱
  `attachments/<msgId>-N.<ext>`，受 `maxAttachmentBytes` 上限约束）；工具文本只留
  `[图片内容 …：已作为图像附件附带 N 张]`。
- **UI**：`extensions_page.dart` —— 三类型表单（stdio 命令/参数/env/cwd；远程 URL + 请求头；
  HTTP 封装：服务地址 + 请求头 + 接口卡（method / URL 模板 / 参数表 / body 模板 / 启用）+ 只读
  「允许的主机」）；AppBar「导入 ▾ → 从 MCP 配置导入（mcp.json）」向导（粘贴或选文件 → 解析 →
  逐条勾选 + 「提取明文密钥为槽位」开关（默认开）→ 导入）；导出前确认弹窗（明说 N 个密钥槽位
  不会导出）；HTTP 封装的详情工具区把「同步工具清单」换成「编辑接口」；
  `lib/ui/widgets/session_extensions_pill.dart` —— 输入栏「扩展 n」胶囊（点开 = 本会话启用的扩展
  + 逐扩展会话级临时停用开关）+ 缺密钥「去配置」卡片（`ExtensionsPage(initialSelectedId:)` 直达）。

**与本文档的偏差 / 未做**

1. **远程 MCP 的传输顺序**：先 Streamable HTTP，握手失败才回落 legacy SSE（文档写「HTTP/SSE」）。
   SDK 的 SSE transport 已标 deprecated，只在回落里用。
2. **HTTP 封装的参数位置只支持 path / query / body**（文档 §4.5 也是这三个；鉴权头走扩展级
   `headers`，不是每接口参数）。
3. **P10 的「固定值回落」**用 `bodyTemplate`（JSON 对象字符串，支持 `${VAR}`）+ 模型填的 body
   参数合并实现；模型填同名键会覆盖模板里的键。
4. **「残留进程检出与清理」仍未做**：`mcp_dart` 不暴露子进程 pid，本轮没有自建 pid 记账
   （启动时探活 / 清理面板一律没做）；状态条只在会话层给了 pid 的假会话里显示 PID。
5. **工具调用的「结果体积按工具调」**仍沿用 `ToolRegistry` 全局 24k（未加 per-tool 上限 UI）。
6. HTTP 封装的响应体按 20000 字符截断（在 `_callHttp` 内），没有做 JSONPath 抽取。
7. 调用统计只记「累计调用次数」（`ExtensionToolState.calls`，随 apps.json 落盘）+ 最近 12 条
   内存日志，没有按天统计 / 导出。

### 15.1 补（同日）：从「给 Agent 的接入文档」创建 HTTP API 封装 + 二进制响应

- **入口**：扩展页「导入 ▾ → 从接口文档创建（HTTP API 封装）」；HTTP API 封装编辑器里的
  「从接口文档解析填充（给 Agent 的那份说明）」。
- **纯逻辑** `lib/models/http_api_doc_import.dart`（`parseHttpApiDoc`）：从人话接入文档里提
  名称（`「…」`）/ 应用地址 / API Key 与鉴权 Header（`X-API-Key` / `Authorization: Bearer`）
  / 端点（`GET|POST|… + URL`，含 `- 说明：METHOD URL` 与 `第一步（必做）：` 形态）；
  同源 URL 改写为相对模板、异源保留绝对地址；`{param}` 自动生成 path / query 参数；
  `body: {…}` 示例 JSON 生成 body 参数（`<占位>` 变成参数说明）；工具名从路径生成并去重
  （`/admin/q/{slug}/export` → `admin_q_slug_export`）；URL 里若写了明文 key 换成 `${VAR}`。
  明文密钥**不进定义**：值放 `HttpDocSecret`，调用侧写进保管库；导入的工具按 P4 **默认不启用**。
- **二进制响应**（`ExtensionHub._callHttp`）：响应是非文本 Content-Type（xlsx / png / pdf /
  octet-stream…）且 2xx 时，不硬解成文本，存进 `<sandbox>/downloads/<tool>-<ts>.<ext>` 并
  回 `[已保存二进制响应 <type>：downloads/…（N 字节）]`，模型可用 `read_file` / `attach_image`。
  文本类判据用精确/后缀匹配（Office MIME 含 `openxmlformats`，用 `contains('xml')` 会误判）。

### 15.2 补（同日）：输入栏「扩展应用」复选按钮（取代「扩展 n」胶囊）

- 会话输入栏下部（`InputArea.afterMode` 槽位）固定显示「扩展应用」（已激活 n 个时显示
  「扩展应用 n」并高亮；没有任何已启用扩展时隐藏）。
- 点开弹层列出**所有已启用的扩展**，逐个 Checkbox **复选**：勾选 = 把该扩展当前启用的工具
  （`offeredModelToolNames`）全部写进 `session.tools`，取消 = 全部移除并落盘（写盘串行队列，
  连续快点不丢）；`<tools>` 仍是唯一裁剪依据。无可用工具（没勾工具 / 缺密钥 / 配置不全 /
  移动端 stdio）的扩展 Checkbox 禁用或红字说明 + 「去配置」。
- 已激活的行右侧保留「临时停用 / 恢复」（会话级、只在进程内存里，不写 XML）。
- 按单个工具勾选仍是会话「更多操作 → 扩展应用工具」。

### 15.3 补（同日）：HTTP 封装的「怎么用」也告诉模型 + 全部工具说明弹窗

- **LLM 得到什么**：每个 HTTP 接口注册成一个工具，发给模型的 `description` 由纯函数
  `extensionToolModelDescription`（`lib/models/extension_app.dart`）统一生成，内容 =
  `HTTP <METHOD> <URL 模板>` + 固定 body 模板（如有）+ 工具说明 + 扩展的「使用说明」+
  鉴权声明（`鉴权由宿主注入，不要在参数里提供密钥`）；参数用 `effectiveToolSchema` 生成的
  JSON Schema（类型 / 必填 / 枚举 / 描述），鉴权字段仍被 `stripSecretFields` 剔除。
  URL 模板里的 `${VAR}` 只出现名字、没有值；说明整体再过 `redactSecrets`。
- **新增 `ExtensionApp.guide`**（字段 `guide`，编辑器「使用说明 / 典型流程」输入框）：
  会拼进每个工具的说明发给模型（500 字截断，见 `kExtGuideMaxChars`）。从接入文档导入时自动
  抽「典型流程 / 使用流程 / 使用说明」段落填进来（`parseHttpApiDoc` 的 `guide`）。
- **弹窗**：扩展详情「工具」小节头部的 { } 图标（`ext-tools-spec-all`）→
  「发给 Agent 的工具说明」：使用说明（顶部一次）+ 每个工具的模型名 / description / JSON Schema /
  剔除字段说明；逐工具按钮 `tool-spec-<model>` 与它共用同一份正文组件 `_ToolSpecBody`。
  两者显示的都是「模型真正收到的文本」（同一函数），并已把回显的密钥脱敏。
