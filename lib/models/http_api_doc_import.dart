/// **从接入文档创建 HTTP API 封装**（纯逻辑）。
///
/// 给 Agent 的接入文档通常是这种人话 + 少量端点的 Markdown/文本，例如：
///
/// ```
/// 你可以通过 HTTP 接口操作「问卷web」…
/// 应用地址：https://qua.kmmbkj.cn/
/// API Key：xxxx
/// 鉴权：所有请求带请求头 X-API-Key: xxxx（也支持 Authorization: Bearer xxxx）
/// 第一步（必做）：GET https://qua.kmmbkj.cn/admin/agent-ops
/// - 问卷列表：GET https://qua.kmmbkj.cn/admin/api/questionnaires
/// - 上传新问卷：POST https://qua.kmmbkj.cn/admin/import
///   body: {"slug": "<标识>", "content": "<整份 md>"}
/// ```
///
/// 解析出的东西：名称 / slug / 应用地址 / 鉴权 Header 模板（`${VAR}`）/ 槽位 /
/// 端点（method + URL 模板 + 参数表）。**明文密钥不进定义**：值单独放进
/// [HttpDocSecret]，由调用侧写进本机保管库（I5）。
///
/// 解析是启发式的：认错时用户还能在编辑器里改，**不要**为了「更准」引入依赖或
/// 联网（文档本身是用户贴进来的）。
library;

import 'dart:convert';

import '../core/json_utils.dart';
import 'extension_app.dart';
import 'mcp_config_import.dart' show sanitizeVarName;

/// 从文档里提出来的明文密钥（值只用于写进保管库）。
class HttpDocSecret {
  const HttpDocSecret({required this.varName, required this.where, required this.value});

  final String varName;
  final String where;
  final String value;

  String get maskedTail => maskSecret(value);
}

/// 解析结果（`error` 非空 = 没解析出东西）。
class HttpApiDocImport {
  HttpApiDocImport({
    this.name = '',
    this.slug = '',
    this.baseUrl = '',
    this.guide = '',
    this.headers = const <String, String>{},
    this.slots = const <EnvSlot>[],
    this.tools = const <ExtensionToolState>[],
    this.secrets = const <HttpDocSecret>[],
    this.notes = const <String>[],
    this.error = '',
  });

  final String name;
  final String slug;
  final String baseUrl;

  /// 文档里的「典型流程 / 使用说明」段落（会拼进每个工具的说明发给模型）。
  final String guide;

  /// 请求头模板（`X-API-Key: ${QUA_API_KEY}`）。
  final Map<String, String> headers;
  final List<EnvSlot> slots;
  final List<ExtensionToolState> tools;
  final List<HttpDocSecret> secrets;

  /// 解析时的提醒（没识别到 API Key / 没识别到端点等）。
  final List<String> notes;
  final String error;

  bool get ok => error.isEmpty;

  /// 变成扩展定义草稿（工具默认**不启用**，与 P4 / 同步清单一致）。
  ExtensionApp toApp() => ExtensionApp(
        id: '',
        slug: slug,
        name: name.isEmpty ? 'HTTP 接口' : name,
        guide: guide,
        kind: ExtensionKind.httpApi,
        url: baseUrl,
        headers: headers,
        slots: slots,
        tools: tools,
      );
}

final RegExp _endpointRe = RegExp(
  r'\b(GET|POST|PUT|PATCH|DELETE|HEAD)\s+((?:https?://|/)[^\s，。、；;）)"]+)',
  caseSensitive: false,
);
final RegExp _placeholderRe = RegExp(r'\{([A-Za-z_][A-Za-z0-9_]*)\}');
final RegExp _apiKeyRe = RegExp(
  r'(?:API\s*Key|api[_-]?key|API密钥|密钥|Token)\s*[：:]\s*([A-Za-z0-9_\-\.]{8,})',
  caseSensitive: false,
);
final RegExp _xApiKeyRe = RegExp(
  r'X-API-Key\s*[：:]\s*([A-Za-z0-9_\-\.]{8,})',
  caseSensitive: false,
);
final RegExp _bearerRe = RegExp(
  r'Bearer\s+([A-Za-z0-9_\-\.]{8,})',
  caseSensitive: false,
);
final RegExp _urlRe = RegExp(r'''https?://[^\s，。、；;）)」"'<>]+''');
final RegExp _baseUrlLineRe = RegExp(
  r'''(?:应用地址|服务地址|接口地址|基础地址|根地址|Base\s*URL|baseUrl|Host)\s*[：:]\s*(https?://[^\s，。、；;）)」"'<>]+)''',
  caseSensitive: false,
);
final RegExp _bodyLineRe = RegExp(r'^body\s*[：:]\s*(.+)$', caseSensitive: false);

