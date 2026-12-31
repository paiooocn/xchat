# XChat 功能点全清单（供其他框架/语言重写参考）

> 基于 Flutter 实现的跨平台 **LLM Agent GUI**（Android / iOS / macOS / Windows / Linux）。
> 本文按「数据层 → LLM 层 → Agent 层 → 会话功能 → 搜索/WebView → UI → 设置 → 平台差异」梳理全部功能点，
> 与框架无关，可直接作为重写的需求规格。设计动机与决策见 `DESIGN.md`。

---

## 0. 总览

| 维度 | 内容 |
| --- | --- |
| 形态 | 原生 GUI（非 WebView 壳）的 LLM Agent 客户端 |
| 协议 | OpenAI 兼容 API（另含 Anthropic / Gemini 适配层，见 §4） |
| Agent | ReAct 循环（模型 → 工具 → 模型…），带工具次数预算与自动续判 |
| 持久化 | 本地文件：会话为 XML（CDATA），配置为 JSON，目录 `Documents/XChat/` |
| 特色 | 思考链双模式显示/回发、Token 统计、沙箱工具、隐藏 WebView 搜索与脚本提取、多会话并行 |

---

## 1. 数据层 / 持久化

### 1.1 目录布局

```
Documents/XChat/                  # 数据根（AppPaths）
  config.json                     # 全局配置（见 §8）
  agents/                         # 本地智能体状态及内部 XML，不参与普通索引和同步
  index.json                      # 会话/项目目录索引（见 §1.5）
  models_dev.json                 # models.dev 目录缓存
  expertises.json                 # AI专长用户改动（内置库 ⊕ 本文件；删除墓碑）
  sessions/                       # 默认沙箱：<uuid>.xml
  projects/<id>.xml               # 项目定义
  projects/<id>/                  # 项目默认工作目录（项目内会话的沙箱）
  projects/<id>/.memory/          # 项目记忆索引（README/STATE/ARCHITECTURE/GOTCHAS/MAP/PROMPT）
  templates/                      # 会话模板 <id>.xml
  notes/<id>.md                   # Markdown 笔记（front-matter + 正文）
  scripts/                        # 页面解析脚本 <id>.json
  attachments/                    # （会话级：<sandbox>/attachments/）
  logs/                           # 诊断日志；logs/webview/（SERP 落盘、paging.log）
```

- 首次启动自动建目录；Android 用 App 私有目录（可申请外部存储迁移到
  `{外部存储}/com.yimo.xchat/data`，未授权回退私有目录；设置页可查看/迁移）。
- 所有写盘**原子性**：先写 `.tmp` 再 rename。

### 1.2 会话 XML 格式（核心契约）

- 根元素 `chat`，属性 `sandbox` = 会话文件所在目录；文件名 = 会话 UUID。
- 文本一律 **CDATA**，不做实体转义；属性值（id、usage 数值等）用普通属性。
- 结构（详见 DESIGN.md §6）：

```xml
<chat sandbox=".../sessions" kind="task">   <!-- kind 仅任务式会话写；普通会话不写 -->
  <meta>
    <id/><created_at/><updated_at/>
    <tool_calls/><tool_calls_limit/>
    <params><temperature/><top_p/><max_tokens/><thinking/><reasoning_effort/><reasoning_budget/></params>
  </meta>
  <tasks>                      <!-- 仅任务式会话：任务项清单 -->
    <task id="…" done="true|false"><title/><content/></task>
  </tasks>
  <title/><tags/>              <!-- tags 逗号分隔 -->
  <provider/><model/><thinking_reply_mode/>
  <tools><tool/><tool/>…</tools>
  <system input="…" output="…" cache="…" context="…">   <!-- 累计 usage -->
    <content/>
  </system>
  <user id="…" task_id="…"><content/><attachments>…</attachments></user>
  <assistant id="…" task_id="…" input="…" output="…" cache="…">   <!-- 单次 usage -->
    <reasoning mode="reasoning_content|think_tag"><![CDATA[…]]></reasoning>
    <content/>
    <tool_calls><tool_call id="…" name="…"><arguments/></tool_call></tool_calls>
  </assistant>
  <tool id="…" task_id="…" tool_call_id="…" name="…" error="true|false"><content/></tool>
</chat>
```

- `task_id` = 该消息归属的任务项 id（任务式会话）。**同一次 turn 产生的 user/assistant/tool
  消息带同一个 task_id**，`system` 永不带。它只影响**显示**，不影响发给模型的历史。

- 读写规则：数值属性缺失视为 `null`（不写 0）；未知元素忽略；空 `<system>` 保留（承载累计 usage）。
- 会话 JSON 模型字段：`id / sandbox / created_at / updated_at / tool_calls / tool_calls_limit /
  title / tags / provider / model / params / thinking_reply_mode / tools / messages[]`；
  消息字段：`role(system|user|assistant|tool) / id / content / reasoning(+mode) /
  tool_calls[{id,name,arguments}] / tool_call_id / name / is_error / usage / attachments /
  task_id`；会话字段另有 `kind(normal|task)` 与 `tasks[{id,title,content,done}]`。

### 1.3 模板 XML / 项目 XML

- 模板：与会话同构但无 messages（或含预置 system/few-shot），含名称、说明、provider/model、
  params、tools、tool_calls_limit、system prompt、thinking_reply_mode、标签；
  系统提示词支持两种互斥配置：`prompt_mode=text`（手动文本，`manual_prompt`）或
  `prompt_mode=expertise`（已选专长 id 列表 `expertise_ids`，保存时按专长库 sort 组合进
  `system_prompt`）。
- 项目：`id / name / description / sandbox / created_at / updated_at / provider / model / system_prompt / memory_enabled / tags / archived_at`。
  `memory_enabled` 是**三态**：缺省（老项目，从未设置）= `null` → 只有 `.memory/` 目录已存在
  才按「已启用」自愈，老项目行为不变；显式 `true`/`false` 遵从用户意图（显式关掉的项目即使
  目录还在也不注入协议）。

### 1.4 Token usage 口径

- `TokenUsage{ input, output, cache }`；`context = 最近一次 input+output`。
- **单次**写在 `assistant` 属性；**累计**写在 `system` 属性（input/output/cache 之和 + context）。
- 每次收到 usage：累加 system、更新 context、`updated_at=now`、原子写盘。
- 未上报的项留空（null），不写 0。

### 1.5 目录索引 index.json

- 四桶目录：`sessions / projects / archivedSessions / archivedProjects`（含标题、标签、
  时间、provider/model 等摘要），供列表/筛选/归档查询，避免逐个解析 XML。
- 会话条目还带 `kind` 与 `task_count / task_done_count`（任务式会话的进度徽标）；任务项
  标题本身不进索引，打开会话时读 XML。版本号 **5**（缺 `kind` 的旧索引、
  缺 `notes` 桶的旧索引都会重建）。
- **第五桶 `notes`**（版本号 **5**）：Markdown 笔记的摘要（id/title/tags/
  created_at/updated_at/pinned/archived_at/preview）；归档笔记也在这一桶里，
  用 `archived_at` 区分。索引里**不放正文**。
- 每次加载与磁盘目录比对（按 id 集合），文件变动则透明重建；损坏文件跳过不阻塞。

### 1.6 会话归档

- 会话与项目均支持**归档**（`archived_at` 时间戳），归档后从活动列表移入归档页，可恢复/彻底删除。
- **会话归档**：在全局会话或项目会话行，点击「更多」左侧的归档按钮即可归档，6 秒内可点击通知里的「撤销」恢复。运行中的会话无法归档。
- 归档页分两个 Tab：
  - **归档·全局** —— 不属于任何项目的归档会话（平铺列表，可恢复/删除）；
  - **归档·项目** —— 以项目为父项分组，父项默认折叠，展开后子项是该项目的归档会话
    （可恢复/删除）；父项行还提供「恢复项目 / 删除项目」。
- 父项出现的条件：**项目自身已归档** 或 **其下有归档会话**。
- 父项的说明徽标（`ArchiveBadge`，见 `models/archive_group.dart`）：
  - **全部** —— 项目自身已归档 **且** 其会话全部已归档；
  - **部分** —— 有归档会话，但不满足「全部」；
  - 无归档会话（或项目没有会话）→ 不显示徽标。
- **级联**：归档项目 ⇒ 其下全部会话一并归档；恢复项目 ⇒ 其下全部会话（含此前单独归档的）
  一并恢复（`AppState.setProjectArchived`）。
- **删除项目 ⇒ 连同其下会话一并删除**（原语义是「脱离项目保留为独立会话」，已改）；
  需两次确认，第一次明示「N 个会话会一并删除」，第二次为最终确认。
  项目的工作目录**不删除**，而是重命名为 `_rec_<原名>`（同名再加 `_2`/`_3`…）保留可找回。

---

## 2. 核心数据模型

| 模型 | 字段 / 说明 |
| --- | --- |
| `Session` | 见 §1.2；含 clone 系列的切片逻辑（到 system / 到首个 user / 到首轮结束 / 全量）；`kind`(normal\|task) 与 `tasks[]` 决定会话形态 |
| `SessionMessage` | role/id/content/reasoning(+mode)/toolCalls/tool_call_id/name/is_error/usage/attachments/**taskId（归属任务项，仅显示用）** |
| `TaskItem` | id / title / content / done；`displayTitle`（标题回落到内容首行）、`promptText`（开始任务时的首条 user 消息，**纯内容**）、`anchorTitle`（出站锚用的标题，无标题时回落内容首行）、`parseTaskMarkdown()` 按 `## 标题` 切分批量导入 |
| `SessionParams` | temperature / top_p / max_tokens / thinking(auto\|on\|off) / reasoning_effort / reasoning_budget |
| `ProviderConfig` | id/name/preset/baseUrl/apiKey/headers/reasoning_source/reasoning_style/ thinking_reply_mode/contextWindow/max_output_tokens/**max_output_tokens_by_effort（按思考档位：`low:1280/medium:2560/high:3840/xhigh:5120`，未命中的档位=不限制）**/use_max_completion_tokens/models[]/modelSpecs{} |
| `ModelSpec` | 每模型：contextWindow / maxOutputTokens / reasoning / toolCall / status |
| `SessionTemplate` | 模板字段（§1.3） |
| `Project` | 项目字段（§1.3） |
| `AppConfig` | 全局配置（§8） |
| `MessageAttachment` | mimeType/name/path（沙箱相对）或 base64 data；支持 png/jpg/jpeg/webp/gif/bmp |
| `SearchEngineConfig` | id/name/enabled/urlTemplate({query} 占位)/ready_selector/item_selector/ title_selector/link_selector/snippet_selector/next_selector/pages(1–10)/priority |
| `ProxyConfig` | http_proxy / https_proxy / no_proxy（可仅对 http_fetch 生效） |
| `ExtractScript` | 页面解析脚本（§6.3）+ `UrlMatcher`（url_pattern 正则 > 精确 host > host 后缀，同分比 priority） |
| `CatalogIndex` | index.json 的五桶目录（§1.5） |
| `Note` / `NoteSummary` | Markdown 笔记：id/title/tags/created_at/updated_at/pinned/archived_at/body（+ `extra` 保留未知 front-matter key）；`NoteSummary` 无正文，只有摘要 + preview |

