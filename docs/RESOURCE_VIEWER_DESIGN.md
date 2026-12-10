# XChat · 会话资源查看器（UI 布局设计）

> 状态：**设计稿，未实现**（本轮零 `lib/` 代码改动、零依赖变更）。
> 设计图：`docs/mockups/resource_viewer.html`（可直接用浏览器打开，深浅色可切换）。
> 待 §11 的 P1–P7 拍板后按 §10 分期实施。

---

## 1. 需求

会话里 agent 用 `write_file` / `shell` / python 运行时在**工作目录（sandbox）**产出了图片、视频、音频、
文档、代码等文件；现在用户只能靠会话「更多操作 → 打开工作目录」跳到**系统文件管理器**去看，
既看不到缩略图、也无法在应用内预览，更不知道该会话到底产出了什么。

要一个**会话级的资源查看器**：

- 浏览本会话工作目录里产出的文件（图片 / 视频 / 音频 / 文档 / 表格 / 演示 / 代码 / 其他）；
- 快速预览（图放大、Markdown 渲染、文本/代码高亮、Office 抽文本、音视频元数据 + 播放入口）；
- 从资源回到对话（把某个产出文件**引用到输入区**继续让 agent 加工）。

**不是**要做的东西见 §2.2。

---

## 2. 范围

### 2.1 一期范围

| 项 | 结论 |
| --- | --- |
| 归属维度 | **单个会话**（它的 sandbox）；不做跨会话聚合 |
| 入口 | 会话顶栏标题行右侧的「资源 n」胶囊按钮（n = 产出文件数）；移动端进 `_MobileChatPage` AppBar 动作 |
| 宿主 | 会话主区内**视图切换**（对话 ⇄ 资源），不新增侧栏 Tab、不新增导航项 |
| 数据 | **扫盘**（sandbox 目录递归），不写会话 XML |
| 预览 | 图片 / Markdown / 文本·代码 / Office(docx·xlsx·pptx) 抽文本 / **音视频应用内播放**（走已有的 `webview_all`，见 §11 P2 更新） |
| 操作 | **只读**：预览、引用到输入区、复制路径、系统程序打开；**不做任何写操作** |

### 2.2 明确不做（二期候选）

- 跨会话 / 全局「资源库」（所有 `sandboxs/*` + `projects/*` 的聚合与去重）；
- ~~内嵌视频/音频播放器~~ → **已实现**：用已有的 `webview_all` 内嵌播放，没有新增依赖（见 §11 P2）；
- PDF 内嵌渲染；
- 版本历史 / diff（「这一轮把 `chart.png` 改成了什么样」）；
- 文件重命名、批量移动、目录创建（属于文件管理器能力，越界且危险）；
- 项目工作目录里 `.memory/` 之外的仓库文件全量索引（只按 sandbox 相对路径展示，不建索引桶）。

---

## 3. 术语与数据来源

| 术语 | 定义 | 代码锚点 |
| --- | --- | --- |
| sandbox | 会话的工作目录（项目会话继承项目目录，否则 `<root>/sandboxs/<id>`） | `AppPaths.sessionSandboxDir` / `Session.sandbox` |
| 产出文件 | sandbox 递归可见的文件，排除内部目录（§4.2） | 新增 `SandboxRepository.list` |
| 用户上传 | 位于 `<sandbox>/attachments/` 的附件（含 agent 被要求看的图） | `AgentEngine._storeAttachments`、不变量 26/27 |
| 资源视图 | 本设计新增的会话主区视图 | 新增 `lib/ui/widgets/session_files_view.dart` |

**一期不区分「agent 产出」与「用户拖进来的」**：两者都躺在同一个 sandbox 里，都算产出，
只在 `attachments/` 目录段给出来源标注（§6.1 左导航的「来源」分组按目录段推导，无需落盘）。
若要精确到「哪一轮产出的」，需要往会话 XML 写产出清单 —— 见 P4。

---

## 4. 识别与分类规则（唯一出处在 `models`）

### 4.1 类型判定

按**扩展名**分类，纯函数 `classifySandboxFile(path)` 放 `lib/models/sandbox_file.dart`
（与 `lib/models/sidebar_filter.dart` 同一口径：分类逻辑别在 widget 里现算）。