/// 接口行下面可选的 `预处理：…` 说明（该接口需要脚本做输入变换 / 多步调用）。
final RegExp _preprocessLineRe = RegExp(r'^预处理\s*[：:]\s*(.+)$');

/// 启发式「建议脚本执行」关键词（只给导入预览提示，不改执行方式）。
final RegExp _scriptSuggestRe = RegExp(
  r'base64|本地文件|文件路径|上传|签名|sign|md5|sha1|sha256|hmac|轮询|poll|异步|task_id|zip|压缩|批量|转码|下载文件',
  caseSensitive: false,
);

/// 解析一份给 Agent 的 HTTP 接入文档。
HttpApiDocImport parseHttpApiDoc(String text) {
  final raw = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  if (raw.trim().isEmpty) {
    return HttpApiDocImport(error: '没有内容：请粘贴接口接入文档');
  }
  final notes = <String>[];
  final guide = _extractGuide(raw);

  // 1) 应用地址
  final baseMatch = _baseUrlLineRe.firstMatch(raw);
  String baseUrl = _trimUrl(baseMatch?.group(1) ?? '');
  if (baseUrl.isEmpty) {
    final any = _urlRe.firstMatch(raw);
    if (any != null) {
      baseUrl = _originOf(_trimUrl(any.group(0)!));
    }
  }
  final baseOrigin = _originOf(baseUrl);
  final hostLabel = baseOrigin.isEmpty
      ? ''
      : _firstHostLabel(baseOrigin);

  // 2) 明文密钥 + 鉴权 Header（值 → ${VAR}，绝不进定义）
  final apiKey = _extractApiKey(raw);
  final secrets = <HttpDocSecret>[];
  final slots = <EnvSlot>[];
  final headers = <String, String>{};
  var keyVar = '';
  if (apiKey != null) {
    keyVar = _varNameFor(hostLabel, 'API_KEY');
    slots.add(EnvSlot(
      name: keyVar,
      label: 'API Key（来自接入文档）',
      help: '值已存入本机保管库；想不落盘请改用系统环境变量',
    ));
    secrets.add(HttpDocSecret(varName: keyVar, where: '接入文档 API Key', value: apiKey));
    final lower = raw.toLowerCase();
    if (lower.contains('x-api-key')) {
      headers['X-API-Key'] = '\${$keyVar}';
    } else if (lower.contains('authorization') && lower.contains('bearer')) {
      headers['Authorization'] = 'Bearer \${$keyVar}';
    } else if (lower.contains('api_key=') || lower.contains('apikey=')) {
      // 只文档里提了查询参数鉴权：不自动往 URL 上挂（会落进每个接口），提醒一下。
      notes.add('文档用查询参数传 Key：建议在 Header 里加 X-API-Key: \${$keyVar}（查询串留给用户自己写）');
    } else {
      headers['X-API-Key'] = '\${$keyVar}';
    }
  } else {
    notes.add('没有识别到 API Key：需要手动在「请求头」里写鉴权（如 Authorization: Bearer \${KEY}）');
  }

  // 3) 名称 / slug
  final nameMatch = RegExp(r'「([^」\n]{1,24})」').firstMatch(raw);
  var name = nameMatch?.group(1)?.trim() ?? '';
  if (name.isEmpty) name = hostLabel.isEmpty ? 'HTTP 接口' : hostLabel;
  var slug = _slugFor(name, hostLabel);

  // 4) 端点
  final tools = <ExtensionToolState>[];
  final usedNames = <String>{};
  final seenEndpoints = <String>{};
  final lines = raw.split('\n');
  final keyToken = apiKey ?? '';
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    for (final match in _endpointRe.allMatches(line)) {
      final method = match.group(1)!.toUpperCase();
      var url = _trimUrl(match.group(2)!);
      if (url.isEmpty) continue;
      // 文档里把明文 key 写进了 URL ⇒ 换成 ${VAR}（I5）
      if (keyVar.isNotEmpty && keyToken.isNotEmpty && url.contains(keyToken)) {
        url = url.replaceAll(keyToken, '\${$keyVar}');
      }

      // 说明 = 方法前面的中文标签（剥掉列表符 / 「第一步」）
      var description = _cleanLabel(line.substring(0, match.start));

      // 往后看几行：body 示例 / 预处理说明 / 兜底说明
      String? bodyRaw;
      String? preprocessRaw;
      String? lookahead;
      for (var j = i + 1; j < lines.length && j <= i + 6; j++) {
        final next = lines[j];
        if (_endpointRe.hasMatch(next)) break;
        final trimmed = next.trim();
        if (trimmed.isEmpty) {
          if (bodyRaw != null) break;
          continue;
        }
        final bodyMatch = _bodyLineRe.firstMatch(trimmed);
        if (bodyMatch != null) {
          bodyRaw = bodyMatch.group(1)!.trim();
          continue;
        }
        final preMatch = _preprocessLineRe.firstMatch(trimmed);
        if (preMatch != null) {
          preprocessRaw = preMatch.group(1)!.trim();
          continue;
        }
        lookahead ??= trimmed;
      }
      if (description.isEmpty && lookahead != null) {
        description = _truncate(_cleanLabel(lookahead), 120);
      }
      if (description.isEmpty) description = '$method $url';

      // URL 模板：同源改写为相对路径，异源保留绝对地址（allowlist 会把两者都收进去）
      final template = _urlTemplate(url, baseOrigin);
      if (template.isEmpty) continue;
      final dedupeKey = '$method $template';
      if (!seenEndpoints.add(dedupeKey)) continue;

      final params = <HttpParamSpec>[];
      final paramNames = <String>{};
      void addParam(HttpParamSpec param) {
        if (paramNames.add(param.name)) params.add(param);
      }

      // 模板里的 {占位}：path / query 分开归位
      final qIndex = template.indexOf('?');
      final pathPart = qIndex < 0 ? template : template.substring(0, qIndex);
      final queryPart = qIndex < 0 ? '' : template.substring(qIndex + 1);
      for (final m in _placeholderRe.allMatches(pathPart)) {
        addParam(HttpParamSpec(name: m.group(1)!, location: kHttpParamPath));
      }
      for (final m in _placeholderRe.allMatches(queryPart)) {
        addParam(HttpParamSpec(name: m.group(1)!, location: kHttpParamQuery));
      }

      // body 示例（仅非 GET/HEAD）
      if (method != 'GET' && method != 'HEAD' && bodyRaw != null) {
        for (final param in _bodyParamsFromExample(bodyRaw)) {
          addParam(param);
        }
      }

      final toolName = _toolNameFrom(method, template, usedNames);
      final hasPreprocess = preprocessRaw != null && preprocessRaw.isNotEmpty;
      final suggestScript = hasPreprocess ||
          _scriptSuggestRe.hasMatch(
            '$description\n${preprocessRaw ?? ''}\n${bodyRaw ?? ''}',
          );
      tools.add(ExtensionToolState(
        name: toolName,
        description: description,
        // P4：导入的工具默认不启用，由用户在工具表里勾。
        enabled: false,
        httpMethod: method,
        urlTemplate: template,
        params: params,
        // 文档里写了「预处理：」⇒ 该接口默认用「预处理脚本 + 宿主请求」；
        // 只命中关键词 ⇒ 保持直接 HTTP，仅在导入预览里给「建议脚本执行」提示。
        execMode: hasPreprocess ? kExtExecPreprocess : kExtExecHttp,
        preprocess: preprocessRaw ?? '',
        suggestScript: suggestScript,
      ));
    }
  }
  if (tools.isEmpty) {
    return HttpApiDocImport(
      error: '没有识别到接口：文档里需要形如「GET https://host/path」或「GET /path」的端点',
    );
  }
  if (baseUrl.isEmpty) {
    notes.add('没有识别到应用地址：接口用了绝对 URL（allowlist 已从 URL 模板带出）');
  }

  return HttpApiDocImport(
    name: name,
    slug: slug,
    baseUrl: baseUrl,
    guide: guide,
    headers: headers,
    slots: slots,
    tools: tools,
    secrets: secrets,
    notes: notes,
  );
}