---

## 3. LLM 层

### 3.1 客户端能力（vendor 包 `llm_api`）

- OpenAI 兼容**流式**（SSE）对话 + 工具调用（function calling）+ usage 采集
  （`stream_options.include_usage`）。
- 三 provider 适配：`openai_compatible` / `anthropic` / `gemini`；预设（presets）含
  openai / deepseek / moonshot / zhipu / mimo / minimax / qwen / openrouter / ollama /
  groq / mistral / siliconflow / together / xai / gemini / anthropic / local。
- `ChatStreamAggregator`：把流式 delta 聚合成完整消息（含 tool_calls 增量、
  重复片段只补缺不重复追加）。
- 思考归一化 `ReasoningRouter`：`reasoning_content` 字段与正文内联 `<think>…</think>`
  两种来源统一产出 `ReasoningDelta`；`ThinkTagParser` 负责内联标签解析/剥离。
- `CancelToken` 取消；`ToolRegistry`（含结果截断上限，默认 24k 字符）；
  错误模型（网络/协议/限流）；MockTransport 测试桩。
- 请求规整：assistant{tool_calls} 后必须紧跟对应 tool 结果；丢弃孤立 tool。

### 3.2 思考回发（OutboundAdapter）

- 规则：会话开启思考（`thinking != off`）即回发历史思考；形态由
  `thinking_reply_mode`（auto|reasoning_content|think_tag）+ provider 预设决定：
  - `reasoning_content`：assistant 消息带 `reasoning_content` 字段回传；
  - `think_tag`：思考包成 `<think>…</think>` 拼在 content 前；
  - `auto`：按预设推导（deepseek/kimi/glm/mimo→字段；minimax→think_tag）。
- `thinking=off` 时回发空。

### 3.3 LLM 工厂与辅助

- `createProvider(ProviderConfig)` → llm_api provider（含 baseUrl 归一化补 `/v1`、
  自定义 headers、代理注入）。
- **会话自动命名**：取首轮对话（首条 user + 其后 assistant，截 2000 字）让模型生成
  ≤20 字中文标题（temperature 0.3，maxTokens 64），清洗装饰符后截 30 字。两种触发：
  按首条 user 命名 / 按当前内容命名。
- **会话压缩**：把 user/assistant 转写稿 + 用户选择的压缩提示词 + 固定框架指令发给模型，
  流式产出 Markdown 上下文摘要；落盘为「摘要 handoff + 后续对话」的新会话形态
  （摘要作为此前全部上下文）。内置 3 条预置压缩提示词（可维护、可自定义）。
- **系统提示词生成器**（模板向导用）：按场景类别（商业/办公/生活/编程/旅游）+ 用途描述
  流式生成 system prompt；支持按修改指令**迭代改写**（refine）。

---

## 4. Agent 引擎

### 4.1 ReAct 主循环

1. 发送（追加 user 或复用历史编辑重发）→ 构建 messages（system + 历史 + 工具定义，经 OutboundAdapter）。
2. 流式请求，事件流：`RoundStarted / ReasoningDelta / ContentDelta / ToolCallStarted /
   ToolCallArgumentsDelta / ToolResult / AssistantCompleted / ContinueDecision /
   UsageUpdated / Error / Finished / Stopped`。
3. 输出含 tool_calls → 执行工具（带审批）→ 写 `<tool>` 结果 → 回到 2；
   无 tool_calls → 结束。
- 每轮结束原子写盘；错误上抛事件，保留已生成内容。
- **停止**：CancelToken 取消，保留内容正常落盘；挂起的审批请求自动按「拒绝」丢弃。

### 4.2 工具次数预算与自动续判 ★

- 会话级 `tool_calls_limit`（0=不限）；`meta.tool_calls` 始终**累计**如实记录。
- 上限作用于**每个续判周期**（运行时 budgetRound 计数）。
- 达到上限 → 自动追加一条用户侧消息（模板可配，`{n}` 累计次数 / `{limit}` 本轮上限占位），
  请求**仍携带工具定义**，由模型自判：直接答复（结束）或继续调工具（预算重置新一轮）。
- 续判模式三选一（设置项）：模型自判（默认）/ 询问用户 / 直接结束。
- **默认续判文案**：`本轮对话已累计调用工具 {n} 次，若任务已完成请直接输出最终答复，不要再调用工具；若任务仍需继续，请发起对话继续调用工具。`
  设置页可编辑（`{n}` = 累计次数），并有「设为默认自动续判提示词」按钮 —— 升级前生成的 `config.json`
  里仍是旧文案，不会自动覆盖，需要用户自己点一下同步。
- 另有 `maxToolCallsPerTurn`（单轮硬上限，0=由预算推导）。

### 4.3 执行模式与审批 ★

- 会话执行模式 `AgentMode`：**普通(1) / 自动(2) / 托管(3)**（会话上持久化，可切换）。
- 每个工具配置审批等级 0..3；需要审批 ⇔ `mode值 <= 等级`：
  0=从不审批；1=仅普通模式审批；2=普通/自动审批；3=总是审批。
- 默认等级：只读/网络类 0；webview 脚本挂载/卸载 1；write_file/edit_file 2；
  shell **未登记命令 2**（可在工具管理设为 3）。
- **全局审批中心**（跨会话队列）：多会话并行时审批请求不随面板切换丢失；
  列出所有挂起请求（会话标题/工具/参数/原因），允许/拒绝；会话停止或删除时批量丢弃。
- 审批弹窗展示「为何要审批」（如 shell 命中哪级名单），可附带一键将命令加入名单放宽。

### 4.4 附件链路（图片 / 文件路径）

- **入口**：输入区「附件」按钮（任意类型）、把文件从文件管理器**拖到对话主区**
  （`FileDropZone` + `desktop_drop`），两者共用 `lib/data/attachment_intake.dart`
  的 `collectAttachments`。
- **两类体积上限**（设置页可改）：图片 `maxAttachmentBytes`（默认 5MB，硬顶 64MB，
  以 base64 内联进请求体）；非图片 `maxFileAttachmentBytes`（默认 25MB，硬顶 512MB，
  只落盘不内联）。0 = 不限。
- 沙箱内文件直接引用。沙箱外图片复制到 `attachments/<id>-<n>.<ext>`，其他文件
  复制到 `externals/`，保留原文件名，同名时依次使用 `报告 (1).pdf`、`报告 (2).pdf`。
- 会话 XML 用 `<attachments><attachment>` 存图片引用，用 `<files><file>` 存文件引用。
  打开旧会话时自动纠正误标的图片并将普通文件转为文件引用。
  旧 `attachments/` 下的非图片文件复制至 `externals/`，优先恢复原名，提取文本保留真实后缀。
  校验副本后写回 XML。仅在本地会话扫描未发现引用且内容仍一致时清理旧自动命名文件。
  复制失败或文件缺失时保留路径，下次打开重试。同步、索引扫描不触发迁移。
- 图片作为多模态输入发送。其他文件只发送沙箱相对路径，Agent 可按需调用工具读取。
  未启用工具时，模型只能看到路径。附件导入保留 Office 原文件，资源预览仍可提取正文。
- Agent 侧：工具结果中检测 `attach_image` / `read_file` 读图，二次校验后挂到该 tool 消息。

---

## 5. 工具系统（Agent 可调用）

### 5.1 内置工具清单

| 工具 | 参数 | 说明 |
| --- | --- | --- |
| `read_file` | paths[], path, max_chars, start_line, end_line, offset, max_total_chars | 读文件（限沙箱；图片返回图像）。**支持批量**（≤20 个文件，按序分节返回）；`max_chars` 是每文件上限，超出截断并给出 `offset`/`start_line` 续读参数 |
| `write_file` | files[{path,content}], path, content | 覆盖写，自动建父目录。**支持批量**（≤20 项，合计 4M 字符预算） |
| `edit_file` | edits[{path,old_string,new_string,replace_all}], path, old_string, new_string, replace_all | 精确字符串替换。**支持批量**（≤20 项，同文件多次编辑按序生效） |
| `mv_file` | moves[{source,destination,overwrite}], source, destination, overwrite | 沙箱内移动/改名。**支持批量**（≤20 项，单项失败不影响其余，不整体回滚） |
| `list_dir` | path | 列目录 |
| `glob` | pattern, max_results | glob 匹配文件 |
| `shell` | command, timeout_seconds | 执行命令，工作目录=沙箱（桌面端；需启用+审批） |
| `attach_image` | path | 沙箱内图片附加到对话（下一轮可见） |
| `http_fetch` | url, max_chars | GET 抓取 URL，HTML 转纯文本（可走代理） |
| `web_search` | query, engine, max_results, pages | 隐藏 WebView 搜索（§6），可指定引擎、多页聚合 |
| `datetime` | — | 本地 + UTC 当前时间 |
| `webview_fetch` | url, mode(text\|html\|outline), selector, wait_selector, max_chars | 真正的离屏 WebView；默认读取渲染可见正文，返最终 URL 和完整 JSON，失败不输出旧页。见 [真实网页读取](docs/WEBVIEW_FETCH.md) |
| `webview_extract` | url, script_id 或 inline script, max_results | 按脚本提取结构化结果（验证脚本） |
| `webview_script_mount` | script(JSON) | 挂载/更新解析脚本（持久化，需审批） |
| `webview_script_list` | — | 列出脚本 |
| `webview_script_unmount` | script_id | 卸载（内置脚本仅禁用，需审批） |

- 工具按会话 `tools` 字段启用；结果过长截断（默认 24k 字符）。
- 每个工具结果写独立 `<tool>` 元素。
- **文件类工具支持批量**（`read_file` / `write_file` / `edit_file` / `mv_file`）：
  批量上限 `kToolMaxBatchItems = 20`（超过直接 ERROR，**不静默截断**）；单项参数
  （`path` / `path+content` / `source+destination` …）保持旧的单次行为。批量结果按
  `=== 路径 ===` 分节，末尾 `summary: N ok, N failed, N skipped`；单项失败内联
  `ERROR:`，不影响其余项，**不整体回滚**。`read_file` 另有合计字符预算
  `kReadFileMaxTotalChars = 200000`，超出预算的项标记 `SKIPPED`（请分批再读）。