| 类型 | 扩展名 | 图标 |
| --- | --- | --- |
| 图片 | png jpg jpeg webp gif bmp | `image_outlined` |
| 视频 | mp4 webm mov mkv avi | `movie_outlined` |
| 音频 | mp3 wav m4a aac flac ogg | `graphic_eq` |
| 文档 | md txt rst doc docx | `description_outlined` |
| 表格 | csv tsv xls xlsx json jsonl | `table_chart` |
| 演示 | ppt pptx | `slideshow_outlined` |
| 代码 | dart py js ts go rs c cpp h java sh sql html xml yaml toml ini | `code` |
| 其他 | 以上不命中 | `insert_drive_file_outlined` |

> 图片扩展名与 `lib/agent/tools/image_attach.dart` 的 `_imageExtensions` 一致；
> Office 三类直接复用 `office_text.dart` 的 `isOfficeExtension` / `extractOfficeText`，
> **不要**在查看器里再写一份 zip 解析。`doc/xls/ppt/pdf` 属一期不可预览，卡片显示
> 「需外部打开」并给出系统程序打开按钮（不可预览 ≠ 不显示）。

### 4.2 扫描规则（沿用 `ExternalDocRepository.scanDirectory` 的纪律，阈值不同）

纪律一致：**只 `stat` 不读正文**、跳过 `.` 开头与符号链接（`followLinks: false`）、
单个子目录读失败只跳过不让整次扫描失败、结果带 `truncated` 标志。
**阈值故意比外部 md 扫描大**（那边是 `kExternalScanMaxDepth = 3` / `kExternalScanMaxFiles = 800`，
因为 md 文件扁平；sandbox 里 `charts/`、`reports/`、`runs/2026-11/` 这类嵌套更常见）：

- 递归深度 ≤ 4；条目 ≤ 2000（超限 → 顶部黄条「已截断，建议用目录导航收窄」）；
  两个阈值写成 `lib/data/sandbox_repository.dart` 顶部的 `kSandboxScanMaxDepth` /
  `kSandboxScanMaxFiles`，别散在 UI 里；
- 跳过：以 `.` 开头的目录（`.git` `.venv` `.memory` 等）、`__pycache__`、`node_modules`、
  `build`、`dist`、符号链接（`followLinks: false`，防环）；
- **默认跳过** `<sandbox>/attachments/`（用户输入不算产出），左导航「包含上传附件」开关可打开；
- 只 `stat`，不读正文；预览时才读，文本类上限**复用已有的 `kMaxTextAttachmentChars`**
  （200k 字，`lib/models/message_attachment.dart`）—— 同一口径，不再新增一个常量；
  截断时给「用外部编辑器打开完整文件」；
- sandbox 不存在/不可读 → 空态里给出真实错误一行（不静默显示「还没有产出」）。

### 4.3 排序与搜索

- 排序：修改时间（默认倒序）/ 名称 / 大小 / 类型；点表头切换；
- 搜索：文件名与相对路径子串匹配（大小写不敏感），纯函数 `sandboxFileMatchesQuery`；
- 分组：不分组（平铺）/ 按类型 / 按目录 / **按轮次**（二期，依赖 P4 的产出清单）。

---

## 5. 入口与导航

### 5.1 桌面入口：会话顶栏的「资源 n」胶囊

`_Header`（`lib/ui/pages/home_page.dart`）第一行现在是「会话标题」独占一行，右侧空着 ——
放一枚紧凑胶囊，与现有的 `UsageBadge` 同一视觉语言（`labelMedium` + `surfaceContainer` 底）：

```
┌ 顶栏（_Header）────────────────────────────────────────────────────┐
│ 重构后的会话标题                                    [ 🗂 资源 12 ] │
│ [token 用量 badge]                    [⚙ 等级] 工具 8/40          │
└───────────────────────────────────────────────────────────────────┘
```

- **常驻**（不因为 `n == 0` 就消失）：`n == 0` 时显示 `资源`，无角标；
  这样空态也有入口，用户知道「这里能看文件」；
- `n` = 上次扫描的产出文件数（`_Header` 只读缓存计数，**不在 build 里扫盘**）；
- 有**未看过的新产出**时胶囊右上角一个主色小圆点（agent 正在跑、每轮结束重扫后置位）；
- tooltip：「本会话的产出文件（12 个）· <sandbox 相对短路径>」。

> **不往侧栏顶行加按钮**：顶行已挤到 288px 的密度下限（`GOTCHAS.md` 侧栏顶行一条），
> 第 7 个按钮只能继续往「更多」菜单收。会话「更多操作」菜单里加一项
> 「产出文件」（与「打开工作目录」并列，后者保留）作为第二入口。