// ---------------------------------------------------------------- 内部

/// 抽「典型流程 / 使用说明」段落（会填进扩展的「使用说明 / 典型流程」字段）。
///
/// 容忍常见写法：`典型流程：…`、`## 典型流程` + 后续段落、
/// `**使用说明**：…`、`- 使用流程：…`、句子里带 `典型流程：…`；
/// 多段（使用说明 + 典型流程）会拼在一起，到空行 / 下一个章节 / 字段为止。
String _extractGuide(String raw) {
  final lines = raw.split('\n');
  final sections = <String>[];
  var i = 0;
  while (i < lines.length) {
    final match = _matchGuideHeading(lines[i]);
    if (match == null) {
      i++;
      continue;
    }
    final label = match.group(1)!.trim();
    final inline = (match.group(2) ?? '').trim();
    final collected = <String>[inline.isEmpty ? '$label：' : '$label：$inline'];
    var j = i + 1;
    if (inline.isEmpty) {
      // 标题独占一行时允许隔一个空行再写正文。
      while (j < lines.length && lines[j].trim().isEmpty) {
        j++;
      }
    }
    for (; j < lines.length; j++) {
      final next = lines[j].trim();
      if (next.isEmpty) break;
      if (_isGuideStopLine(next)) break;
      collected.add(next);
    }
    sections.add(collected.join('\n').trim());
    i = j;
  }
  if (sections.isEmpty) return '';
  final text = sections.join('\n').trim();
  return text.length > 500 ? '${text.substring(0, 500)}…' : text;
}