- **大文件读取**：`read_file` 的 `max_chars` 是**每文件**上限（默认 200000），超长会
  截断并在尾注给续读参数（`offset=<字符>` 或 `start_line` / `end_line` 行范围，仅单文件
  可用）。`read_file` 在 `ToolRegistry.resultCharacterLimits` 里单独放开到
  `kReadFileMaxResultChars = 240000`，否则会被 registry 默认的 24k 字符上限吞掉
  （这正是「20K 以上的文件读不全」的根因）。
- 批量 `read_file` 里含图片时，引擎逐张附加（`toolImagePaths` 解析 `paths` + `path`）；
  部分图片校验失败只作提示追加在正文后，不替换正文。

### 5.2 沙箱安全

- 文件工具仅可访问会话 sandbox 及子目录：`PathGuard` 做 realpath 前缀校验，
  拦截 `..` 与符号链接逃逸（抛 `SandboxViolation`）。
- `shell` 默认关闭（需显式开启）；见 §5.3 命令分级。

### 5.3 Shell 命令策略（正则名单）★

- 三条名单（每条为不区分大小写的**正则**，对每个子命令匹配；非法正则退化为子串匹配）：
  - **F级（deny）**：永不执行（如 sudo/su/mkfs/fdisk/shutdown/dd/`rm -rf /`/fork bomb）；
  - **2级**：高危副作用（rm/mv/cp/kill/chmod/tar/unzip…）→ 审批等级 2；
  - **1级**：日常副作用（git/npm/pip/cargo/make/docker/curl…）→ 审批等级 1；
  - 未命中 → **未登记命令的基础等级**：shell 默认 2 级，可在「工具管理 → ⓘ」设为 3 级。
  - **当轮临时提级**：用户消息里出现「清理 / 删除 + 文件 / 文件夹 / 目录 / 邮件 / 邮箱」
    类字样时（`isCleanupDeleteTask`），若基础等级是 2，则该轮**未登记命令**临时按
    3 级审批（命中 1级/2级名单的命令仍按各自名单等级）。
    实现：`AppConfig.shellBaseLevelFor(本轮用户消息)` 由 `SessionController`
    （`send` 用新文本、`resend` 用本轮最后一条 user 消息）算好后作为
    `AgentEngine.shellBaseLevelOverride` 传入；`_run` 结束即清空，所以
    **该轮结束、用户能再次发送消息时就回到配置的 2 级**（不写回配置、不落盘，
    同一轮内的工具往返与预算续判仍算这一轮）。
  - **发送前提级确认**（`needsShellEscalationPrompt` / `confirmShellEscalationIfNeeded`）：
    命中上述字样且基础等级仍是 2 时，**发送前**弹**红色**警告框「高危操作提示」
    （红底红边 + 警告图标 + error 色文字），说明这类任务需在 3 级 shell 下执行；
    「确认并发送」→ 照常发送（该轮按 3 级）；「取消」→ 不发送、输入框保留草稿。
    基础等级为 3 时不弹（本来就要逐条审批）。**拦截的入口**：会话输入栏、首页欢迎页、
    以及重发类操作 —— 错误「重试」、编辑最近一条用户消息后「保存并重发」、任务的
    「立即发送」（判定文本分别取：本轮最后一条 user 消息 / 编辑后的新文本 / 任务内容）。
    例外：「自动执行」队列里逐个任务的 resend 不弹（后台成批跑，见遗留）。
- **复合命令逐段判定**（`splitShellSegments`）：`&&` `||` `;` `|` `&` 换行切分成子命令
  （重定向 `>&`/`<&` 不算分隔符），每段各自分类后取**最严**：任一段被 F 级拒绝则整条
  拒绝，否则取各段 level 的最大值。所以 `rm x && ls` 里被 1 级名单登记过的 `ls` **不会**
  把整条压低到 1 级，未登记的 `rm` 段仍按 base（默认 2 级 / 提级轮 3 级）算。
- 单段命令的优先级：F > 2 > 1 > base；**任一名单为空 ⇒ shell 工具整体禁用**。
- **fail-closed**：需要审批却没有审批入口（`AgentEngine.onApproval == null`，例如
  没接审批中心的后台轮次）时**不执行**该工具，返回错误说明 —— 不静默放行。
- **注意「未登记」的口径**：只有未命中 1级/2级/F级任何名单的命令才走基础等级；
  默认 2 级名单本身就含 `\brm\b` / `\bmv\b` / `\bcp\b` 等，若想让 `rm` 走
  「未登记 → 2 级 → 任务提级」，必须把该条目从 2 级名单删掉。debug 版每次 shell
  调用会打一行 `[shell] level=… match=level2|level1|base base=… mode=… 需/免审批`，
  据此可判定等级来源。
- 名单可在「工具管理」页编辑，支持一键应用默认名单、导入/导出 JSON。
- **会话顶部指示**：主区标题栏「工具 n/上限」前显示未登记命令的**当前生效**等级
  （2 级 `gpp_maybe` / 3 级 `gpp_good`）。图标与会话同步：在红色提级框里点
  「确认并发送」后本轮立刻变 3 级图标，本轮结束、用户又能发送新消息时回到 2 级；
  悬停（移动端长按）给出说明（提级中会注明「本轮已临时提到 3 级」）与改法。

---

## 6. 隐藏 WebView 搜索与脚本提取

### 6.1 动机与通道

- 直连搜索引擎被反爬（TLS 指纹等），headless Chromium 也被检测，故搜索**只走隐藏
  WebView**（真实浏览器环境，离屏会话 OffscreenWebViewSession）。
- 跨平台：Android/iOS/macOS/Windows 系统 WebView；Linux 用 WebKitGTK 4.1
  （构建依赖 `libwebkit2gtk-4.1-dev`）。
- 三层取数：L1 HTTP 模拟（http_fetch 用）→ L2 headless Chromium → L3 隐藏 WebView
  （搜索专用）；L3 不可用时回退。

### 6.2 搜索流程

- 默认按配置顺序尝试已启用的引擎。指定 `engine` 时只用该 ID 对应的引擎，保留原词。
  例如 `{"engine":"bing","query":"2027年春节海边旅行推荐","pages":1,"max_results":10}`。
- 标准 Bing 搜索在 WebView 中提交首页搜索表单，核对每页的查询词。开启相关性过滤时，
  首页为空或整页无匹配会用原词再搜一次。通过检查的页面按原有顺序保留网页结果。
  WebView 使用独立会话，结果可能与已登录的浏览器不同。
- 流程：加载引擎 SERP URL（URL 模板 `{query}` 占位）→ 等 `ready_selector` 出现 →
  按脚本/选择器解析条目（title/url/snippet）→ 过滤链：跳转链接解包、去重、相关性过滤
  （SearchFilter）、按 max_results 截断。
- **多页聚合**：按 `next_selector` 翻页，跨页 URL 去重合并；页数取值
  （参数 > 引擎配置，1–10）；缺下一页或某页无新增即提前结束，结果附诊断 notes。
- **翻页验证式触发**（非假定）：①鼠标事件序列（mousedown/mouseup/click，让站点 JS 补
  上下文）→ ②页内 `location.assign(href)` → ③Dart 侧 loadRequest；每轮必须等**结果集
  真变化**才算前进；「白跑一轮」属正常（引擎会重写 pager href），最多重试 3 轮后报因。
- 翻页诊断追加到 `logs/webview/paging.log`；提取为空时页面 HTML 落盘
  `logs/webview/last.html`。Bing 诊断与搜索使用相同的表单和 WebView 设置。
- 脚本求值须用 `runJavaScriptReturningResult`（不能用 callAsyncJavaScript，会丢 IIFE 返回值）。

### 6.3 解析脚本注册表（ScriptRegistry）

- 两源合并按 URL 匹配选脚本：内置 `assets/scripts/*.json`（google/bing/duckduckgo/
  baidu/sogou）+ 用户/Agent 写入 `<root>/scripts/<id>.json`（同 id 覆盖内置）。
- 匹配：`url_pattern` 正则 > 精确 host > host 后缀；同分比 `priority`。
- 脚本 JSON 字段：`id/name/created_by(builtin|user|agent)/origin_url/
  match{hosts,path_prefix,url_pattern}/ready_selector/next_selector/priority/enabled/
  created_at/updated_at/body(返回 JSON 字符串的 JS IIFE)`。
- 一次挂载，`web_search` 与 `webview_extract` 共用，重启保留；复用靠 URL 模式（同站不同 query 命中）。

### 6.4 Agent 闭环

`webview_fetch(outline)` → `webview_fetch(html, selector)` → 写脚本 →
`webview_extract` 验证 → `webview_script_mount` 持久化 → 后续搜索/提取自动复用。

### 6.5 手动搜索页（GUI 验证台）

- 选引擎 + 输入关键词，复用与 `web_search` **同一实现**；列表展示标题/URL/摘要。
- 单击条目 → 系统浏览器打开；条目「解析」按钮 → 隐藏 WebView 渲染该 URL 展示文本。
- 开关：相关性过滤 on/off（关=只去重截断，看引擎直出）；完全原始（不去重不筛不截断）。
- 聚合页数设置；翻页诊断提示与 paging.log 记录。

---

## 7. 会话功能