### 5.2 视图切换：对话 ⇄ 资源

复用任务式会话已有的**返回条**模式（`TaskChatHeader`），不新增路由：

```
_SessionChatPanelState._view = chat | files     （切换只 setState，会话与 controller 不动）
```

- 资源视图 = **返回条 + 三栏浏览区 + 底部输入区**（输入区保留，见 D-B）；
- 返回条样式与任务返回条一致：`‹ 返回对话 · 会话名 · 12 个文件 · 86.4 MB`，
  右侧 `[刷新] [⋮ 菜单（含「打开工作目录」/「在系统文件中显示」）]`；
- 切换会话时 `_view` 复位成 `chat`（不跨会话记住）；
- `Key('chat-view-files-toggle')` / `Key('chat-view-back')` 便于测试。

### 5.3 移动端

`_MobileChatPage`（窄屏会话页）AppBar `actions` 加同一枚图标按钮 →
**push 一个全屏资源页**（与 `_MobileNotePage` 同构：`MaterialPageRoute` + `Scaffold(appBar:)`），
因为窄屏放不下三栏，用栈导航更符合移动端习惯；系统返回键回对话。

---

## 6. 布局

### 6.1 桌面（≥ 1200）：三栏 + 底部输入区

```
┌ 会话主区（资源视图）───────────────────────────────────────────────────────┐
│ ‹ 返回对话 · 重构登录流程    12 个文件 · 86.4 MB        [↻] [⋮]            │ 36  返回条
├───────────┬─────────────────────────────────────────────┬─────────────────┤
│ 导航 184  │ 工具条 44                                    │ 预览 380        │
│           │ [🔍 搜索文件名/路径]  分组▾  排序▾  [▦][☰]   │                 │
│ 类型      │─────────────────────────────────────────────│ ┌─────────────┐ │
│ ● 全部 12 │ ▾ 图片 (5)                                   │ │  大图/渲染   │ │
│ ○ 图片  5 │ [▦chart.png][▦loss.png][▦diag.webp][▦…]     │ │             │ │
│ ○ 视频  1 │ [▦hero.mp4]  ▶ 0:42   ← 网格 132×132        │ └─────────────┘ │
│ ○ 音频  1 │ ▾ 文档 (3)                                   │ report.md       │
│ ○ 文档  3 │ [▦report.md][▦plan.docx][▦notes.txt]         │ reports/…       │
│ ○ 表格  1 │ ▾ 代码 (2)                                   │ 128 KB · 2 分钟前│
│ ○ 其他  1 │ [▦main.py]                                   │ [引用][复制][↗] │
│           │                                             │ [↗ 外部打开]    │
│ 目录      │                                             │                 │
│ ▸ reports/│        （中栏独立滚动，右侧吸附滚动条）      │ 元数据 ▾        │
│ ▸ data/   │                                             │ 路径/大小/时间   │
│ ▸ attach…/│                                             │ 类型/可预览性    │
│           │                                             │                 │
│ ☑ 含上传  │                                             │  ‖  ← 收起成竖轨 │
├───────────┴─────────────────────────────────────────────┴─────────────────┤
│ [输入区（与对话视图同一个 InputArea，保持发送能力）]                       │
└───────────────────────────────────────────────────────────────────────────┘
```

尺寸与降级：

| 断点 | 左导航 | 预览栏 | 说明 |
| --- | --- | --- | --- |
| ≥ 1200 | 184 | 380（可收起 → 40 竖轨） | 标准三栏 |
| 1000–1199 | 收成顶部**类型 chips 行**（高 40） | 340 | 中栏优先 |
| 820–999 | chips 行 | 0（预览走**预览弹窗**） | 点条目直接进预览弹窗 |
| < 820（移动端） | chips 行 | 0 | push 全屏路由 + 全屏预览 |

- 中栏网格：`crossAxisExtent ≈ 132`（`LayoutBuilder` 自适应，最少 3 列），
  卡片 = 缩略图 132×92（`BoxFit.cover`）+ 名称 1 行省略 + `大小 · 相对时间` 11px；
- 中栏列表：行高 40，列 = 图标 / 名称 / 类型 / 大小 / 修改时间 /（悬停浮现操作）；
  表头可点排序；
- 选中态：主色 10% 底 + 主色 1.5px 描边（与 `listTileTheme.selectedTileColor` 同源）；
- 悬停才显示行内操作按钮（网格卡片右上角 `⋮`），避免视觉噪音。

