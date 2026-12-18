/// 扩展应用「脚本化 HTTP 接口」的**纯逻辑**与契约（不含 IO）。
///
/// 两种脚本执行方式（由 [ExtensionToolState.execMode] 决定）：
/// * `preprocess`：脚本把模型填的参数变换成**同一张参数表**的取值，
///   stdout 输出 `{"arguments": {...}}`；随后宿主照旧校验 / allowlist / 发请求；
/// * `script`：脚本自己完成整个调用（可多步 / 轮询），stdout 输出
///   `{"text": "...", "images": [{"base64": "...", "mime": "image/png"}],
///     "files": [{"name": "a.bin", "base64": "..."}]}`。
///
/// 两档共用：stdin 传 `{"args": {...}}`（JSON）；槽位值 / 服务地址 / 鉴权头
/// 由宿主经环境变量注入（脚本里**不要**硬编码密钥、也不要打印它）。
/// 脚本是用户 / Agent 写的受信任代码（与 MCP stdio 子进程同一信任模型）。
///
/// 执行器本期只有 Python（[kExtScriptLangPython]）；以后若接入 Lua 等执行器，
/// 只需在 `lib/agent/mcp/extension_script_runner.dart` 里加一个分支，
/// 协议（stdin/stdout/环境变量）与 UI 都不用变。
library;

import 'dart:convert';

import 'extension_app.dart';
import 'extension_http.dart';

/// 脚本执行器语言标识（本期仅 Python 3）。
const String kExtScriptLangPython = 'python';

/// 脚本文件扩展名。
const String kExtScriptFileExt = '.py';

/// 由工具名派生的脚本文件名（只留安全字符）。
String extensionScriptFileName(String toolName) {
  final clean = toolName.trim().replaceAll(RegExp(r'[^A-Za-z0-9_-]+'), '_');
  final base = clean.isEmpty ? 'tool' : clean;
  return '$base$kExtScriptFileExt';
}

/// 工具实际使用的脚本文件名（已声明 `scriptFile` 优先，便于工具改名不丢脚本）。
String extensionToolScriptFileName(ExtensionToolState tool) {
  final declared = tool.scriptFile.trim();
  if (declared.isNotEmpty) return declared;
  return extensionScriptFileName(tool.name);
}

/// 传给脚本 stdin 的 JSON。
String buildExtensionScriptStdin(Map<String, Object?> arguments) =>
    jsonEncode(<String, Object?>{'args': arguments});

/// 宿主写进 `extensions/scripts/_lib/` 的 helper 模块名（脚本 `from xchat_api import …`）。
const String kXchatApiHelperModule = 'xchat_api.py';