| 功能 | 说明 |
| --- | --- |
| 扩展应用（外部 API / MCP） | 「☰ 更多 → 扩展应用」管理页（列表 + 详情：状态条 / 密钥与环境 / 工具 / 端点与高级 / 最近调用）。一个扩展 = 工具清单 + 环境变量槽位表；真实值只住在 `Platform.environment` 或 `<root>/extensions/vault.json`（0600、不导出、不参与局域网同步），解析顺序 env → 保管库 → 槽位默认值。配置里写 `${VAR}`，**解析不到必需项就直接失败**（不用空串继续请求），且该扩展的工具**不注入会话**。工具名 `<slug>__<tool>` 走同一个 `ToolRegistry` 与 `config.toolApprovals` 审批（扩展默认 2 级），会话裁剪仍只看 `<tools>`（入口：会话页「扩展应用」胶囊 / 会话「更多操作 → 扩展应用工具」；**模板页 / 向导 / 设置页只列内置工具**，不出现扩展应用工具）。密钥不进 schema（`api_key/token/…` 字段剔除、模型传了也丢弃）、不进消息（结果/错误/stderr/审批参数统一脱敏后才落盘）；详情页带「查看发给 Agent 的说明」（逐工具 + **全部工具**一个弹窗，内容与注册给模型的是同一个纯函数 `extensionToolModelDescription`：HTTP 封装的工具会带 `HTTP <METHOD> <URL 模板>`、固定 body 模板、说明、扩展的「使用说明 / 典型流程」与鉴权声明，弹窗里看到什么模型就看到什么；密钥值恒脱敏）与「密钥泄漏自检」（扫会话 XML/日志/定义，只报变量名与位置）。三种类型均已接通：MCP · 本机进程(stdio)（需要 spawn 子进程，移动端标「本机不可用」）、MCP · 远程（Streamable HTTP 失败回落 legacy SSE；URL / Header 支持 `${VAR}`）、HTTP API 封装（每个接口 = 工具名 / method / URL 模板 / 参数表（path·query·body）/ 固定 body 模板；参数类型支持 string·integer·number·boolean·**object·array**（嵌套 body 原样按 JSON 对象/数组发出，模型写成 JSON 字符串也会解析回对象；`body:` 示例里的嵌套对象/数组导入时自动按 object/array 识别）；`{param}` 占位按类型·枚举·必填校验并百分号编码，**host allowlist** 挡「模型改 URL」型 SSRF（I6））。另有：从 `mcp.json` 导入（粘贴或选文件 → 解析 `mcpServers`，env / 参数 / 查询串 / Header 里的明文密钥默认自动提成环境变量槽位，值只进保管库；也容忍 Agent 输出的 Markdown 代码围栏 / 前后解释文字，自动挑出 JSON 块；弹窗两个动作：「导入」只建定义，「导入并部署」= 创建后立即连接 server 同步工具清单并启用全部工具，失败时定义保留并提示到详情页重试）、**给 Agent 的 MCP 配置编写提示词**（本地 stdio / 远程 HTTP-SSE 两个 Tab，`kMcpStdioAgentPrompt` / `kMcpRemoteAgentPrompt`，各自内嵌一份能被 `parseMcpJson` 一次解析成功的示例配置 `kMcpStdioAgentPromptExample` / `kMcpRemoteAgentPromptExample`；入口：扩展页顶栏提示词菜单 + MCP 导入弹窗「查看给 Agent 的编写提示词」）、**给 Agent 的提示词菜单**（扩展页顶栏 `article_outlined` 图标 → HTTP API 接入文档 / 本地 MCP / 远程 MCP / 生成导入提示词的系统提示词）、**生成扩展应用导入提示词的系统提示词**（`kExtensionAgentImportSystemPrompt`，可查看 / 复制：设为会话系统提示词后在会话里描述目标服务，Agent 判定类型并按三种导入格式规范输出一段可直接复制给另一 Agent 的「目标提示词」）、**从给 Agent 的接入文档创建 HTTP API 封装**（「导入 ▾ → 从接口文档创建」或编辑器「从接口文档解析填充」：自动识别应用地址 / 鉴权 Header / 端点（method + URL 模板 + `{param}` 参数 + `body:` 示例 JSON 参数），明文 API Key 提成槽位存保管库、工具默认不启用）、HTTP 封装的**二进制响应**（xlsx / png / pdf 等）存进沙箱 `downloads/` 并回相对路径、**JSON 响应里的图片结果自动下载**（生图接口返回的图片 URL / data URI / `b64_json`：按「图片结果路径」配置或自动识别，host 侧下载进 `downloads/` 并挂成工具消息的图像附件）、**给 Agent 的接口接入文档编写提示词**（扩展页顶栏图标按钮 + 「从接口文档创建」弹窗里的入口：弹窗查看 / 一键复制，`kHttpApiDocAgentPrompt`，内嵌一份能被 `parseHttpApiDoc` 一次解析成功的示例 `kHttpApiDocAgentPromptExample`，复制后发给 Agent 即可让它按格式产出接入文档）、导出前明说「N 个密钥值不会被导出」、MCP 图片结果走图像通道（进沙箱 `attachments/` 作工具消息附件，不再塞 base64 进文本）、会话输入栏下部「扩展应用」按钮（弹层列出所有已启用的扩展，**复选激活**：勾选把该扩展当前启用的工具写进会话 `<tools>`、取消即移除；已激活行可再「临时停用」——只在进程内存里）、缺密钥 / 配置不全时会话内「去配置」卡片、工具表显示逐工具调用次数。MCP 协议用 `mcp_dart`（`^2.4.5`），只经由 `lib/agent/mcp/mcp_client.dart` 的 `McpSession` 门面使用。**脚本化接口（v0.10.15）**：每个接口可选执行方式 `http`（直接）/ `preprocess`（Python 预处理脚本把模型参数变换成参数表取值，宿主再校验并发请求）/ `script`（Python 脚本直调，可多步/轮询，`xchat_api` helper 注入服务地址/鉴权头/允许主机；stdout 协议 text/images/files）；脚本存 `extensions/scripts/<appId>/<file>.py`（随导出、泄漏自检也扫），编辑器可编辑/测试运行/AI 生成草稿/复制给 Agent 的脚本编写提示词；审批等级跟随工具配置；输出一律脱敏；移动端无内置 Python ⇒ 脚本工具不注入；导入接口文档支持可选 `预处理：` 行与关键词「建议脚本执行」提示。设计 `docs/EXTENSION_APPS_DESIGN.md`，原型 `docs/mockups/extension_apps.html` |
| 创建向导 | 单页表单：起点（空白/模板）→ 模型（provider+model+参数）→ 系统提示 → 工具与预算 → 存储与标识（sandbox/标题/标签/thinking_reply_mode）→ 生成 id 落盘进聊天；**页顶 AppBar 右侧也有「创建」按钮**（与页底「创建」等效，不用滚到底） |
| 提示词三段式 | 系统提示词由三段组成：**会话提示词**（模板带入或手写）/ **项目提示词**（所选项目自带，开关「启用项目提示词」并入）/ **新增提示词**（本次会话临时追加）；非空段之间用 `\n---\n` 分隔，顺序固定 |
| 项目提示词 | 项目编辑面板（新建/编辑项目对话框）可写「项目提示词」，随项目 XML 落盘；新建会话页按开关并入该提示词 |
| 项目记忆索引 | 项目工作目录下维护 `.memory/`（README / STATE / ARCHITECTURE / GOTCHAS / MAP / PROMPT 六个文件）；建项目时自动生成骨架（不覆盖已有文件）；项目内新建会话时把**记忆协议**作为独立段注入系统提示词（开关「启用项目记忆协议」）；agent 按协议读 `.memory/` 接力上次进度并在收尾时更新 STATE.md |
| 记忆协议注入 | 协议块以固定 marker（`【记忆索引 · .memory/】`）开头，**注入幂等**：提示词里已有协议块就不再追加（压缩会话会带着已注入的提示词重建，不会重复）；「工作空间根目录」行之后插一行指针（先读 STATE.md，收尾更新 STATE.md），完整职责放在提示词末尾；协议写明工具前提（需 read_file/write_file，未启用就提示用户开） |
| 记忆索引补齐 | ①**单个**：项目新建/编辑对话框的「初始化 / 补齐」按钮（或打开开关后确定）；②**全部**：设置页「项目记忆索引」区 →「一键补齐全部项目」（缺失的补齐并显式启用，不覆盖已有文件）；③**自动**：App 启动时对「已启用但目录被删」的项目重建骨架 |
| 会话模板 | 新建/编辑/复制/删除/「用此模板新建会话」；模板向导含 LLM 生成/改写系统提示词；系统提示词可切换「文本输入 / AI专长」（多选预设专长 badge，按专长库顺序组合） |
| 首页快捷配置 | 欢迎页输入栏下区「项目文件夹」右侧依次是：厂家胶囊（同款模型选择布局，勾选切换）、模型胶囊（限同一厂家）、思考开关（默认 **on**）、思考强度（默认 **low**，tune 图标 + 勾选菜单）；输入栏下方居中展示 AI专长 badge（无围框、可直接多选）。未选专长发送时弹窗提示「选择专长 / 新建会话」。发送时按此创建会话（系统提示词 = 专长组合；参数 / 预算取全局默认；**搭配的工具**取设置页「首页专长会话工具」，默认 read_file / write_file / edit_file / glob / mv_file / grep_file / http_fetch / datetime / attach_image / web_search），不再依赖会话模板 |
| 最近会话 | 边栏「全局会话」上方的下拉菜单（默认折叠），列出最近使用的 n 个会话（按 `updatedAt` 倒序，全局会话与项目会话都算），n = 设置页「侧栏「最近会话」数量」（`recent_session_count`，默认 5，0 = 不显示，0–50）；点击会话名打开，点击右侧定位按钮则展开所属分组、滚动到原始行并短暂高亮，定位完成后立即打开该会话。会话行左侧不显示图标，运行状态显示在右侧；展示名为 `{会话标题} - {项目}`，全局会话仅显示标题；搜索激活时隐藏，标签筛选照常生效 |
| 克隆（3 种） | ①到首个 user 为止（含）②到首轮结束 ③全量复制；新 id、时间戳=now、tool_calls/usage 清零，保留配置 |
| 编辑重发 | 定位最后一个 `<user>`，删除其后所有元素，替换内容，重算 tool_calls 与累计 usage，立即重发 |
| 重新生成 | 删除最后一条 assistant（及其后 tool 结果）后重发 |
| 删除消息 | 删单条消息（assistant 带 tool_calls 时连带其后 tool 结果；system 不可删），重算计数 |
| 自动命名 | LLM 按首轮生成标题（§3.3），亦可手动重命名 |
| 会话压缩 | §3.3；进度流式展示，可选提示词，产物为摘要 handoff |
| 归档 | 会话/项目归档与恢复（§1.6）；项目归档**级联**其会话；删除项目**连带删除会话**（两次确认），工作目录回收为 `_rec_*` |
| 标签 | 会话与**项目**都可多标签（项目行菜单「编辑标签」）；侧栏顶部汇总标签 chips，会话/项目行上展示标签 badge（点 badge = 按该标签筛选）；选中标签后列表与会话、项目一起收敛。**归属项目的会话继承项目标签参与筛选**（会话行的 badge 与落盘的 `<tags>` 仍是自身标签，不被项目标签污染）；全局会话无继承。筛选 chips 的选中态**无对钩、蓝底白字**（会话 / 笔记两处 Tab 共用 `TagFilterChip`） |
| 项目分组 | 项目=会话分组 + 共享沙箱 + 默认 provider/model；项目行「+」直接新建会话；项目级重命名/编辑标签/归档/删除 |
| 编辑器打开 | 外部编辑器命令模板（`{file}` 占位，如 `code --goto {file}`），未配置用系统默认程序；移动端/无外部编辑器时用**内置 XML 编辑器**（等宽字体、保存前 XML 校验）；保存后自动重载 |
| 打开工作目录 | 系统文件管理器打开会话 sandbox（open/explorer/xdg-open） |
| 产出文件浏览 | 会话主区内**视图切换**（对话 ⇄ 资源，不新增路由/侧栏 Tab）：顶栏标题右侧「资源 n」胶囊（`Key('chat-files-toggle')`，常驻、`n=0` 不带数字，计数读 `SessionController.producedFileCount` 缓存不在 build 里扫盘）+「更多操作 → 产出文件」第二入口；胶囊右侧还有**资源边栏**开关（`Key('chat-files-sidebar-toggle')`）：会话主视窗右侧展开一列 `SessionFilesView(embedded)`（宽 260–340，主区 <640 时自动不挂），**保持对话可见**、边聊边浏览（无「返回对话」条，改标题 + 收起键；条目单击进预览弹窗；工具条 <560 收成紧凑图标）。资源视图 = 返回条 38（`‹ 返回对话` + 文件数/总大小/sandbox 短路径 + 重扫 + 打开工作目录）+ 左导航 184（类型 9 行带计数、目录段、「包含上传附件」开关）+ 中浏览区（工具条 44：搜索/分组/排序/网格⇄列表；网格 `minmax(132,1fr)` 缩略区 92、列表行 38 + 表头 28 可点排序）+ 右预览 380（选中即给**应用内渲染** + 元数据 + 4 个动作：预览 / 引用到对话 / 复制路径 / 外部打开）：图片 `InteractiveViewer` 1–6 倍双击复位；**视频 / 音频用已有的 `webview_all` 内嵌播放**（HTML5 原生控件，零新增依赖，不引 `video_player`/`audioplayers`；引擎不可用时退化成提示卡而不是崩）；Markdown 走 `markdownView()`；文本·代码·CSV·JSON 等等宽 `SelectableText`（超 `kMaxTextAttachmentChars` 截断，读不出给软提示）；Office(docx/xlsx/pptx) 走 `extractOfficeText`；可收起成 40px 竖轨并存 `SharedPreferences: files_preview_collapsed`）；底部 `InputArea` 保留可用。断点：≥1200 三栏 / 1000–1199 导航改顶部 chips + 预览 300（chips 放不下时鼠标滚轮横向滚、触屏/鼠标拖动也能滚） / <1000 去预览栏（点条目 / 「预览」进**预览弹窗**（桌面居中，上限 1240×900、离边 ≥48、点蒙层即关；头栏 ⤢ 或 `F`
切整屏⇄弹窗，整屏下 Esc 先还原；窗口 <760×520 直接整屏；舞台里的 md/正文自带滚动，不会撑破弹窗）：头 40 名称·路径·大小·时间·`n/N`+翻页，底 44 缩放 `− % +`·适合窗口+三动作，键盘 `← → + - F Esc`）；**一期只读**（无删除/重命名/移动），数据只扫盘不写会话 XML；**「代码」类文件默认不看**（项目配置「资源查看显示代码文件」控制，`Project.showCodeFiles` 默认 false，无项目会话也不看；资源视图/边栏/顶栏计数统一口径，扫盘传 `includeCode`）；音频/视频的「外部打开」= **系统默认播放器**（`openWithSystemDefault`，绕开 `editorCommand`），按钮文案随之变「系统播放器」；Linux 内嵌播放的前提是系统 WebKitGTK（`linux/runner/main.cc` 启动时关掉 GBM/EGL 渲染路径，否则某些驱动组合下 `abort()` 掉整个程序）+ GStreamer 解码器（H.264/AAC 需 `gstreamer1.0-libav`），万一还是硬崩过一次，下次进舞台会自动改用提示卡（探针 `SharedPreferences: files_media_webview_probe`）并可「重试内置播放」 |
| 多会话并行 | 控制器按会话 id 全局持有，切换不中断后台流式对话；进行中会话在边栏显示旋转圈 |
| 后台续跑（Android） | 一次 turn 期间起前台服务（`TurnKeepAliveService`，低优先级通知「正在生成回答…」），避免进程被冻结/回收；回落时不报错，只损失保活 |
| 中断可续 | 流式中断（后台被杀/网络掉线/停滞看门狗）时把**已生成的部分**落盘成一条 `incomplete="true"` 的 assistant 消息，状态条给「继续生成」（replay 历史 = 接着写），不再整段丢失 |
| 任务式会话 | 新建会话时选「任务式会话」，任务项**可留空**（进入会话后在列表里逐项新增 / `## 标题` 批量导入）；打开会话先显示**任务列表**（标题、消息数、未开始/尚无回复、完成勾选、删除），点某项进入与普通会话一样的对话视图 |
| 任务项对话 | 只显示 `task_id` 等于该任务的消息（含 thinking / tool）；发送、流式、审批与普通会话一致。创建时默认共享历史，开启「每个任务使用独立会话」（XML 属性 `isolate_tasks="true"`）后，手动和自动执行只发送公共系统提示及本任务历史，工作目录仍共用；开始新任务（该项还没有 assistant 回复）时弹窗询问是否立即发送，发送即把任务内容写成该项第一条 user 消息 |
| 任务标注（落盘 + 出站） | 任务式会话里每条 user 消息的标注 `【任务：<标题>】` **存在消息上**（`<user><premark>`），展示层不读它、用户看不到；发给模型时原样插在正文前一行（含追问、含预算续判、含工具图片合成消息）。标注**跟着归属走**：删消息 / 删任务项（连带删其对话）时 `<premark>` 一并从 XML 消失，出站也要求任务项仍存在，否则不发标注。任务**改名**不影响历史消息的标注（写入即冻结）。旧存档没有 `premark` → 出站按 `task_id` 反查标题回退派生（只读，不回写文件）；普通会话完全不写该元素，字节不变 |
| 任务项增删 | 会话内可继续「新增任务」「批量导入」「勾选完成」；任务行「编辑」按钮打开**查看/编辑**对话框（预填标题与内容，保存即落盘）；删除任务项**连同其全部对话消息**（二次确认）。同一会话**串行**执行：有任务在运行时禁止切换到别的任务/删除 |
| 完成即锁定 | 任务勾选「完成」后该任务的对话**发送被锁定**（发送键变锁图标、Enter 也发不出去、状态条「继续生成」隐藏、打开任务不再提示「立即发送」）；取消勾选立即恢复。已完成的任务也不进入「自动执行」范围 |
| 自动执行 | 任务列表头「自动执行」：确认框里选范围（仅未开始 / 全部未完成）与「每项跑完自动勾选完成」，然后按列表顺序逐个执行——每项 seed 第一条 user 消息 → 跑完整一轮 → 可选勾完成 → 下一项。执行时**停留在任务列表**（副标题显示 `自动执行 2/5 · 本次已用 入/出`，当前行 spinner +「自动执行中…」），不展示文本流；某步报错即停下并记住该项，下次「自动执行」默认**从该项重跑**；「停止自动执行」同时中止当前轮与后续项 |
| 导入/导出 | 会话 XML 导出；工具配置 JSON 导入/导出（§5.3） |
| 未索引文件 | 侧栏「☰ 更多 → 未索引文件」：列出 `sessions/`、`projects/` 里存在但 `index.json` 没有收录的 XML（中断的删除、手拷进来的文件、索引重建时解析失败被跳过的文件）。每项两行（名字+时间 / 文件名+时间+所属项目），右侧「恢复」（重新解析、按文件名规整 id 后写回索引，旧 id 的索引残留一并清掉）与「删除」（二次确认后删文件）。这类文件**不出现在会话列表、也不参与局域网同步**；解析失败的文件只能删除 |
| AI专长管理 | 侧栏「☰ 更多 → AI专长管理」：查看内置 + 自定义专长（徽标区分「内置 / 自定义 / 已停用」，显示说明、排序与提示词字数；点行看完整详情，行内/详情页可**复制提示词**供 Agent 使用）；添加 / 编辑（名称、说明、提示词、排序序号，已有专长 id 不可改）、停用 / 启用开关、删除（二次确认）。内置 8 个领域专长（编程开发 / 数据与数据库 / 运维与基础设施 / 办公与写作 / 商业与产品 / 生活顾问 / 教育与学习 / 翻译），每个覆盖该领域多种工作，旧版细粒度 id 走**别名**兼容。改动整表写入 `<root>/expertises.json`（内置库 ⊕ 用户改动；删除的内置 id 记入墓碑，重启不复活）；停用项不出现在模板专长选择里，也不参与组合 |
| 局域网同步 | 侧栏「☰ 更多 → 局域网同步」：两台设备在同一局域网内**点对点**配对（6 位配对码 + 二维码，扫码或手输地址/端口）后，把会话与项目按勾选互传。界面左右两栏分别是**本机清单**与**对端清单**，同一条目（同 id）在两栏的复选框**联动**；**勾选项目会连带它名下的会话**（两侧清单都展开，取消同理）。列表是**折叠树**：项目行带展开/折叠箭头，其名下的会话缩进挂在项目下面（不属于任何项目的会话单列在末尾）；每项固定两行——第 1 行「名字 + 日期时间」、第 2 行「项目→会话数 / 会话→所属项目名」，**复选框在最右侧**，类型只用侧栏同款图标区分（`folder_outlined` / `chat_bubble_outline`），不写「项目」「会话」字样；宽屏两栏并排，**窄屏（手机）改用顶部 Tab 切换「本机 / 对端」，不做上下分屏**；「同步」= 先把对端勾选项拉回、再把本机勾选项推过去，同一 id 以 `updated_at` 较新者为准（两端跑一遍即收敛）。清单**只来自索引**（`sessions/`/`projects/` 里存在但索引未收录的「删漏」文件**不参与同步**，由「☰ 更多 → 未索引文件」单独处理）；**归档的会话/项目不出现在清单里、也不接收**；**工作目录不随行** —— 导入后项目会话用本机项目目录、其余用 `sandboxs/<id>`，系统提示词里的 `工作空间根目录:` 行同步改写成本机路径。正在生成回答的会话本轮跳过。离开页面即断开监听 |
| 搜索/筛选 | 会话 Tab 顶部搜索框（**样式与笔记 Tab 一致**：填充式圆角、无边框、前缀放大镜、有输入时右侧清空键）：`文本`=搜项目（名称/说明）、`$文本`=搜全局会话（标题）、`#文本`=搜标签（会话按**生效标签**=自身+所属项目）；搜索框最右侧的「?**搜索语法**」图标按钮弹窗列出三种前缀语法与 chips 叠加规则（不再挤在 hintText 里）；配合标签 chips 筛选；按更新时间排序 |
| 会话信息 | 会话列表「三竖点 → 查看会话信息」：完整会话 XML 路径（可复制）、system 元素 token 用量（input/output/cache/context，K/M/B 两位小数）、模型/思考开关/思考档位、启动的工具（已启用 + 已调用）、完整系统提示词、created/updated 时间 |

