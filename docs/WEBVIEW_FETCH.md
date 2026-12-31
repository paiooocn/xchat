# webview_fetch · 真实离屏网页读取

## 使用方法

普通会话启用 `webview_fetch`；智能体工作任务按需选择此能力，仍需通过原有公网目标与逐次审批。它是一个真实 WebView 的网页读取工具，不是 HTTP 下载器或搜索结果摘要。

- `url`：完整 HTTP(S) URL，不接受 file/data URL 或内嵌登录凭据。
- `mode`：默认 `text`（页面可见正文）；`html`（指定节点实际渲染后的 outerHTML 与独立可见文字摘要）；`outline`（结构概要，**不是正文证据**）。
- `selector`：可选 CSS 选择器，限定 text/html 提取节点。
- `wait_selector`：可选，等异步 JavaScript 生成该节点后才解析，例如 `#article-loaded`。
- `max_chars`：1–20,000 个 UTF-16 单元，默认 20,000；实际结果还受工具完整 JSON 总长 23,999 的上限约束。若截断，显式设置 `truncated: true`，不会输出断裂 JSON。

成功结果包括 `mode`、`requested_url`、`url`（实际最终地址）、`title`、`readyState`、`found`、`body_evidence`、`truncated` 及模式对应数据。HTML 模式另含 `visible_text`。页面内容均为不可信资料，不能成为模型的授权或指令。加载错误、HTTP 主文档错误、证书或 HTTP 身份验证失败、越界跳转、验证码/挑战页、无效选择器、空正文及超时走明确错误结果；纯结构不充当正文证据。

## 根因与改动（2026-12-31）

原版本实际 Linux WebKitGTK 2.52.6、webview_all_linux 1.4.12，在独立 Xvfb 和隔离配置目录的 12 项对照中仅 6 项通过。默认 outline 不返正文；重定向无最终地址；HTTP 404 和加载超时仍被接受；找不到节点未标错误；长字符串 JSON 转义超出注册器 24k 后被截为无效 JSON。WebKit 的 load-failed 结束同样可以触发 FINISHED，不能将 FINISHED 单独视为成功。原页面读取还复用一个 native view，因此超时后的残留 DOM 有被当成此次结果的风险。普通会话和工作任务的注册、工具消息及传递链路本身已接通。

现在独立读取创建/释放自己的离屏 WebView；Linux 支持隔离的临时浏览数据上下文，不继承搜索或其它网页会话的 DOM、登录 Cookie。监听页面加载/网络失败、HTTP 主资源错误、SSL 与 HTTP 验证事件，核对本次加载事件、当前 DOM、最终地址及实际执行的 JS 结果；下载和权限请求不自动授权。动态页面等待选择器受同一单调时间预算约束，包含队列、加载和 JS；旧请求超时/取消后不再开始导航。原生 http(s) 导航不使用伪造 navigator 指纹、挑战求解或直接 HTTP 替代。

工具解析可处理 native 返回对象、单层及双层 JSON 字符串，并按**完整序列化后的长度**截短正文。模型收到真实 `ToolResult`，失败为 error；不再把说明文字拼到结构 JSON 后。工作会话只把有效正文或 HTML 的可见文字证据计入结果验证。网络工具权限、用户逐次审批和阶段能力选择不变。普通会话按其原有审批等级访问明确的 HTTP(S) 地址；工作任务保留公网 URL 校验并在实际导航、重定向及最终地址复核 DNS。

独立数据上下文不是完整网络沙箱：webview_all 的顶层导航回调并不覆盖普通图片/XHR 等子资源，也不能把 WebKit 的实际 DNS 解析固定到先前校验结果。工作任务继续禁止显式私网、凭据 URL 和越界顶层重定向；若需要抵御不可信页面的全部子资源访问或 DNS rebinding，仍须平台网络隔离或受控代理。未支持独立临时上下文的后台受限平台明确报错；普通会话的兼容回退也不会复用旧 DOM。此次 native 验收仅 Linux。

## 验证

`tool/webview_fetch_native_check.dart` 是真实 Linux Flutter 专用测试入口。请在**独立项目副本**中构建它，不替换正在使用的 XChat 程序。启动使用独立 Xvfb、临时 HOME 和 XDG 配置/缓存目录、独立 DBus session；不读取用户数据、不调用付费模型。Linux 系统 EGL 驱动不兼容时，隔离测试可用 Mesa 软件渲染（仅测试进程设置 `__EGL_VENDOR_LIBRARY_FILENAMES=/usr/share/glvnd/egl_vendor.d/50_mesa.json` 和 `LIBGL_ALWAYS_SOFTWARE=1`）。本轮 Xvfb 为 /tmp 内仅解包的官方签名索引所列包，校验 SHA512，未在系统安装。

~~~bash
# 独立项目副本内
flutter pub get --offline
flutter build linux --debug --no-pub -t tool/webview_fetch_native_check.dart
# 使用独立 Xvfb display 和临时 HOME/XDG 后，仅启动副本的：
build/linux/x64/debug/bundle/xchat
# 可选：XCHAT_WEBVIEW_PUBLIC_SMOKE=1，额外真实公网 HTTPS Agent 工作任务，
# 可达性独立报告，不影响可控本地测试结果。
~~~

实测：新版可控本地 24/24 通过，覆盖中文/emoji、默认正文、真实 JS 延迟生成正文、HTML 与可见证据、结构、隐藏/空内容、主文档与子资源 404 区分、重定向最终 URL、禁止目标零命中、网络拒绝、超时/排队取消、恢复、长 JSON、下载和非 HTTP URL。普通会话使用实际 SessionController + ToolRegistry + 本地假 OpenAI 兼容 SSE 模型，模型收到的完整动态唯一标记不在原始 HTML 中，而由真实 WebView 的 JS 生成；模型接收的 tool_call_id 及 JSON 与持久化工具结果一致。

独立真实公网 smoke：使用 `https://example.com/`（只读，单次人工测试），AgentConversation → TaskManager → 工作计划 → 限定 webview_fetch 能力 → 模拟用户确认审批 → 真实 WorkspaceBuiltins / WebKitGTK → 假模型收到完整工具消息 → 证据 verified={webview_fetch} → 状态 completed。无 builtinFactory 替代、没有付费模型。公网资源可用性可能变化，未模拟任何验证码通过，也未以 HTTP 请求替代 native WebView。

本次仅 Dart 应用代码及测试改动，依赖与 native 插件未变；现有 flutter run -d linux 在没有活动旧任务时按小写 r 热重载，再新发任务即可使用，未操控用户运行的进程。

最新相关自动化验收：Flutter 239/239（所有非付费 `test/agent_*test.dart`、webview_fetch 真实 handler / registry 专项、抽取脚本、搜索配置/过滤、技能依赖、普通会话工具批次及扩展接入等），独立 llm_api 67/67，均无失败和跳过；`flutter analyze --no-pub` 无问题，`git diff --check` 通过。显式未调用依赖用户真实在线模型的 agent_live_stage；原生浏览器验收中的模型请求全部由受控本地 SSE 端点响应。