/// `xchat_api` helper（只用 Python 标准库，无第三方依赖）。
///
/// 宿主注入的环境变量：
/// * `XCHAT_API_BASE` — 已解析 `${VAR}` 的服务基础地址；
/// * `XCHAT_API_HEADERS` — JSON：已解析的请求头（含鉴权，**不要打印**）；
/// * `XCHAT_ALLOWED_HOSTS` — 逗号分隔的允许主机（空 = 不限制）；
/// * `XCHAT_SANDBOX` — 会话工作目录（= 脚本 cwd）；
/// * `XCHAT_TOOL` / `XCHAT_EXEC` — 工具名 / 执行方式；
/// * 所有槽位值也会作为环境变量注入（同 MCP stdio 子进程的信任模型）。
const String kXchatApiHelperSource = r'''"""xchat_api - XChat 扩展脚本助手（只用 Python 标准库）。

宿主在启动脚本前注入环境变量：
  XCHAT_API_BASE        服务基础地址（已解析 ${VAR}）
  XCHAT_API_HEADERS     JSON：鉴权等请求头（脚本不要打印它）
  XCHAT_ALLOWED_HOSTS   逗号分隔的允许主机列表（空 = 不限制）
  XCHAT_SANDBOX         会话工作目录（脚本的 cwd）
  XCHAT_TOOL            工具名
  XCHAT_EXEC            preprocess | script
槽位（含密钥）也会作为环境变量注入——不要把它们的值写进 stdout/stderr。
"""
import json
import os
import sys
import urllib.error
import urllib.parse
import urllib.request

BASE_URL = os.environ.get("XCHAT_API_BASE", "").strip()
try:
    HEADERS = json.loads(os.environ.get("XCHAT_API_HEADERS", "{}") or "{}")
except Exception:
    HEADERS = {}
ALLOWED_HOSTS = [
    h.strip().lower()
    for h in os.environ.get("XCHAT_ALLOWED_HOSTS", "").split(",")
    if h.strip()
]
SANDBOX = os.environ.get("XCHAT_SANDBOX", "").strip()


def read_args():
    """读取宿主经 stdin 传来的模型参数：{"args": {...}}。"""
    raw = sys.stdin.read()
    if not raw.strip():
        return {}
    data = json.loads(raw)
    if isinstance(data, dict) and isinstance(data.get("args"), dict):
        return data["args"]
    return data if isinstance(data, dict) else {}


def emit(text="", images=None, files=None, arguments=None):
    """输出脚本协议 JSON（写到 stdout）。"""
    payload = {}
    if arguments is not None:
        payload["arguments"] = arguments
    if text:
        payload["text"] = text
    if images:
        payload["images"] = images
    if files:
        payload["files"] = files
    sys.stdout.write(json.dumps(payload, ensure_ascii=False))


def _check_host(uri):
    host = (uri.hostname or "").lower()
    if ALLOWED_HOSTS and host not in ALLOWED_HOSTS:
        raise ValueError(
            "目标主机 %s 不在允许列表 %s 里" % (host, ",".join(ALLOWED_HOSTS))
        )


def build_url(path, query=None):
    if path.startswith("http://") or path.startswith("https://"):
        url = path
    else:
        base = BASE_URL or ""
        if not base:
            raise ValueError("未设置 XCHAT_API_BASE，且 path 不是绝对地址")
        if path.startswith("?"):
            url = base.rstrip("/") + path
        else:
            url = base.rstrip("/") + "/" + path.lstrip("/")
    if query:
        parsed = urllib.parse.urlsplit(url)
        pairs = urllib.parse.parse_qsl(parsed.query, keep_blank_values=True)
        for key, value in query.items():
            if value is not None:
                pairs.append((str(key), str(value)))
        url = urllib.parse.urlunsplit(
            (parsed.scheme, parsed.netloc, parsed.path, urllib.parse.urlencode(pairs), parsed.fragment)
        )
    return url


def request(method, path, query=None, body=None, headers=None, timeout=60):
    """发一次 HTTP 请求并返回响应文本；非 2xx 抛 RuntimeError。"""
    url = build_url(path, query)
    uri = urllib.parse.urlsplit(url)
    _check_host(uri)
    merged = dict(HEADERS)
    if headers:
        merged.update(headers)
    data = None
    if body is not None:
        data = json.dumps(body, ensure_ascii=False).encode("utf-8")
        merged.setdefault("Content-Type", "application/json; charset=utf-8")
    req = urllib.request.Request(url, data=data, method=method.upper(), headers=merged)
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            raw = resp.read()
            charset = resp.headers.get_content_charset() or "utf-8"
            return raw.decode(charset, errors="replace")
    except urllib.error.HTTPError as err:
        raw = err.read()
        text = raw.decode("utf-8", errors="replace")
        raise RuntimeError("HTTP %s: %s" % (err.code, text[:2000]))


def get(path, **kw):
    return request("GET", path, **kw)


def post(path, body=None, **kw):
    return request("POST", path, body=body, **kw)


def put(path, body=None, **kw):
    return request("PUT", path, body=body, **kw)


def patch(path, body=None, **kw):
    return request("PATCH", path, body=body, **kw)


def delete(path, **kw):
    return request("DELETE", path, **kw)
''';

/// `preprocess` 脚本的输出：必须是 `{"arguments": {参数名: 值, ...}}`。
Map<String, Object?> parsePreprocessScriptOutput(String stdout) {
  final text = stdout.trim();
  if (text.isEmpty) {
    throw const FormatException('预处理脚本没有输出（需要输出 JSON：{"arguments": {...}}）');
  }
  final Object? decoded;
  try {
    decoded = jsonDecode(text);
  } catch (_) {
    throw FormatException('预处理脚本输出不是合法 JSON：${_clipScriptText(text)}');
  }
  if (decoded is Map && decoded['arguments'] is Map) {
    return Map<String, Object?>.from(decoded['arguments'] as Map);
  }
  throw FormatException('预处理脚本输出需要形如 {"arguments": {...}}：${_clipScriptText(text)}');
}

/// `script` 输出里的一张图片（base64）。
class ExtensionScriptImage {
  const ExtensionScriptImage({required this.base64Data, this.mimeType = 'image/png'});

  final String base64Data;
  final String mimeType;
}

/// `script` 输出里的一个文件（base64，宿主存进 `downloads/`）。
class ExtensionScriptFile {
  const ExtensionScriptFile({required this.name, required this.base64Data});

  final String name;
  final String base64Data;
}