---

### 7.1 Markdown 笔记（地基层 M0）

| 功能 | 说明 |
| --- | --- |
| 存储 | 一篇笔记 = `<root>/notes/<id>.md`：**front-matter + Markdown 正文**（不是 XML）；front-matter 白名单 key：`id / title / tags / created_at / updated_at / pinned / archived_at / folder`，**未知 key 原样保留**；`folder` 只在非空时写入 |
| 正文保真 | 写回时只重写 front-matter 块，正文**逐字保留**（空行、缩进、代码围栏都不动）；没有 front-matter 的裸 `.md` 会被导入为笔记（标题取正文首个 `# ` 标题） |
| 列表 | 列表只带摘要（标题/标签/时间/置顶/归档/收纳箱/正文前 80 字 preview）；正文**按需读取**（打开笔记时才读文件）；扫描只读文件头 4KB；左栏列表含搜索 + **置顶 / 收纳箱 / 笔记** / 归档分区 + 标签筛选 |
| 收纳箱 | **虚拟文件夹**：只按 front-matter `folder` 分组显示，磁盘上仍是一篇一个 `notes/<id>.md`（没有真目录、不参与同步/备份语义）；列表里每个箱子一行可折叠标题（箱名 + 篇数，点标题折叠/展开，状态存 `SharedPreferences: notes_folders_collapsed`），右侧菜单改名 / 清空（清空 = 笔记全部移出，笔记保留）；笔记行菜单与面板菜单都有「收纳箱…」，留空 = 移出；一篇笔记只属于一个箱子（箱内笔记不再重复出现在「笔记」段） |
| 索引 | `index.json` 第五桶 `notes`（版本号 5）；只放摘要不放正文；磁盘是事实，索引损坏/过期透明重建 |
| 状态 | `AppState.notes` / `AppState.archivedNotes`（`NoteSummary` 列表）+ `createNote / readNote / saveNote / setNoteArchived / deleteNote / refreshNotes` + 收纳箱三件套 `setNoteFolder / renameNoteFolder / clearNoteFolder`（`noteFolders` 汇总名字） |
| AI 助手 | 右侧边栏两态：**展开 320px**（模型名 + 模型服务入口 / Tab「改写·生成·问答」/ 快捷动作 / 对话流 / 输入区 + 「包含全文」开关 + 停止）/ **收起 44px 竖轨**（AI 图标 + 生成中角标 + 竖排文字），收起状态存 `SharedPreferences: notes_ai_collapsed`，**生成中不允许收起** |
| AI 能力 | 改写 7（润色/扩写/缩写/语气/翻译/纠错/格式，作用于选区）、生成 7（续写/摘要/标题/标签/大纲/纪要模板/复习卡片）、问答 1（只读）；温度 0.3/0.7/0.2；上下文：选区前后各 200 字，正文超 `notes_context_char_limit`（默认 12000）时降级为「大纲+选区+命中段落」并提示 |
| AI 写回 | **任何改正文都先过 diff 弹层**（桌面宽 720 居中；窄屏 `< 820` 走**全屏路由**，关闭 = 拒绝；红删绿增 + 「省略 N 行」折叠 + `[复制结果][拒绝][接受并应用]`）；接受后写进**编辑器缓冲**（`Ctrl+Z` 可撤销）再走自动保存；拒绝只关窗 |
| 界面 | 桌面：笔记页是左栏「会话 \| 笔记」Tab（**不新增路由**）；主区**上预览 / 下编辑**（唯一一套布局），下区高度三档 **40% / 20% / 0%（收起）**、分隔条可拖并吸附到最近档位（全局存 `SharedPreferences: notes_editor_split_ratio`）；语法工具栏（粗体/斜体/H1-H3/列表/任务列表/代码块/行内码/链接/表格/引用/公式/图片，有选区则包裹、无选区则插模板）；**停止输入 N 秒后自动保存**（`note_auto_save_seconds`，默认 **10**，设置页可改 1–3600）+ `Ctrl+S`；外部改动（mtime 变化）弹窗让用户选「重新加载 / 保留本地」 |
| 移动端 | 底部 Tab **`首页 \| 会话 \| 笔记`** 是唯一工作区切换入口（侧栏内部的分段 Tab 在窄屏隐藏），默认落「首页」；**首页 = 桌面欢迎页同款内容**（问候 + 输入栏下区快捷配置「项目文件夹 / 厂家 / 模型 / 思考开关 / 思考强度」+ 下方居中专长 badge），发送或创建向导建会话后直接压栈进 `_MobileChatPage`，顶行保留「＋ 新建会话 / 模板 / 更多 / ⌂ 回到首页」；笔记内部是**栈**：列表 → 编辑页（同一套上下分屏，档位标签压成 `40%｜20%｜0`）→ **AI 底部抽屉**（`DraggableScrollableSheet` 初值 70%、可上拉全屏、可拖到 40% 关闭；抽屉内的 diff 以全屏路由打开）；编辑页顶栏左侧是返回按钮；会话页顶栏「i」图标右侧是「资源 n」胶囊（点开切资源视图），「i」展开的信息区**不含会话标题与资源按钮**（标题在 AppBar、资源在 AppBar） |
| 窄窗口降级 | 窗口宽度 `< 1080`（侧栏 + 主区 + AI 边栏放不下）时 AI 边栏**强制收起成 44px 竖轨**，展开按钮置灰，tooltip「窗口太窄，AI 边栏已收起」 |
| 外部 md 文件 | 侧栏笔记 Tab **最上方**「外部文件」区的入口 = 打开 md 文件 / 打开文件夹 /（已开目录时）重新扫描·关闭目录（**不在「☰ 更多」菜单里**）；其下列出所选目录内的 `.md`（递归 ≤3 层、≤800 个，跳过隐藏项与符号链接，只 `stat` 不读正文），点击在主区查看；单独打开且不在该目录内的文件多一行「单独打开」 |
| 外部文件只读 | 外部文件**默认只读**（纯预览、无编辑区、无档位控件，顶栏「只读」徽标 + 状态条路径）；点「开启编辑」需确认一次（每文件每会话），之后按**同一个自动保存间隔**写回原文件；写回**不加 front-matter**、BOM/CRLF 原样还原；保存前比对 mtime（冲突弹窗）；文件被删时可选「另存为笔记」；AI 的「应用」在只读态被拦下 |
| 外部文件边界 | `<root>/notes/` 内的文件一律按**内部笔记**打开（同一文件不能有两个真相）；系统选择器给的**临时副本**（缓存目录内）不可写、禁用「开启编辑」；>4 MiB 或含 NUL 的文件不预览；外部目录/单文件的路径存 `SharedPreferences: notes_external_root / notes_external_file` |