/// 「典型流程 / 使用说明」小标题：容忍 `#` 标题、列表符、`**加粗**`、`【】` 与行内写法。
RegExpMatch? _matchGuideHeading(String line) {
  final trimmed = line.trim();
  if (trimmed.isEmpty) return null;
  final anchored = _guideHeadingRe.firstMatch(trimmed);
  if (anchored != null) return anchored;
  // 句子中间出现「典型流程：…」也认。
  return _guideInlineRe.firstMatch(trimmed);
}

final RegExp _guideHeadingRe = RegExp(
  r'^(?:#{1,6}\s*)?(?:[-*+•·]\s+)?(?:\d+[.、)]\s*)?(?:\*\*|__|【)?\s*'
  r'((?:典型流程|使用说明)\s*[/、与和]\s*(?:典型流程|使用说明)'
  r'|典型流程|使用流程|操作流程|接入流程|调用流程|推荐流程|典型用法|使用说明|使用方式|调用说明|流程说明)'
  r'\s*(?:\*\*|__|】)?\s*[:：]?\s*(.*)$',
);
final RegExp _guideInlineRe = RegExp(
  r'(典型流程|使用流程|使用说明)\s*[:：]\s*(.+)$',
);

/// 段落结束判据：下一个字段 / 章节 / `注意：` 之类。
bool _isGuideStopLine(String line) {
  final trimmed = line.trim();
  if (RegExp(r'^#{1,6}\s').hasMatch(trimmed)) return true;
  if (RegExp(r'^(?:[-*_]\s*){3,}$').hasMatch(trimmed)) return true;
  final stripped = trimmed
      .replaceFirst(RegExp(r'^(?:[-*+•·]\s+)'), '')
      .replaceFirst(RegExp(r'^(?:\*\*|__)'), '')
      .replaceFirst(RegExp(r'(?:\*\*|__)$'), '')
      .trim();
  return RegExp(
    r'^(注意|说明|常用接口|接口列表|端点|API\s*Key|鉴权|应用地址|服务地址|Base\s*URL|Base\s*Url)\s*[:：]',
    caseSensitive: false,
  ).hasMatch(stripped);
}

String? _extractApiKey(String raw) {
  for (final re in <RegExp>[_xApiKeyRe, _apiKeyRe, _bearerRe]) {
    final match = re.firstMatch(raw);
    if (match != null) {
      final value = match.group(1)!.trim();
      if (value.isNotEmpty) return value;
    }
  }
  // 查询参数里的 api_key=xxx
  final query = RegExp(r'[?&]api_key=([A-Za-z0-9_\-\.]{8,})', caseSensitive: false)
      .firstMatch(raw);
  return query?.group(1);
}