/// `script` 脚本的解析结果。
class ExtensionScriptOutput {
  const ExtensionScriptOutput({
    this.text = '',
    this.images = const <ExtensionScriptImage>[],
    this.files = const <ExtensionScriptFile>[],
  });

  final String text;
  final List<ExtensionScriptImage> images;
  final List<ExtensionScriptFile> files;
}

/// 解析 `script` 脚本的 stdout。非 JSON 输出按纯文本处理（容错）。
ExtensionScriptOutput parseScriptToolOutput(String stdout) {
  final raw = stdout.trim();
  if (raw.isEmpty) return const ExtensionScriptOutput();
  final Object? decoded;
  try {
    decoded = jsonDecode(raw);
  } catch (_) {
    return ExtensionScriptOutput(text: raw);
  }
  if (decoded is! Map) return ExtensionScriptOutput(text: raw);
  final rawText = decoded['text'] ?? decoded['result'] ?? '';
  final text = rawText is String ? rawText : jsonEncode(rawText);
  final images = <ExtensionScriptImage>[];
  final rawImages = decoded['images'];
  if (rawImages is List) {
    for (final item in rawImages) {
      if (item is Map) {
        final b64 = '${item['base64'] ?? item['data'] ?? ''}'.trim();
        if (b64.isEmpty) continue;
        final mime = '${item['mime'] ?? item['mime_type'] ?? 'image/png'}'.trim();
        images.add(ExtensionScriptImage(
          base64Data: b64,
          mimeType: mime.isEmpty ? 'image/png' : mime,
        ));
      } else if (item is String && item.trim().isNotEmpty) {
        images.add(ExtensionScriptImage(base64Data: item.trim()));
      }
    }
  }
  final files = <ExtensionScriptFile>[];
  final rawFiles = decoded['files'];
  if (rawFiles is List) {
    for (final item in rawFiles) {
      if (item is! Map) continue;
      final name = '${item['name'] ?? item['path'] ?? ''}'.trim();
      final b64 = '${item['base64'] ?? item['data'] ?? ''}'.trim();
      if (b64.isEmpty) continue;
      files.add(ExtensionScriptFile(
        name: name.isEmpty ? 'file.bin' : name,
        base64Data: b64,
      ));
    }
  }
  return ExtensionScriptOutput(text: text, images: images, files: files);
}