### 6.2 左导航（184）

- **类型**段：8 项 + 「全部」，带计数，**单选**（点已选中 = 回到全部）；
- **目录**段：sandbox 相对路径树（只展开有文件的层），同样带计数；
- 底部一个开关：**「包含上传附件」**（默认关，即隐藏 `attachments/`）；
- 顶部不留搜索框（搜索属于中栏工具条，避免两个搜索焦点）。

### 6.3 右预览栏（380）

- 头：文件名（1 行）+ 相对路径（11px，可点复制）；
- 体（按类型）：
  - 图片 → `InteractiveViewer`（缩放 1–6，双击复位，与 `message_bubble._showFullscreen` 同参数）；
  - Markdown → **`markdownView()`**（不变量：不许另写渲染器，`GOTCHAS.md` §8）；
  - 文本/代码 → 等宽 `SelectableText` + `highlight` 高亮（超过 `kMaxTextAttachmentChars` 截断）；
  - Office → `extractOfficeText()` 结果按纯文本渲染 + 一行说明「已抽取正文，样式与图片丢失」；
  - 视频/音频 → **元数据卡**（类型图标 48px + 大小/时长若可得 + 相对路径）+
    主按钮「用系统程序播放」，明确写「应用内播放未实现」（P2）；
  - 不可预览（pdf / 二进制）→ 同一张元数据卡 + 「在系统文件中打开」；
- 动作条：`[引用到对话]` `[复制路径]` `[↗ 外部打开]`（**一期不放删除/重命名**，见 P5）；
- 「元数据」折叠段：绝对路径、大小（人类可读）、修改时间、创建时间（可得时）、MIME；
- 收起 → 40px 竖轨（图标 + 竖排「预览」），与笔记 AI 竖轨同一形态（不变量 21 的思路）；
- 未选中任何文件 → 预览栏显示「选择一个文件即可预览」+ 最近 3 个产出的快捷列表。

### 6.4 预览弹窗（覆盖层）

点网格缩略图**双击 / 移动端单击**、或预览栏大图区点击 → 弹出预览：
**桌面端 = 居中弹窗**（上限 1240×900、离窗口边缘 ≥48，点蒙层即关），
头栏 ⤢（或键盘 `F`）切**整屏 ⇄ 弹窗**（整屏态下 `Esc` 先还原、再按才关窗），
窗口小于 760×520 时直接**整屏覆盖层**（弹窗太挤）；实现见
`session_files_view.dart` 的 `_FilesOverlayState._overlayShell`。

> ⚠️ 另有一条**原生层**的规定：HTML5 视频控件自带的「全屏」按钮在 WebKitGTK 上会把
> **宿主窗口**直接 `gtk_window_fullscreen()`（视频没变大、CSD 头栏消失 ⇒ 回不来）。
> `linux/runner/my_application.cc` 的 `on_window_state_event` 一律否决宿主全屏，
> 想要更大的画面请用上面那个 ⤢（实测 `enter-fullscreen` 信号里 `stop_emission` 拦不住，
> 别改用那个）。

```
┌ ✕ · chart.png · reports/chart.png · 128 KB · 2 分钟前 · 1/5 ─────────────┐
│                                                                           │
│                        （图片 / 渲染后的文档）                             │
│              ‹                                        ›                   │
├───────────────────────────────────────────────────────────────────────────┤
│  120%  [−][+]  [适合窗口]      [引用到对话] [复制] [↗ 外部打开]            │
└───────────────────────────────────────────────────────────────────────────┘
```

- 键盘：`←`/`→` 在当前筛选结果内翻页、`Esc` 关闭、`+`/`-` 缩放；
- 翻页范围 = **当前筛选+排序后的列表**（所见即所得，不是整个 sandbox）；
- 视频/音频在覆盖层里也只给元数据卡 + 外部打开（一期）。

### 6.5 「引用到对话」

复用已有的 `InputAreaState.stagePaths([绝对路径])`（拖拽与「附件」按钮的同一条路径，
不变量 26/27：已在 sandbox 内的文件**原地引用**，不再复制）。
点击后：资源视图**不切换**（输入区就在下方，芯片立刻可见），SnackBar「已添加到输入区」。

---

## 7. 交互细节