/// `https://host/path → https://host`；不合法时返回空串。
String _originOf(String url) {
  final match = RegExp(r'^(https?://[^/?#]+)', caseSensitive: false).firstMatch(url.trim());
  return match?.group(0) ?? '';
}

String _firstHostLabel(String origin) {
  final host = Uri.tryParse(origin)?.host ?? '';
  if (host.isEmpty) return '';
  final labels = host.toLowerCase().split('.').where((label) => label.isNotEmpty).toList();
  if (labels.isEmpty) return '';
  const generic = <String>{
    'api', 'www', 'mcp', 'open', 'app', 'rest', 'v1', 'v2', 'v3', 'gateway', 'gw',
  };
  for (final label in labels) {
    if (!generic.contains(label)) return label;
  }
  return labels.first;
}

String _trimUrl(String url) {
  var out = url.trim();
  // 去掉行尾标点 / 括号 / 引号
  out = out.replaceAll(RegExp(r'''[。，,.;；:：!！?？)）】\]】」"'<>]+$'''), '');
  return out;
}

String _cleanLabel(String raw) {
  var text = raw.trim();
  text = text.replaceFirst(RegExp(r'^[-*•·\d]+[.、)]?\s*'), '');
  text = text.replaceFirst(
    RegExp(r'^第[一二三四五六七八九十百]+步\s*(?:[（(][^）)]*[）)])?\s*[:：]?\s*'),
    '',
  );
  text = text.replaceFirst(RegExp(r'^[【\[][^】\]]+[】\]]\s*'), '');
  text = text.replaceFirst(RegExp(r'[:：]\s*$'), '');
  return text.trim();
}

String _truncate(String text, int max) =>
    text.length <= max ? text : '${text.substring(0, max)}…';

String _slugFor(String name, String hostLabel) {
  final fromName = sanitizeExtensionSlug(name);
  const generic = <String>{'web', 'api', 'http', 'https', 'app', 'bot', 'ai', 'com', 'cn'};
  if (fromName.isNotEmpty && !generic.contains(fromName)) return fromName;
  final fromHost = sanitizeExtensionSlug(hostLabel);
  if (fromHost.isNotEmpty) return fromHost;
  return fromName.isEmpty ? 'http' : fromName;
}

String _varNameFor(String hostLabel, String suffix) {
  final prefix = sanitizeVarName(hostLabel.replaceAll(RegExp(r'[^A-Za-z0-9]+'), '_'));
  if (prefix.isEmpty) return suffix;
  return '${prefix}_$suffix';
}

String _urlTemplate(String url, String baseOrigin) {
  if (url.startsWith('http://') || url.startsWith('https://')) {
    final origin = _originOf(url);
    if (origin.isEmpty) return '';
    if (baseOrigin.isNotEmpty && origin.toLowerCase() == baseOrigin.toLowerCase()) {
      final rest = url.substring(origin.length);
      if (rest.isEmpty) return '/';
      return rest.startsWith('/') ? rest : '/$rest';
    }
    return url;
  }
  return url.startsWith('/') ? url : '/$url';
}

String _toolNameFrom(String method, String template, Set<String> used) {
  final pathOnly = template.split('?').first;
  final segments = pathOnly
      .split('/')
      .map((segment) => segment
          .replaceAll(RegExp(r'[^A-Za-z0-9]+'), '_')
          .replaceAll(RegExp(r'_+'), '_')
          .replaceAll(RegExp(r'^_+|_+$'), ''))
      .where((segment) => segment.isNotEmpty)
      .map((segment) => segment.toLowerCase())
      .toList();
  var base = segments.isEmpty ? method.toLowerCase() : segments.join('_');
  if (base.length > 48) base = base.substring(base.length - 48);
  var candidate = base;
  var n = 2;
  while (!used.add(candidate)) {
    candidate = '${base}_$n';
    n++;
  }
  return candidate;
}

