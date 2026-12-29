# XChat

基于 Flutter 的跨平台 LLM Agent GUI（Android / iOS / macOS / Windows / Linux）。

- **Agent**：ReAct 模式，工具调用有次数上限；达到上限后自动追加一条对话由模型自判是否继续。
- **API**：OpenAI 兼容，支持 `reasoning_content`（deepseek/kimi/glm/mimo）与 `<think>`（minimax）两种思考模式的显示与**回发**。
- **持久化**：`Documents/XChat/`，会话为 XML（根元素 `chat`，`sandbox` 属性记录目录，文件名为会话 UUID），文本一律 CDATA。
- **Token 统计**：单次写入 `assistant` 的 `input/output/cache`；累计写入 `system` 的 `input/output/cache` 与 `context`。
- **会话功能**：创建向导、会话模板、外部/内置编辑器打开、最近一次 user 消息编辑即重发、克隆到首个 user。

设计细节见 [`DESIGN.md`](DESIGN.md)。

## 目录布局

```
Documents/XChat/
  config.json     应用配置（providers、默认参数、编辑器、主题…）
  sessions/       会话 XML（默认 sandbox，<uuid>.xml）
  templates/      会话模板
  skills/         用户技能（每个子目录一个 SKILL.md）
  logs/
```

## 开发

```bash
flutter pub get
flutter test           # XML 往返 / 会话操作单测
flutter run            # 或 flutter build apk / linux / macos / windows
```

LLM 客户端为仓库内 vendor 的 `packages/llm_api`（provider-agnostic OpenAI 兼容流式客户端）。

## 结构

- `lib/models` — 会话/消息/参数/模板/provider/配置模型
- `lib/data/xml` — 会话与模板的 XML 编解码（CDATA 手写 writer，避免转义与缩进污染）
- `lib/data` — 会话/模板/配置仓库（原子写盘）
- `lib/llm` — provider 工厂与思考回发适配（reasoning_content ↔ think_tag）
- `lib/agent` — ReAct 引擎、事件、内置工具（含沙箱路径守卫、web_search/http_fetch）
- `lib/session` — 会话操作与运行时控制器
- `lib/ui` — 页面与组件（自适应宽窄屏）
- `lib/state` — 全局 AppState

## 会话技能

在「会话技能」中勾选需要的内置技能后，可直接描述任务或使用以下示例。默认不启用。

| 技能 | 示例 |
| --- | --- |
| 深度研究 | `$deep-research 比较两种技术方案，列出证据和来源` |
| 技能创建器 | `$skill-creator 创建一个整理会议纪要的技能` |
| 会话交接 | `$handoff 将进度和未验证事项保存到 HANDOFF.md` |
| 任务规划 | `$task-planner 将项目迁移拆成带验收条件的任务` |
| HTML 可视化 | `$html-visualization 用单文件网页展示这组数据的趋势` |

内置技能随应用更新，可在「技能管理」查看源码、导出 ZIP 或复制为新技能后修改。已有同名用户目录优先，即使内容损坏也不会自动切换。删除该目录后，同名引用将使用内置版本。新建或导入时请使用未占用的名称。联网调研和保存文件仍需启用相应工具。

在「更多 → 技能管理」新建技能或导入单个文件、整个技能目录。导入文件夹会复制其中的资源，请只导入可信的技能专用目录，不要包含密钥或私人资料。导入后可直接编辑源码。外部修改后使用「刷新」检查文件。

例如，创建 `skills/review/SKILL.md`，填写：

```markdown
---
name: review
description: 用户请求代码审查时使用，按严重程度列出问题。
---

先阅读变更和相关测试。每个问题给出文件路径、触发条件和建议的修复方式。
```

技能名与目录名一致，使用小写英文字母、数字和连字符，最长 64 个字符。名称是会话引用的标识，编辑时不可改名。模板、新建会话以及会话菜单的「会话技能」均可多选。建议在首次发送前选好，之后变更会改变提示词，可能增加未命中缓存的输入费用。选择器的 Token 估算只计算技能提示词，不含工具定义及正文。