| 交互 | 行为 |
| --- | --- |
| 进入资源视图 | 后台扫盘（不阻塞 UI），中栏骨架屏 12 个格子；完成后填网格 |
| 每轮对话结束 | `_Header` 的计数与顶栏圆点更新（`SessionController` 结束后重扫一次，debounce 800ms） |
| 刷新按钮 | 强制重扫；扫完 SnackBar「已扫描 · 12 个文件 · 86.4 MB」 |
| 单击条目 | 选中 + 右栏预览（不打开覆盖层） |
| 双击条目 | 预览弹窗（桌面居中 / 窄窗口整屏） |
| 拖拽文件进资源视图 | 交给 `InputAreaState.stagePaths`（与 `FileDropZone` 同一路径，不新增落盘行为） |
| 写操作 | **一期全部不做**（不删除、不重命名、不移动、不新建）——查看器是只读的；需要改文件去系统文件管理器 |
| 文件在磁盘上被外部删了 | 卡片置灰 + 「文件已不存在」，**不代用户清理**（刷新后自然消失） |
| 预览读不了的磁盘文件（被外部删了） | 卡片置灰 + `broken_image_outlined` + 「文件已不存在」；刷新时消失 |
| 长路径 | 一律显示**相对 sandbox 的路径**；绝对路径只在元数据段与 tooltip 里 |
| 无 sandbox（会话还没跑过任何工具） | 空态：图标 + 「这个会话还没有产出文件」+ 说明「agent 用 `write_file` / `shell` 写入工作目录的文件会出现在这里」+ 按钮「打开工作目录」 |

---

## 8. 状态与主题

- 状态全集：初始加载（骨架）/ 空（无 sandbox、sandbox 空、筛选后为空——**三种文案不同**）/
  扫描截断（黄条）/ 读失败（单卡片级降级，不整页报错）/ 大文件提示；
- 深浅色都只用 `Theme.colorScheme`（`surfaceContainer` 系列 + `outlineVariant` 分隔线 +
  `primary` 10% 选中底），**不新增硬编码色值**（`AppTheme._build`）；
- 圆角沿用 8/12/16；侧栏 288 不变；
- 图标全用 Material Icons（设计图里用等价 SVG）；
- 无障碍：每个卡片 `Semantics(label: '文件名, 类型, 大小, 修改时间')`，
  工具条控件都有 `tooltip`。

---

## 9. 与既有架构的贴合（改动面）

| 层 | 新增/改动 | 说明 |
| --- | --- | --- |
| `models` | 新增 `lib/models/sandbox_file.dart` | `SandboxFile` + `classifySandboxFile` + `sandboxFileMatchesQuery` + `groupSandboxFiles`（纯函数、可单测） |
| `data` | 新增 `lib/data/sandbox_repository.dart` | **只读**：`list(sandbox)` 扫描 / `readTextPreview`（一期不提供任何写接口，见 P5）；**不变量 2：UI 不碰 FS，一律经 repository** |
| `state` | `AppState` 暴露 `sandboxRepository`；`SessionController` 加 `producedFileCount`（扫盘缓存，turn 结束刷新） | 不新增全局状态对象 |
| `ui.widgets` | 新增 `session_files_view.dart`（三栏）/ `file_preview_pane.dart` / `file_kind_chip.dart` | 复用 `markdownView()`、`extractOfficeText()`、`openInEditor`/`openDirectory` |
| `ui.pages` | 改 `home_page.dart`：`_Header` 加胶囊入口 + `_SessionChatPanelState._view`；新增 `_MobileFilesPage` | 与 `_MobileNotePage` 同构 |
| XML / 索引 | **零改动** | 不 bump `CatalogIndex.version`，不动会话 XML（P4 若要按轮次分组才需要） |
| 文档 | `FEATURES.md` §7 一行、`DESIGN.md` §11.7 补一句「应用内资源查看器」 | 实施时同步 |

---

## 10. 分期建议

| 阶段 | 内容 | 验收 |
| --- | --- | --- |
| **V1 数据层** | `SandboxFile` 模型 + 分类/搜索/分组纯函数 + `SandboxRepository` **只读**扫描 | 单测：分类表命中、深度/数量上限、跳过规则、路径不可达、排序稳定性 |
| **V2 桌面浏览** | 入口胶囊 + 返回条 + 三栏布局（导航/网格/列表）+ 状态全集 | widget 测试：计数出现、点条目右栏预览、类型筛选生效、Esc 返回对话 |
| **V3 预览** | 图片 / Markdown / 文本代码 / Office 抽取 + 预览弹窗 + 键盘翻页 | widget 测试：四类各一例、覆盖层左右翻页、截断提示 |
| **V4 打通对话** | 引用到输入区 + turn 结束重扫 + 未读圆点 + 系统程序打开 | widget 测试：引用后输入区出现芯片、扫描在后台不阻塞 |
| **V5 移动端** | AppBar 入口 + push 全屏资源页 + 全屏预览 | `test/*_mobile_test.dart` 追加一例 |