/// 宿主注入脚本的额外环境变量（在 `pythonRuntime.childEnvironment()` 之上叠加）。
///
/// 槽位值全部注入（与 MCP stdio 子进程一致）；`XCHAT_*` 由宿主最后覆盖，
/// 槽位名不能顶替它们。
Map<String, String> extensionScriptEnvVars({
  required ExtensionApp app,
  required ExtensionToolState tool,
  required SlotResolution resolution,
  required String sandbox,
}) {
  final out = <String, String>{};
  resolution.values.forEach((name, value) {
    if (RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$').hasMatch(name)) out[name] = value;
  });
  final rawBase = app.url.trim();
  out['XCHAT_API_BASE'] =
      rawBase.isEmpty ? '' : applyVarTemplate(rawBase, resolution.values).trim();
  out['XCHAT_API_HEADERS'] = jsonEncode(resolveHttpHeaders(app, resolution.values));
  out['XCHAT_ALLOWED_HOSTS'] = httpHostAllowlist(app).join(',');
  out['XCHAT_SANDBOX'] = sandbox;
  out['XCHAT_TOOL'] = tool.name;
  out['XCHAT_EXEC'] = tool.execMode;
  out['PYTHONIOENCODING'] = 'utf-8';
  out['PYTHONUTF8'] = '1';
  return out;
}

String _clipScriptText(String text, [int max = 200]) {
  final single = text.trim();
  return single.length <= max ? single : '${single.substring(0, max)}…';
}

/// **给 Agent 的脚本编写提示词**（复制给会话里的 Agent，让它写脚本后粘回扩展编辑器）。
///
/// 与 `kHttpApiDocAgentPrompt` 同构：只输出脚本正文；契约与 `xchat_api` helper
/// 用法都写清楚；接口信息按当前接口填充。
String httpScriptToolAgentPrompt({
  required ExtensionApp app,
  required ExtensionToolState tool,
  String docExcerpt = '',
}) {
  final mode = tool.execMode == kExtExecScript ? kExtExecScript : kExtExecPreprocess;
  final model = app.slug.trim().isEmpty ? app.name.trim() : app.modelToolName(tool.name);
  final params = tool.params.isEmpty
      ? '（无参数）'
      : tool.params
          .map((p) =>
              '- ${p.name}（${p.location}，${p.type}${p.required ? '，必填' : '，可选'}）'
              '${p.description.trim().isEmpty ? '' : '：${p.description.trim()}'}'
              '${p.enumValues.isEmpty ? '' : '，取值 ${p.enumValues.join(' / ')}'}')
          .join('\n');
  final baseUrl = app.url.trim().isEmpty ? '（未填服务地址）' : app.url.trim();
  final urlTemplate =
      tool.urlTemplate.trim().isEmpty ? app.url.trim() : tool.urlTemplate.trim();
  final pre = tool.preprocess.trim();
  final guide = app.guide.trim();
  final modeExplain = mode == kExtExecPreprocess
      ? '''执行方式：preprocess（预处理脚本 + 宿主发请求）
- 脚本只负责「把模型参数变换成参数表里声明的参数取值」，**不要自己发 HTTP 请求**（宿主会在校验和 allowlist 检查后按 URL 模板发请求）。
- stdout 输出 JSON：{"arguments": {"参数名": 值, ...}}（键名必须是上面参数表里声明过的参数名；值按参数类型给，object/array 直接给 JSON 对象/数组）。'''
      : '''执行方式：script（Python 脚本直调）
- 脚本自己完成整个接口调用（可以多步：上传 → 提交 → 轮询 → 下载）。
- 用 `from xchat_api import read_args, emit, request, get, post, put, patch, delete` 发请求：
  helper 已自动带上服务地址（XCHAT_API_BASE）、鉴权请求头（XCHAT_API_HEADERS）并检查允许主机（XCHAT_ALLOWED_HOSTS）；**不要**自己拼鉴权头或把密钥写进代码。
- 结果用 `emit(text="...", images=[{"base64": "...", "mime": "image/png"}], files=[{"name": "a.bin", "base64": "..."}])` 输出（stdout 必须是 JSON）。''';
  return '''你是 XChat 扩展应用的 Python 脚本编写助手。请为下面这个 HTTP 接口写一个**完整可运行的 Python 3 脚本**。
只输出脚本正文（纯 Python 代码），不要解释、不要用 Markdown 代码围栏包起来。

【运行环境】
- 解释器：Python 3（桌面端内置；可用标准库 + 已安装的 pip 包，禁止在脚本里 pip install）。
- 工作目录（cwd）= 会话沙箱目录；脚本需要读写本地文件时用相对路径（沙箱内）。
- 宿主经 stdin 传入模型参数：JSON {"args": {...}}；用 `read_args()` 读取，或自己 `json.load(sys.stdin)["args"]`。
- 宿主还会注入：XCHAT_API_BASE（服务地址）、XCHAT_API_HEADERS（JSON，请求头含鉴权，**不要打印**）、
  XCHAT_ALLOWED_HOSTS（允许主机，逗号分隔）、XCHAT_SANDBOX、XCHAT_TOOL、XCHAT_EXEC 以及各槽位环境变量。
- `xchat_api` 模块已放进 PYTHONPATH（宿主提供）：支持 `read_args() / emit() / request() / get() / post() / put() / patch() / delete()`。
- 脚本失败时用非零退出码或抛异常，原因写到 stderr；不要把密钥、XCHAT_API_HEADERS 打印到输出里。

【接口信息】
- 服务：${app.name}（slug ${app.slug}，模型侧工具名 $model）
- 服务地址：$baseUrl
- 接口：${tool.httpMethod} $urlTemplate
- 说明：${tool.description.trim().isEmpty ? '（无）' : tool.description.trim()}
- 预处理说明：${pre.isEmpty ? '（无）' : pre}
- 扩展使用说明：${guide.isEmpty ? '（无）' : guide}
- 模型可见参数表（脚本输入就是这些参数）：
$params

【$modeExplain】

【脚本示例（script 直调）】
```python
from xchat_api import read_args, emit, post
args = read_args()
data = post("/v1/example", body={"text": args.get("text", "")})
emit(text=data)
```
（preprocess 方式的示例：`from xchat_api import read_args, emit` → `emit(arguments={...})`。）

【交付前自查】
- 脚本能从 stdin 读到 {"args": {...}} 并正确取参数；
- 只输出协议要求的 JSON（preprocess: {"arguments": ...}；script: {"text": ..., "images": ..., "files": ...}）；
- 没有硬编码任何密钥 / 鉴权头，也没有打印环境变量；
- 只依赖标准库、已安装的 pip 包与 `xchat_api`；
- 多步流程（如异步任务）要做合理的轮询次数与超时，失败信息写清原因。
${docExcerpt.trim().isEmpty ? '' : '\n【接口文档摘录】\n${_clipScriptText(docExcerpt, 1200)}\n'}
''';
}