---

## 8. 全局配置（config.json）

| 配置 | 说明 |
| --- | --- |
| `providers[]` + `current_provider` + `current_model` | 服务列表与当前选择 |
| `default_params` | 默认模型参数（SessionParams） |
| `default_tools` / `default_tool_calls_limit` | 新会话默认工具与预算（新建会话向导用） |
| `expertise_tools` | 首页用 AI专长开启的会话搭配的工具（设置页可调；默认 10 个内置工具，空 = 不带工具） |
| `continue_mode` / `continue_prompt` / `max_tool_calls_per_turn` | 续判模式/模板/单轮上限；设置页有「设为默认自动续判提示词」按钮（升级后一键同步新默认文案，`{n}` = 累计工具调用次数） |
| `note_auto_save_seconds` | 笔记停止输入后多少秒自动保存（1–3600，默认 10；内部笔记与外部 md 写回共用） |
| `editor_command` | 外部编辑器命令 |
| `theme_mode` | system/light/dark |
| `window_size` | 桌面窗口尺寸预设（下次启动生效） |
| `max_attachment_bytes` | 单图体积上限 |
| `search_engines[]` | 搜索引擎列表（§2） |
| `proxy` | http_proxy/https_proxy/no_proxy（可仅作用于 http_fetch） |
| `tool_approvals{}` | 每工具审批等级 0..3（`shell` 只取 2/3，其余值读出时夹到 2） |
| `shell_level1_commands` / `shell_level2_commands` / `shell_denied_commands` | Shell 正则名单 |
| `compress_prompts[]` | 压缩提示词预置 |
| `default_template_id` | 默认会话模板（首页未指定模板时按它建会话；空 = 未配置） |

### models.dev 集成

- 拉取 `models.dev/api.json` 缓存为 `models_dev.json`；回退链：联网 → 上次缓存 →
  内置裁剪快照 `assets/models_dev/models_dev.json`（约 1.2MB，仅 OpenAI 兼容端点、
  每提供商最新 50 模型）。
- **一键同步**（模型服务页⟳）：按 ID → 端点 host → 预设别名匹配条目；更新模型清单
  （保留用户条目与顺序，剔除 deprecated/专用类型，按发布日期追加支持工具调用的新模型）、
  写入 `model_specs`（上下文窗口/输出上限/能力）、端点仅在为空/同 host/内置默认时改写；
  自定义镜像、API Key、Headers、思考回发设置**永不覆盖**；由 `reasoning_options` 与
  `interleaved` 推导 `reasoning_style`/`reasoning_source`（仅补全 custom 服务）。
- 编辑页「从 models.dev 填充」整表填充；添加向导：搜提供商 → 勾模型（默认预选最新 10 个
  支持工具调用的，可搜索/全选/清空）→ 生成预填服务（ID 去重、命中预设沿用其思考方式）。

---

## 9. UI 页面与组件

### 9.1 页面