/// 从 `body: {...}` 的示例 JSON 里提取参数（类型按示例值推断）。
List<HttpParamSpec> _bodyParamsFromExample(String raw) {
  final text = raw.trim();
  if (!text.startsWith('{')) return const <HttpParamSpec>[];
  final params = <HttpParamSpec>[];
  Map<String, Object?>? example;
  try {
    final decoded = jsonDecode(text);
    if (decoded is Map) example = asMap(decoded);
  } catch (_) {
    // 例子里可能带注释 / 省略号：退回只扫 key
  }
  if (example != null) {
    example.forEach((key, value) {
      final name = key.trim();
      if (name.isEmpty) return;
      params.add(HttpParamSpec(
        name: name,
        location: kHttpParamBody,
        type: _typeOfExample(value),
        required: true,
        description: _descOfExample(value),
      ));
    });
    return params;
  }
  final keys = <String>[];
  for (final match in RegExp(r'"([A-Za-z_][A-Za-z0-9_]*)"\s*:').allMatches(text)) {
    final name = match.group(1)!;
    if (!keys.contains(name)) keys.add(name);
  }
  for (final name in keys) {
    params.add(HttpParamSpec(name: name, location: kHttpParamBody));
  }
  return params;
}

String _typeOfExample(Object? value) {
  if (value is bool) return 'boolean';
  if (value is int) return 'integer';
  if (value is double) return 'number';
  // 嵌套对象/数组：保留成 JSON 对象/数组参数（不再退化成字符串）。
  if (value is Map) return 'object';
  if (value is List) return 'array';
  return 'string';
}

String _descOfExample(Object? value) {
  if (value is Map || value is List) {
    final label = value is List ? 'JSON 数组' : 'JSON 对象';
    var sample = jsonEncode(value);
    if (sample.length > 300) sample = '${sample.substring(0, 300)}…';
    return '$label，按此结构填写：$sample';
  }
  if (value is! String) return '';
  final text = value.trim();
  final placeholder = RegExp(r'^<(.+)>$').firstMatch(text);
  if (placeholder != null) return placeholder.group(1)!.trim();
  // 没有尖括号但明显是说明文字（含中文且不像值）时也当说明。
  if (text.isNotEmpty &&
      RegExp(r'[\u4e00-\u9fff]').hasMatch(text) &&
      text.length <= 60) {
    return text;
  }
  return '';
}

// ---------------------------------------------------------------- 给 Agent 的编写提示词

/// 提示词里的完整样例文档：与 [parseHttpApiDoc] 的启发式规则一一对应
/// （测试会真的解析它，保证「照着提示词写出来的文档」能被一次解析成功）。
const String kHttpApiDocAgentPromptExample = '''
「示例条目服务」是一个演示用的 HTTP 接口服务。

应用地址：https://demo.example.com/
API Key：REPLACE_WITH_YOUR_API_KEY
鉴权：所有请求带请求头 X-API-Key: REPLACE_WITH_YOUR_API_KEY

典型流程：先看条目列表确认数据，再按标识取详情；新增条目时在请求体里给出标题、正文与是否发布；删除条目不可恢复，调用前先跟用户确认。

接口列表：
- 条目列表：GET /v1/items
- 分页查询条目：GET /v1/items?page={page}&size={size}
- 条目详情：GET /v1/items/{slug}
- 新增条目：POST /v1/items
  body: {"title": "<标题>", "content": "<正文>", "published": true}
- 删除条目：DELETE /v1/items/{slug}
''';