使用支持工具调用的模型并将工具调用上限设为非零。可直接描述任务或输入 `$review 审查当前变更`。应用按名称排序，把技能名和描述附加到系统提示词。模型通过 `load_skill(name)` 获取正文，通过可选的 `resource` 参数读取技能目录内的 UTF-8 文本，例如 `references/dart.md`。单文件上限为 1 MiB，拒绝符号链接和越界路径。加载计入工具调用次数，不会自动执行脚本或授予其他工具权限。

会话仅保存引用。下次请求重新读取元信息，已加载的正文保留在历史中。禁用技能后，发送给模型的对应历史工具结果替换为不可用提示，本地记录不变。重新启用同名技能时旧记录可能再次进入上下文。请避免用同名技能替换不相关的指南。

### 技能安全扫描与脚本执行

在「更多 → 技能管理 → 技能行菜单 → 安全扫描」查看外部技能的命中位置和原因。技能列表刷新、会话构建技能提示、加载资源及执行脚本时都会检查外部技能。命中提示注入、凭据访问、危险删除、联网外传或动态执行等阻断规则时，技能不会进入可用列表。编辑后刷新即可复查。扫描最多处理 512 个目录项、总计 12 MiB。静态规则可能漏报或误报，请只使用可信来源，并检查脚本及附带资源。

Linux 桌面端需要可用的 `/usr/bin/bwrap` 和 `/usr/bin/prlimit`，以及 XChat 托管的 Node.js 或随应用分发的 Python。启用含 `scripts/*.js` 或 `scripts/*.py` 的技能后，模型可以请求 `skill_run_script`，无需开启 Shell。缺少隔离环境或解释器时不回退到系统命令。其他平台暂不支持脚本执行。

例如技能说明中的 `node scripts/check-ai-patterns.js --check --mode=long 正文/第一章.md` 可由模型发起如下工具调用。

```json
{
  "skill": "story-deslop",
  "script": "scripts/check-ai-patterns.js",
  "args": ["--check", "--mode=long", "正文/第一章.md"],
  "files": ["正文/第一章.md"]
}
```

脚本路径相对技能目录。工作目录只挂载显式列出的会话文件副本，`files` 为只读，需覆盖的已有文件改列在 `writableFiles`。脚本退出码为 0 且原文件内容未变化时才允许写回。多文件按顺序替换，不保证整批回滚。脚本运行时隔离网络，限时 30 秒，标准输出和错误各限 256 KiB。

脚本每次执行都需要审批。启用外部技能的会话还会要求审批除 `load_skill` 和 `datetime` 外的其他工具调用，以降低提示诱导风险。没有审批入口时拒绝执行。模型会收到工具结果，审批前请检查参数、授权文件与可能返回的敏感内容。

### ZIP 迁移与输入补全

- 在「技能管理」右上角选择「导入技能 ZIP」。一个包对应一个技能，入口可以是 `SKILL.md` 或 `目录名/SKILL.md`。使用 YAML 的 `name` 作为安装名，已有同名技能时停止导入，不覆盖本地文件。
- 在技能行的菜单选择「导出 ZIP」。导出包括技能目录下的资源和隐藏文件，分享前请检查内容。包内最多 1024 个条目，压缩前后均不得超过 32 MiB，不支持加密、符号链接或越界路径。
- 在聊天输入框输入 `$`，继续输入技能名前缀筛选。点击候选项，或用 ↑ / ↓ 选择、Tab / Enter 补全、Esc 收起。已有会话只显示启用且可用的技能，不会因为补全修改会话设置。
- 首页快捷输入框列出已安装技能。从候选列表选中技能后，保留相应的 `$技能名` 并发送首条消息即可在新会话中启用。仅粘贴文字不会自动启用技能。首页原有的 AI 专长选择要求仍然适用。