| 页面 | 功能点 |
| --- | --- |
| 首页 HomePage | 自适应布局：宽屏左会话列表+右聊天（无选中会话时主区是欢迎页）；窄屏底部 Tab `首页｜会话｜笔记`，默认落「首页」——**移动端首页复用桌面 `_WelcomeView`**（问候 + 输入栏快捷配置 + 专长 badge），顶行有品牌 / 审批 / 模板 / 更多入口，⌂「回到首页」切回。欢迎页输入栏下区「项目文件夹」右侧放快捷配置（厂家/模型胶囊 + 思考开关默认 on + 思考强度默认 low），下方居中专长 badge 多选；未选专长发送时弹窗提示。发送时建会话（不再需要会话模板）。边栏：搜索、项目分组（行尾「+」新建、更多操作菜单）、会话项（进行中显旋转圈，归档按钮位于更多左侧）、右键/长按菜单（查看会话信息/重命名/克隆/编辑重发/导出/编辑器打开/打开工作目录/删除）；AppBar：手动搜索、归档、设置、模板、工具管理、模型服务等入口；**项目新建/编辑对话框内含「启用项目记忆（.memory/ 索引）」开关 + 记忆索引状态行 +「初始化 / 补齐」按钮** |
| 笔记（左栏 Tab，**不新增路由**） | `HomePage` 左栏「会话 \| 笔记」Tab：切 Tab 时左栏列表与主区同步换；**顶行**（唯一一行按钮，底行已取消）：徽标 + 「☰ 更多」（标题左侧）+ 品牌名 + 工具审批 / 模板 / ↻ 刷新 / ＋ 新建 / ⌂ 回家，按钮间留 6px 间距（刷新按钮按 Tab 换语义，会话 Tab 新建会话、笔记 Tab 新建笔记）。**窄屏（`< 820`）**：底部 Tab `首页｜会话｜笔记`（唯一入口，侧栏分段 Tab 隐藏）→ 「首页」是桌面同款欢迎页；会话 Tab 列表进 `_MobileChatPage`；笔记 Tab 列表点条目/新建笔记都压栈进 `_MobileNotePage`（`NotesPanel(mobile: true)`），AI 走底部抽屉 |
| 笔记列表空态 | 无笔记：「还没有笔记 / 点右上角 ＋ 新建一篇」；搜索或标签筛选无结果：「没有匹配的笔记」 |
| 项目对话框 | `lib/ui/widgets/project_dialog.dart`（独立 widget，自持 TextEditingController）：名称/说明/工作目录/项目提示词 +「启用项目记忆（.memory/ 索引）」开关 + 记忆索引状态行 +「初始化 / 补齐」按钮 |
| 聊天面板 | 头部（首行标题 `{会话标题} - {项目}`（全局会话仅标题）/ 模型选择器/执行模式/用量/上下文条）、消息流（用户右/助手左）、实时流区域、状态栏、压缩进度弹窗、审批弹窗/列表 |
| 创建向导 | 分步表单（§7） |
| 模板页 + 模板向导 | 模板 CRUD；向导分步 + LLM 生成/改写系统提示词（含场景类别）；**模板可显式指定「最大输出 tokens」（留空 = 用模型服务配置；填了则以模板值为准）**；**系统提示词两种互斥模式**：文本输入（多行手写）/ AI专长（预设专长库多选 badge，按 `sort` 升序拼接、段间空行+`---`，与点击顺序无关；badge 装在与提示词输入框同宽同描边的容器内，选中绿色填充、无对勾，间距约 12px；未选时提示「请至少选择一个 AI 专长。」，库为空显示「暂无可用的 AI 专长。」；切换模式两侧内容都保留） |
| AI专长管理 | 侧栏「☰ 更多 → AI专长管理」：查看/添加/编辑/停用/删除专长，支持查看详情与复制提示词；改动持久化到 `<root>/expertises.json`（详见 §7 的 AI专长管理行） |
| 模型服务页 | provider 列表/编辑（baseUrl/apiKey/headers/预设/思考参数/模型清单/model_specs）、**最大输出 tokens（数值输入，作为请求体的输出上限；留空=不限制；也可按思考档位填 `low:1280/medium:2560/high:3840/xhigh:5120`，未命中的档位=不限制）**、**输出上限参数名（`max_tokens` / `max_completion_tokens`，前者通用、后者为 OpenAI o 系列 / gpt-5 必填）**、测试连接、拉取模型、models.dev 同步/填充/添加向导；API Key 字段支持显示/隐藏切换与「从剪贴板粘贴」（Android 输入法禁止在密码型输入框粘贴，故提供 App 侧剪贴板按钮兜底） |
| 设置页 | 数据目录（展示/打开/迁移/申请外部存储权限）、**项目记忆索引（缺少 .memory/ 的项目计数 +「一键补齐全部项目」）**、外部编辑器、主题、窗口尺寸、默认参数（temperature/top_p/max_tokens/思考开关）、默认工具与工具上限、**首页专长会话工具（首页用 AI专长开启会话时搭配的工具，点选 FilterChip 即保存；只列内置工具，扩展应用工具只能在会话页选）**、续判模式与提示词、单张图片上限、**单个非图片文件上限**、**默认会话模板（从会话模板中选一）**、代理（http/https/no_proxy、仅 http_fetch）、搜索引擎管理（增删改排序、选择器、聚合页数）、压缩提示词维护、字体显示测试、本机信息、打开 config.json |
| 工具管理页 | 每工具审批等级、shell 三名单编辑（正则校验/一键默认）、shell 审批详情（含未登记命令基础等级 2/3 选择）、工具配置 JSON 导入/导出 |
| 手动搜索页 | §6.5 |
| 归档页 | 两个 Tab：**归档·全局**（无项目归属的归档会话）/ **归档·项目**（项目为父项、默认折叠，其归档会话为子项，父项带「全部」/「部分」徽标）；父项可恢复/删除项目，子项可恢复/删除会话 |
| 压缩提示词页 | 预置压缩提示词增删改 |
| XML 编辑器页 | 内置编辑（移动端），保存前 XML 校验 |
| 字体测试页 | 字体渲染/来源探测（调试用） |

### 9.2 消息与输入组件

- **消息气泡**：Markdown 渲染（代码高亮/表格/列表/安全代码块/斜体引用块处理、
  KaTeX 公式 `$…$` `$$…$$` `\(…\)`，含复制回退）、
  操作按钮（编辑重发、重新生成、删除、复制…）；卡片底部显示时间——user 卡是**发送时间**，
  assistant 卡是**接收（最后一个字）时间**并附**本轮耗时**（接收 − 本轮起始 user 的发送），
  精确到分钟（旧存档无时间字段则不显示）。
- **思考块**：可折叠，默认折叠，流式时自动展开；标注来源模式（reasoning_content/think_tag）。
- **工具调用块**：命令 + 参数 + 结果摘要，可展开全文；错误态样式；流式参数增量展示。
- **用量角标**（UsageBadge）：单条 in/out/cache（cache 显示**缓存利用率** = `cache/input`，
  悬停可见原始计数）；状态栏累计 + **累计耗时**（各轮「接收 − 本轮起始 user 发送」之和，
  正在生成的那一轮也实时计入）+ 上下文条
  （context / 模型上下文窗口占比，窗口来自 model_specs 或手动配置）。
- **输入区**：多行编辑；Enter 发送 / Ctrl+Enter 换行（可切换「Enter 换行」模式）；
  发送/停止按钮；添加文件（任意类型、体积校验、按类型显示芯片、可移除）+
  整区支持拖拽落文件；
  web_search 工具开关（本轮是否携带）；执行模式切换（普通/自动/托管）；
  压缩会话入口；回到底部/回到最近消息按钮。

### 9.3 通用

- 主题亮/暗/跟随系统；内置字体 NotoSansSC + JetBrainsMono；
- 确认对话框组件；错误视图；快捷键（Enter 发送/Ctrl+Enter 换行/Esc 停止等）。

---

## 10. 平台差异

| 平台 | 要点 |
| --- | --- |
| Android | App 私有数据目录；可申请外部存储权限迁移数据；系统 WebView；单 Activity；**流式对话期间起前台服务保活**（`FOREGROUND_SERVICE_DATA_SYNC` + 通知，Android 13+ 通知需 `POST_NOTIFICATIONS`）。后台仍可能被 Doze/ROM 掐断 → 见 §7 的「中断可续」 |
| iOS/macOS | 系统 WebView（WKWebView）；Documents 目录 |
| Windows | 系统 WebView2；`start` 打开文件/目录 |
| Linux | WebKitGTK 4.1（`libwebkit2gtk-4.1-dev`）；`xdg-open` |
| 桌面通用 | shell 工具、外部编辑器、窗口尺寸记忆、打开工作目录 |

---

## 11. 测试与构建（重写时的验收基线）

- 单测覆盖：XML round-trip（CDATA/思考/usage）、会话操作（克隆/编辑重发）、
  压缩、附件、模型目录、提示词工具、沙箱解析、搜索引擎配置、搜索过滤、shell 策略、
  索引仓库、版本号、首页流程。
- `llm_api` 包单测：OpenAI 兼容 / Anthropic / Gemini 协议、SSE 解析、会话工具循环、
  think 标签解析。
- CI：Android APK、Linux deb（依赖 `libwebkit2gtk-4.1-dev`，deb 运行时依赖
  `libwebkit2gtk-4.1-0`）、Windows 构建工作流（zip 按版本命名
  `xchat-windows-x64-vX.Y.Z.zip`）+ GitCode 同步脚本。

---

## 12. 重写要点速查（易漏的"隐性契约"）

1. XML 文本必须 CDATA（不转义），属性承载 usage 数值，缺失≠0。
2. `system` 元素即使内容为空也保留——它是累计 usage 的载体。
3. `tool_calls` 计数**累计**与**本轮预算**是两个概念，续判重置后者。
4. 思考回发是硬需求：开启思考就必须回发，形态按 provider 分字段式/标签式。
5. 图片必须紧跟 tool 消息后单独成条 user 图片消息（协议限制）。
6. 审批队列必须全局化，否则切换会话会丢审批导致工具被静默拒绝。
7. shell 三名单任一为空 ⇒ shell 整体禁用；F>2>1>base 优先级。
8. 搜索只能走隐藏 WebView；翻页必须"验证结果集变化"，且白跑一轮要重试。
9. 写盘原子（tmp+rename）；index.json 需与磁盘比对防多实例漂移。
10. models.dev 同步不得覆盖用户自定义（镜像地址/API Key/Headers/思考调优）。

---

## 13. 品牌与改名版打包（构建期注入）

- **显示名的唯一来源**：`lib/core/app_brand.dart` 的 `kAppBrandName`
  （`String.fromEnvironment('APP_BRAND_NAME')`，默认 `XChat`）。界面文案
  （窗口标题、侧栏品牌行、欢迎页、关于页）都读它，源码不再硬编码 "XChat"。
- **改名版只改显示名**：包名 / applicationId / 数据目录 / 版本号全部不变，
  因此改名版与正式版是同一个应用（装谁覆盖谁、数据共用）。
- **三条注入通道必须同值**（Dart 常量 / Gradle / CMake）：
  - Dart：`--dart-define=APP_BRAND_NAME=SixChat`；
  - Android 启动器名字：`android/app/build.gradle.kts` 从 flutter 传入的
    `-Pdart-defines`（base64）解出名字 → `resValue("string", "app_name")`，
    manifest 用 `android:label="@string/app_name"`；
  - 桌面窗口标题：CMake 从环境变量 `APP_BRAND_NAME` 取值 → 编译宏
    `APP_BRAND_NAME`（Linux 窄串 / Windows 宽串），`.desktop` 条目的 `Name`
    也用它。
- **打包脚本每次多打一个改名版**（默认 `SixChat`，可用
  `BRAND_VARIANT_NAME` 改名、`BUILD_BRAND_VARIANT=0` 关闭）：
  `dist/build_apk.sh` → `dist/sixchat-vX.Y.Z.apk`；
  `dist/build_deb.sh` → `dist/sixchat-vX.Y.Z.deb`；
  `dist/build_windows.ps1` → `dist/sixchat-windows-x64-vX.Y.Z.zip`。
  CI 三个工作流都会把这些产物一并上传 / 附加到 Release。