/// 给 Agent 的提示词：让它按「扩展应用 → 导入 ▾ → 从接口文档创建」能直接解析的
/// 格式，写出一份「给 Agent 的 HTTP 接口接入文档」（扩展页可查看 / 复制）。
const String kHttpApiDocAgentPrompt = '''
你是一名 HTTP 接口接入文档编写助手。请根据我提供的服务与接口资料，写一份「给 Agent 的 HTTP 接口接入文档」。
这份文档随后会被粘贴进 XChat（扩展应用 → 导入 ▾ → 从接口文档创建）自动生成 HTTP API 封装，所以请严格按下面的格式写。

【输出要求】
1. 只输出文档正文（纯文本），不要寒暄、不要解释、不要用代码围栏包起来。
2. 文档只包含这几部分，且按此顺序：名称 / 应用地址 / API Key / 鉴权 / 典型流程 / 接口列表。
3. 不要写「注意：」「说明：」开头的段落（解析器不收录，还会截断「典型流程」段）。

【格式约定】
- 名称：用中文引号括起来，最多 24 个字，例如「问卷web」；全文只出现一次这个引号名称。
- 应用地址：单独一行，写成 `应用地址：https://host/`（只写协议 + 域名 + 端口，不带路径）。
- API Key：单独一行，写成 `API Key：<真实 Key>`；不掌握 Key 时写 `API Key：REPLACE_WITH_YOUR_API_KEY`（至少 8 位字母/数字/下划线），并提醒我替换。密钥只会被提取进本机保管库，不会写进扩展定义。
- 鉴权：单独一行，写成 `鉴权：所有请求带请求头 X-API-Key: <Key>`；用 Bearer 就写 `鉴权：所有请求带请求头 Authorization: Bearer <Key>`。不要把 Key 拼进 URL 查询串。
- 典型流程：一行 `典型流程：…` 开头，后面同一段（中间不要空行，总长不超过 500 字）写清**整个服务的**调用顺序与通用要点（先调哪个接口、再接着调哪个、哪些步骤不可逆/需先确认等）；这段会作为**扩展级「使用说明」**，被拼进该扩展下每个工具的说明里发给模型。**不要在这里写单个接口自身的功能/参数说明**（那属于接口列表里每个接口前面的工具级「说明」）；也不要出现 `GET /path` 这种端点写法（会被误当成接口），用文字描述步骤。
- 接口列表：每个接口单独一行，格式为 `- <中文说明>：<METHOD> <路径或 URL>`：
  · METHOD 只能是 GET / POST / PUT / PATCH / DELETE / HEAD；
  · 说明写在 METHOD 前面（方法之后不要再写说明）；这个中文说明是**工具级「说明」**，只描述该接口自身是做什么的（如“条目列表”“条目详情”“新增条目”），一个接口一句话，不要写成整个服务的调用流程，也不要重复「典型流程」的内容；
  · 与应用地址同源的接口写相对路径（如 `/admin/api/questionnaires`），跨域接口写完整 URL；
  · 路径参数、查询参数用 `{name}` 占位：`GET /v1/items/{slug}`、`GET /v1/items?page={page}&size={size}`；占位名只能是字母、数字、下划线；
  · 可选「预处理」行：如果某接口需要输入预处理（如本地图片转 base64、算签名、把扁平参数拼成深嵌套 body）或多步调用（先上传、再提交、再轮询），在该接口行下面缩进两格写一行 `预处理：<一句话说明脚本要做什么>`；解析器会给该接口默认选「预处理脚本 + 宿主请求」，并在导入预览里提示需要脚本。不需要的接口整行省略，不要写空的占位行；
  · 需要请求体的接口（POST / PUT / PATCH），在接口行下面缩进两格写一行 `body: {…}` 合法 JSON 示例：键名即参数名，值的类型决定参数类型（字符串 / 整数 / 小数 / true、false / 嵌套对象 `{…}` / 数组 `[…]`），字符串里的说明写在尖括号里（如 `"content": "<整份 md>"`）。嵌套对象/数组会原样作为 JSON 对象/数组参数发出，所以接口要求嵌套 body 时直接照真实结构写，例如 `body: {"model": "wan2.7-image-pro", "input": {"messages": [{"role": "user", "content": [{"text": "<画面描述>"}]}]}, "parameters": {"size": "2K", "n": 1}}`。示例里不要写注释、不要写省略号；
  · 只列真实存在的接口，一个接口一行，每个接口最多一行 body。

【文档示例】
$kHttpApiDocAgentPromptExample

【交付前自查】
- 有名称（中文引号）、应用地址、API Key、鉴权、典型流程、接口列表共 6 项；
- 两种说明没有写反：「典型流程」是扩展级的整体调用顺序/通用要点（不是某个接口的功能介绍）；每个接口前的说明是工具级的，只描述该接口自身用途；
- 每个接口都形如 `- 说明：METHOD /path`，METHOD 与路径之间只有一个空格；
- `{param}` 占位都写在路径或查询串里，没有写进 body；
- body 示例能通过 JSON 解析；
- 除了 API Key 本身，文档里没有别的敏感信息，也没有把 Key 写进 URL。
''';