---

## 11. 待拍板项

| # | 问题 | 本稿默认（推荐） | 备选 |
| --- | --- | --- | --- |
| **P1** | 宿主形态 | 会话主区内**视图切换**（对话⇄资源），复用任务返回条 | ①右侧常驻边栏 320/44（像笔记 AI）②独立路由页 + 侧栏「更多」入口 |
| **P2** | 视频/音频 | ~~一期不引播放器依赖，元数据卡 + 外部程序播放~~ → **实施时被用户改口**（「程序内置支持打开图片/视频/音频/md 文件」）：**应用内播放，但不新增依赖** —— 复用搜索功能已有的 `webview_all`（Android/Linux/Windows/macOS 系统 WebView + HTML5 原生控件）；仍**不引** `video_player`/`audioplayers`/`media_kit`。WebView 引擎不可用时退化成提示卡 + 外部打开 | 引 `video_player`/`audioplayers` 内嵌播放（要加依赖与平台权限，未选） |
| **P3** | PDF | 一期不可预览，只给外部打开 | 引 `pdfrx` 之类做内嵌渲染 |
| **P4** | 「产出」的口径 | **只扫盘**（磁盘是事实，零 XML 改动，旧会话立即可用） | 会话 XML 记 `<outputs>` 清单 → 可按轮次分组 + 精确到「agent 写的」，但要处理「文件被外部删掉/改名」的陈旧问题 |
| **P5** | 删除 / 重命名 | ~~只给删除~~ → **已拍板：一期一个写操作都不做**，查看器只读 | 二期再评估删除（需回收目录或「移到 trash/」语义，对齐 `AppState._recycleSandbox` 的做法） |
| **P6** | 全局资源库（跨会话） | 二期，入口再考虑放侧栏「更多」 | 一期就做（要把 `sandboxs/*` 全扫一遍，性能与隐私都要重设计） |
| **P7** | `attachments/` | 默认**不显示**，左导航一个开关包含进来 | 默认显示并打「上传」标签 |

## 12. 实施时必须规避的坑

- Markdown 预览**必须**走 `markdownView()`，自己接 `MarkdownBody` 会把
  `GOTCHAS.md` §8 的表格列宽/复制换行坑全部重踩一遍；
- 扫盘绝不能在 `build` 里同步做，也不能用 `Directory.list()` 的同步遍历；
  一律 `await` + 分片，UI 走骨架屏；
- 计数显示走缓存（`SessionController`），每次重建都扫盘会让长会话列表掉帧；
- 引用到输入区走 `stagePaths`，**别**在这里再复制一份文件进 `attachments/`
  （不变量 27）；
- 移动端整屏页面**不要**自己再躲状态栏（不变量 24：`XChatApp.builder` 已预留 padding）；
- widget 测试里的真实文件 IO 必须包在 `tester.runAsync` 内，否则会挂死（GOTCHAS §14）；
- **Linux 的内嵌播放会「炸整个进程」，不是可捕获的异常**：WebKitGTK 建 GBM EGL
  display 失败时（NVIDIA 专有驱动 + mesa 无对应 DRI 驱动）走的是
  `abort()`，日志为 `Could not create GBM EGL display: EGL_NOT_INITIALIZED.
  Aborting...`。两道防线都在代码里，**别拆**：
  ① `linux/runner/main.cc` 启动时 `setenv(WEBKIT_* , "1", 0)` 关掉 GBM/dmabuf
  路径（实测 `WEBKIT_DISABLE_COMPOSITING_MODE` 挡不住，别拿它当解药）；
  ② `file_preview_stage.dart` 的硬崩探针 `kMediaWebViewProbeKey`（置位在建会话前、
  清位在软失败与 `dispose`）——残留即上次硬崩，本次只给提示卡 +「重试内置播放」。
  画面能否真放出来还看系统 GStreamer 解码器（H.264/AAC 需 `gstreamer1.0-libav`），
  缺解码器是黑屏不是崩溃。详见 `GOTCHAS.md` §39。