## 全能智能体（开发中）

- 点击已选中的「会话」切换至「智能体」，再次点击返回。Ctrl+Shift+J 可切换工作模式。笔记与移动端首页保留上次选择。智能体草稿在当前应用内跨面板保留。
- 全局对话使用「模型服务」中选中的模型。忙时发送的文本先落盘，按顺序处理。上次退出时未确认的模型调用会标为中断。
- 在「工作项目」点加号选择已有目录，点击项目左侧的对钩选中项目（再次点击取消，勾选其他项目直接切换），可发送「清点顶层目录」。需要支持工具调用的模型。清点只统计条目数量，最多 500 项，不读取文件正文或递归进入子目录。工作模型收到计数，不接收条目名。全局模型可查询关联项目名称和任务状态。
- 关注项目后，直接描述目标即可。全局模型根据用户意图、近期对话和任务简表决定答疑、澄清、新建或继续。工作模型在每个阶段选择所需的 AI 专长、工具和内置技能。例如先发送「为三所学校拟定交流日程」，完成后发送「乙校改到周四，其余保持原样」。可在任务侧栏查看当前阶段，在「执行记录」打开对应工作会话核对各阶段选定的能力及实际调用。
- 工作任务默认同时运行两项，可在智能体设置调整并发上限（1–8）、任务工具及模型请求预算、子会话深度和估算费用。执行中可暂停或取消，恢复会重新验证目录并使用新批次。目录暂时不可用时停止并等待重新检查；读写锁冲突时侧栏显示正在占用或前序任务，可取消尚未领取资源的请求。解除关联保留文件，活动任务需暂停后才能更换绑定。智能体内部记录不参加普通同步；切换数据根时迁移智能体记录和托管目录，外部关联须在目标设备重新授权。
- 选中具体任务后，进度询问由全局会话处理。确认继续后，原文进入对应任务的收件箱。符合条件的已完成任务可以沿用原会话；暂停或中断的任务先手动恢复。若需另开任务，选择项目解除任务聚焦。审批显示目录和执行批次。
- 工作模型可按需委派独立复核。父子会话独立保存，子会话可统计顶层数量，或只读明确列出的材料，返回限长摘要、证据和未解决项；不能递归委派。点击「执行记录」回看原始消息和工具返回。
- 全局偏好、项目约定和任务备注可手工维护和清除。记忆保存在本地智能体数据中，在后续对应范围的请求里发送给聊天模型。重新定位或解除关联会清除项目记忆。长会话在轮次边界按需请求摘要，保留原文，额外请求可能产生模型费用。
- 默认使用本地名称匹配，遇到同名项目请先选择范围。支持明确范围内的受审文本替换；不开放任意 shell 或无范围文件修改。托管目录的所有权与外部关联分开管理。详见 [实施记录](AGENT_PROGRESS.recovery.md)。

- 同一条消息的独立只读分句可分别投递给多个已关联项目；显式「然后」建立前置任务依赖。后台报告持久排队，待统筹回复结束再按顺序显示。成功报告附系统持久化的本周期首次开始、最终完成、总耗时；不含首次排队，含开始后的等待、暂停及重试，完整日期与本机时区显示。恢复不重置计时，已完成任务明确续接时开启新周期；缺失历史起点显示未知，不改既有报告。
- 全局附件必须先选定一个项目或任务，保存独立受限快照；切换接收对象清空待发送附件。图片与文本正文不交给统筹、决策或其他任务。支持侧栏搜索、报告定位、未读计数。
- 在设置中管理各角色提示词的内置、追加或替换版本、预览、导入导出、评估与历史回退。执行记录保存所用版本，参见 [提示词管理](docs/AGENT_PROMPTS.md)。

- 工作能力目录加入已配置可用的公网搜索、网页原文读取和本地时间，并显示技能必需/建议依赖及扩展参数摘要。阶段规划按结构化动作校验最小能力闭包；纯文本任务不默认联网。逐次审批、授权复核及实际成功回执决定能否标记完成，执行记录可核对原规划、决策、派生与缺口。

- 智能体全貌：侧栏和主对话顶栏直接入口，任务状态统计、真实统筹/项目/任务/工作接续段/子会话树、实时资源阻塞、未读数量、模型/能力/调用元信息、历史/归档/损坏记录和搜索筛选；可定位有效任务、打开精确物理会话原执行记录。仅显示元信息，不复制会话正文或工具参数。

### 智能体工作任务

- 派发工具 `create_task` 的 `new` 建立任务，`continue` 按候选任务 ID 续接。未关注项目时，仅可续接能够明确定位的既有工作或先确定项目。模型建议的能力 ID 必须来自当前候选列表。
- 工作会话调用 `set_phase` 时，一次提交新的阶段目标和完整能力列表。应用保存本轮工具结果，在下一轮重新校验审批并替换工具、技能和专长，不重复发送用户原文。每个执行批次最多八个阶段，任务工具预算跨阶段累计。
- 明确关注项目后可按需申请新建子目录和文本，逐项审批，父目录必须存在。仅支持新建 .md 或 .txt，每个文件最多 64 KiB，不覆盖已有文件。读取和写入审批相互独立。

- 选择项目后，试试「分析刷新函数的调用链」「检索文档中的退款条款」「统计 README.md 的行数和字数」「梳理项目架构」。工作模型可以列目录、按 glob 匹配、按行读取、检索字面关键词。统计按 Unicode 码点计字符，包含换行和空白，关键词区分大小写且不重叠。
- 读取授权绑定项目和执行批次。审批前确认当前模型适合接收项目资料。工具跳过隐藏路径、符号链接、常见敏感文件名和部分生成目录，但无法识别正文中的全部机密。当前限支持的 UTF-8 文本，单文件上限 2 MiB，每次检索或统计最多 500 个文件、16 MiB。工具或内置技能不足时可申请追加，经批准后下一轮生效。
- 在分析请求末尾加「保存为 分析.md」或「导出为 结果.txt」。文件名限中文、英文字母、数字、下划线和短横线。预览确认后才可在根目录新建，最多 64 KiB。同名文件、已读文件发生变化时停止导出。出现写入未确认提示时，请检查目标文件。
- 清除关注范围后，以分号或换行分隔 2–6 条独立请求，每条明确写出一个不同的项目名。例如「分析北区代码；检索南区文档」。工作任务分别审批并报告。存在先后依赖或需要修改文件时，请单独提交。

### M9.1 千问决策协议

千问 decision-model 使用独立的 systemone 接口，决策分类和聊天生成分开。

### M9.2 专项设置与计量

在「模型服务 → 智能体决策模型」选择已有千问服务，点击「测试决策连接」。北京地域示例地址为 https://cn-beijing.maas.qianwenaiapi.com/compatible-mode/v1 。测试会发出一次固定样本请求。默认关闭自动外发，可设置超时、置信度、候选上限、工具筛选与估算输入单价。

### M9.3 按需路由

全局窗口默认显示今天的消息，点击「历史消息」按日期查看。统筹会话在本地每日首次请求时新开，当日完整回复后上下文达到 256K 时提炼并接续。跨日任务继续运行。

统筹会话结合当前意图和任务记录协调新建、继续及汇报。项目不明确时可由千问辅助判断。高级设置「已关注项目使用千问辅助匹配任务」只影响派发前的建议，已关注的项目保持固定。

开启远程决策并勾选「由千问选择各工作阶段的能力」（默认勾选）后，独立工作会话在首阶段和每次 set_phase 时将任务目标、阶段摘要、上一阶段的能力 ID 和候选摘要分批发送给千问。该接口不传专长提示词、技能正文和工具执行结果。按置信度筛选后整体替换当前能力，执行记录显示选择来源和能力 ID。请求失败或某批判断不完整时，整轮回退到派发或工作模型的建议。

候选包括启用的 AI 专长、任务范围内的项目工具、通过检查的内置与用户技能，以及配置就绪并启用的 MCP 和 HTTP API 扩展工具。工作会话复用扩展管理中的工具参数、鉴权注入和会话停用设置。HTTP API 扩展包括普通请求和脚本化接口，后者沿用扩展自身的 Python 执行机制，审批时请核对其本地读写权限。明确只读和多项目只读批次不开放外部扩展或技能脚本。

第三方技能指南和脚本入口分别选择。选择脚本会附带所属技能，单独选择技能指南不会启用脚本。候选摘要包含技能名称、相对脚本路径和技能描述，不包含脚本源码。每次加载第三方技能、执行技能脚本或调用外部工具，都需经任务审批。切换阶段后按新选择重新注册。

技能脚本沿用 Linux 下的 bubblewrap 和 prlimit 隔离，支持 scripts/ 下的 .py 和 .js，需要相应内置运行时。脚本禁止联网，只能访问明确列出的项目输入文件和隔离环境中的技能资源。只有具备写权限的任务才可指定 writableFiles，审批通过且脚本成功退出后才写回已有的可见文本文件。

### M9.4 中文追问与服务边界

模型服务的添加菜单提供「千问决策服务」，默认填入北京地址。可按实际地域修改并使用该地域密钥。修改已绑定的地址或 ID 后需要重新选择和启用。

### M9.5 引用报告的导出范围

点击已完成报告旁的「引用此报告」，发送「导出为 结果.md」。审批后在原项目目录新建快照，不重新运行模型。更换目录后旧报告不可向新目录导出。

### 工作阶段规划与能力补充

任务派发后，工作模型按目标和依赖规划首个阶段及后续目标。工作会话结合已完成的结果细化下一阶段，已有后续目标时不会因当前阶段返回一段文字就直接结束。阶段切换重新选择能力。

工具是基础能力：阶段选中技能、脚本或专长时，程序自动附带基线工具（list_dir、read_file），千问与工作模型的选型说明也要求分别判断工具；脚本成功执行记入完成依据。工作模型可以用 request_capabilities 说明当前阶段缺少的能力及用途，是否启用千问都可使用。尝试调用本阶段未注册、但仍在候选范围内的工具时也会自动提交补充。候选目录就是授权边界：程序校验安装状态与任务范围，工作模型申请的能力一律补充；千问启用时只做相关性复核并记录确认项，决策不可用时直接放行。申请的 ID 不在目录内时返回原因（写入未授权 / 未开放外部能力 / 不存在）和相近候选。执行记录展示申请、新增项和来源。不重放原调用，实际读写、脚本和扩展调用仍按原有流程审批。每阶段最多补充三次，每次最多六项，同阶段同一能力不重复申请；申请能力和切换阶段不占用任务的工具调用预算。
