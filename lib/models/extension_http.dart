/// HTTP API 封装的**纯逻辑**：schema 生成、请求构建、host allowlist（I6）。
///
/// 这里不碰网络也不碰磁盘：`ExtensionHub` 拿到 [HttpRequestSpec] 再发请求。
/// 三条纪律：
/// * URL 模板里的 host/path 由用户声明，模型只能填**已声明的参数位**，
///   参数按类型/枚举/必填校验并百分号编码（挡住「模型改 URL」型 SSRF）；
/// * 目标主机必须在 allowlist 里（从 `url` + 接口 URL 模板自动带出）；
/// * 缺槽位（`${VAR}` 解析不到）直接抛 [ExtensionVarMissing]，绝不留空串。
library;

import 'dart:convert';

import 'extension_app.dart';

/// HTTP 封装层的错误（文案直接给模型 / 用户看，绝不拼进密钥值）。
class HttpApiException implements Exception {
  HttpApiException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 由参数表生成模型可见的 JSON Schema。
/// （鉴权字段由调用侧再过一次 `stripSecretFields`，这里不重复判断。）
Map<String, Object?> httpToolInputSchema(ExtensionToolState tool) {
  final properties = <String, Object?>{};
  final required = <String>[];
  for (final param in tool.params) {
    final name = param.name.trim();
    if (name.isEmpty) continue;
    final type = kHttpParamTypes.contains(param.type) ? param.type : 'string';
    properties[name] = <String, Object?>{
      'type': type,
      // 嵌套对象/数组要放开内部结构：模型直接传 JSON 对象/数组，而不是字符串。
      if (type == 'object') 'additionalProperties': true,
      if (type == 'array') 'items': <String, Object?>{},
      if (param.description.trim().isNotEmpty) 'description': param.description.trim(),
      if (param.enumValues.isNotEmpty) 'enum': param.enumValues,
    };
    if (param.required) required.add(name);
  }
  return <String, Object?>{
    'type': 'object',
    'properties': properties,
    if (required.isNotEmpty) 'required': required,
  };
}

/// 模型可见的 schema：HTTP 封装由参数表生成，MCP 用 server 给的 inputSchema。
Map<String, Object?> effectiveToolSchema(ExtensionApp app, ExtensionToolState tool) =>
    app.kind == ExtensionKind.httpApi ? httpToolInputSchema(tool) : tool.inputSchema;

/// host allowlist（I6）：基础地址 + 各**绝对** URL 模板的主机（小写去重）。
/// 相对 URL 模板（`/v1/geo`）沿用 [ExtensionApp.url] 的主机。
List<String> httpHostAllowlist(ExtensionApp app) {
  final hosts = <String>[];
  void add(String raw) {
    final uri = Uri.tryParse(raw.trim());
    if (uri == null || uri.host.isEmpty) return;
    final host = uri.host.toLowerCase();
    if (!hosts.contains(host)) hosts.add(host);
  }

  add(app.url);
  for (final tool in app.tools) {
    final url = tool.urlTemplate.trim();
    if (url.startsWith('http://') || url.startsWith('https://')) add(url);
  }
  return hosts;
}

/// 解析请求头模板（值里的 `${VAR}` 缺值直接抛 [ExtensionVarMissing]）。
Map<String, String> resolveHttpHeaders(ExtensionApp app, Map<String, String> values) {
  final out = <String, String>{};
  app.headers.forEach((name, template) {
    final key = name.trim();
    if (key.isEmpty) return;
    out[key] = applyVarTemplate(template, values);
  });
  return out;
}

/// 一次解析完成的 HTTP 请求（uri 已编码参数、headers 已解析 `${VAR}`）。
class HttpRequestSpec {
  HttpRequestSpec({
    required this.method,
    required this.uri,
    required this.headers,
    this.body,
  });

  final String method;
  final Uri uri;
  final Map<String, String> headers;

  /// `null` = 无 body（GET/HEAD 或没填任何 body 内容）。
  final Object? body;
}

final RegExp _pathPlaceholder = RegExp(r'\{([A-Za-z_][A-Za-z0-9_]*)\}');

/// 构建一次 HTTP 调用。
///
/// 顺序：槽位模板 → 相对路径拼基础地址 → 参数校验 → path 占位替换 →
/// query 合并 → host allowlist 校验（I6）→ headers → body。
HttpRequestSpec buildHttpRequestSpec({
  required ExtensionApp app,
  required ExtensionToolState tool,
  required Map<String, Object?> arguments,
  required Map<String, String> values,
}) {
  final method =
      tool.httpMethod.trim().isEmpty ? 'GET' : tool.httpMethod.trim().toUpperCase();
  final template0 =
      tool.urlTemplate.trim().isEmpty ? app.url.trim() : tool.urlTemplate.trim();
  if (template0.isEmpty) throw HttpApiException('接口未填写 URL');

  // 1) 槽位模板（缺值 → ExtensionVarMissing，调用侧翻成人话）
  var url = applyVarTemplate(template0, values).trim();

  // 2) 相对路径拼到基础地址（基础地址同样支持 ${VAR}）
  if (!url.startsWith('http://') && !url.startsWith('https://')) {
    final base = app.url.trim().isEmpty
        ? ''
        : applyVarTemplate(app.url.trim(), values).trim();
    if (base.isEmpty) {
      throw HttpApiException('URL 模板需要以 http(s):// 开头，或在扩展里填写服务地址');
    }
    if (base.endsWith('/') && url.startsWith('/')) {
      url = '${base.substring(0, base.length - 1)}$url';
    } else if (base.endsWith('/') || url.startsWith('/')) {
      url = '$base$url';
    } else {
      url = '$base/$url';
    }
  }

  // 3) 参数校验 + 归类（缺必填 / 类型 / 枚举）
  final pathParams = <String, String>{};
  final query = <String, String>{};
  final bodyArgs = <String, Object?>{};
  for (final param in tool.params) {
    final name = param.name.trim();
    if (name.isEmpty) continue;
    final raw = arguments[name];
    final missingValue = raw == null || (raw is String && raw.trim().isEmpty);
    if (missingValue) {
      if (param.required) throw HttpApiException('缺少必填参数「$name」');
      continue;
    }
    final text = _coerceParam(param, raw);
    if (param.isPath) {
      pathParams[name] = text;
    } else if (param.isBody) {
      bodyArgs[name] = _coerceJson(param, raw);
    } else {
      query[name] = text;
    }
  }

  // 4) 模板占位替换：path 段用 path 参数、查询串里的 `{x}` 用 query 参数
  //    （两者都百分号编码，`/` 也编码 ⇒ 参数改不了路径结构 / 主机）。
  final queryIndex = url.indexOf('?');
  var head = queryIndex < 0 ? url : url.substring(0, queryIndex);
  final tail = queryIndex < 0 ? '' : url.substring(queryIndex);
  head = head.replaceAllMapped(_pathPlaceholder, (match) {
    final name = match.group(1)!;
    final value = pathParams.remove(name);
    if (value == null || value.isEmpty) {
      throw HttpApiException('URL 模板里的路径参数「{$name}」没有取值');
    }
    return Uri.encodeComponent(value);
  });
  if (pathParams.isNotEmpty) {
    throw HttpApiException(
      '参数 ${pathParams.keys.join(' / ')} 声明为 path，但 URL 模板里没有对应的 {占位}',
    );
  }
  final queryLookup = Map<String, String>.of(query);
  final rewrittenTail = tail.replaceAllMapped(_pathPlaceholder, (match) {
    final name = match.group(1)!;
    final value = queryLookup[name];
    if (value == null || value.isEmpty) {
      throw HttpApiException('URL 模板里的查询参数「{$name}」没有取值');
    }
    query.remove(name);
    return Uri.encodeQueryComponent(value);
  });
  url = '$head$rewrittenTail';

  // 5) query 合并（模板里没写占位的 query 参数追加到查询串）
  Uri uri;
  try {
    uri = Uri.parse(url);
  } on FormatException catch (error) {
    throw HttpApiException('URL 不合法：${error.message}');
  }
  if (query.isNotEmpty) {
    uri = uri.replace(
      queryParameters: <String, dynamic>{...uri.queryParameters, ...query},
    );
  }

  // 6) I6：只允许 http/https，且主机必须在 allowlist 里
  if (uri.scheme != 'http' && uri.scheme != 'https') {
    throw HttpApiException('只支持 http / https：${uri.scheme.isEmpty ? '(无协议)' : uri.scheme}');
  }
  final allow = httpHostAllowlist(app);
  if (allow.isNotEmpty && !allow.contains(uri.host.toLowerCase())) {
    throw HttpApiException(
      '目标主机 ${uri.host} 不在允许的主机列表里（${allow.join(', ')}）',
    );
  }

  // 7) headers（值里的 ${VAR} 缺值同样硬失败）
  final headers = resolveHttpHeaders(app, values);
  headers.putIfAbsent('Accept', () => 'application/json');

  // 8) body（P10：允许模型填 body，但字段必须是声明过的参数位）
  Object? body;
  if (method != 'GET' && method != 'HEAD') {
    Map<String, Object?>? merged;
    final template = tool.bodyTemplate.trim();
    if (template.isNotEmpty) {
      final resolved = applyVarTemplate(template, values);
      final Object? decoded;
      try {
        decoded = jsonDecode(resolved);
      } catch (_) {
        throw HttpApiException('固定 body 模板不是合法 JSON');
      }
      if (decoded is Map) {
        merged = Map<String, Object?>.from(decoded);
      } else {
        throw HttpApiException('固定 body 模板必须是一个 JSON 对象');
      }
    }
    if (bodyArgs.isNotEmpty) {
      merged ??= <String, Object?>{};
      merged.addAll(bodyArgs);
    }
    if (merged != null) body = merged;
  } else if (bodyArgs.isNotEmpty) {
    throw HttpApiException('$method 不支持 body 参数（请把参数改成 query 或 path）');
  }

  return HttpRequestSpec(method: method, uri: uri, headers: headers, body: body);
}

/// 参数 → 文本（同时校验类型与枚举）。
String _coerceParam(HttpParamSpec param, Object? raw) {
  final name = param.name.trim();
  final String text;
  if (param.type == 'boolean') {
    if (raw is bool) {
      text = raw ? 'true' : 'false';
    } else {
      final lowered = '$raw'.trim().toLowerCase();
      if (lowered != 'true' && lowered != 'false') {
        throw HttpApiException('参数「$name」需要 boolean，收到：$raw');
      }
      text = lowered;
    }
  } else if (param.type == 'integer') {
    final number = raw is num ? raw : num.tryParse('$raw'.trim());
    if (number == null || (number is double && number != number.roundToDouble())) {
      throw HttpApiException('参数「$name」需要整数，收到：$raw');
    }
    text = number.round().toString();
  } else if (param.type == 'number') {
    final number = raw is num ? raw : num.tryParse('$raw'.trim());
    if (number == null) throw HttpApiException('参数「$name」需要数字，收到：$raw');
    text = '$number';
  } else {
    text = raw is String ? raw : jsonEncode(raw);
  }
  if (param.enumValues.isNotEmpty && !param.enumValues.contains(text)) {
    throw HttpApiException(
      '参数「$name」只能取 ${param.enumValues.join(' / ')}，收到：$text',
    );
  }
  return text;
}

/// body 参数保留 JSON 类型（只做校验）。
Object? _coerceJson(HttpParamSpec param, Object? raw) {
  final name = param.name.trim();
  Object? value;
  if (param.type == 'boolean') {
    if (raw is bool) {
      value = raw;
    } else {
      final lowered = '$raw'.trim().toLowerCase();
      if (lowered != 'true' && lowered != 'false') {
        throw HttpApiException('参数「$name」需要 boolean，收到：$raw');
      }
      value = lowered == 'true';
    }
  } else if (param.type == 'integer') {
    final number = raw is num ? raw : num.tryParse('$raw'.trim());
    if (number == null || (number is double && number != number.roundToDouble())) {
      throw HttpApiException('参数「$name」需要整数，收到：$raw');
    }
    value = number.round();
  } else if (param.type == 'number') {
    final number = raw is num ? raw : num.tryParse('$raw'.trim());
    if (number == null) throw HttpApiException('参数「$name」需要数字，收到：$raw');
    value = number;
  } else if (isJsonContainerParamType(param.type)) {
    final wantArray = param.type == 'array';
    value = _coerceJsonContainer(name, raw, wantArray: wantArray);
  } else {
    value = raw is String ? raw : jsonEncode(raw);
  }
  if (param.enumValues.isNotEmpty && !param.enumValues.contains('$value')) {
    throw HttpApiException(
      '参数「$name」只能取 ${param.enumValues.join(' / ')}，收到：$value',
    );
  }
  return value;
}

/// 嵌套 JSON 参数：对象/数组原样保留；也容忍模型把同一结构写成 JSON 字符串
/// （解析后仍按对象/数组发出，不再落成字符串）。
Object? _coerceJsonContainer(String name, Object? raw, {required bool wantArray}) {
  final label = wantArray ? 'JSON 数组' : 'JSON 对象';
  Object? value = raw;
  if (raw is String) {
    final text = raw.trim();
    if (text.isEmpty) {
      throw HttpApiException('参数「$name」需要 $label，收到空字符串');
    }
    try {
      value = jsonDecode(text);
    } catch (_) {
      final preview = text.length > 80 ? '${text.substring(0, 80)}…' : text;
      throw HttpApiException('参数「$name」需要 $label（请直接传 $label）：$preview');
    }
  }
  if (wantArray) {
    if (value is List) return value;
  } else {
    if (value is Map) return value;
  }
  final preview = value is String ? value : jsonEncode(value);
  final clipped = preview.length > 80 ? '${preview.substring(0, 80)}…' : preview;
  throw HttpApiException('参数「$name」需要 $label，收到：$clipped');
}

// ---------------------------------------------------------------- 响应里的图片结果

/// 响应 JSON 里找到的一条图片引用：远程 URL / data URI / 裸 base64。
class HttpImageRef {
  const HttpImageRef({required this.value, this.isBase64 = false, this.mimeType = ''});

  /// URL（[isBase64] 为 false）或 base64 负载（已去空白）。
  final String value;
  final bool isBase64;

  /// data URI / 路径里已知的 MIME 提示（空 = 下载后按魔数判断）。
  final String mimeType;
}

/// 从 HTTP 响应 JSON 里提取图片引用。
///
/// * [paths] 非空：按配置的路径取值（支持 `a.b[].c` / `a[0].b` 与可选 `$.` 前缀）；
/// * [paths] 为空：自动识别常见图片字段（`image` / `image_url` / `b64_json` …）
///   与图片 URL / `data:image/...` 字符串。
///
/// 响应不是 JSON 时返回空列表（文本/二进制响应走别的分支）。
List<HttpImageRef> extractHttpImageRefs(
  String responseText, {
  List<String> paths = const <String>[],
}) {
  final text = responseText.trim();
  if (text.isEmpty) return const <HttpImageRef>[];
  final Object? decoded;
  try {
    decoded = jsonDecode(text);
  } catch (_) {
    return const <HttpImageRef>[];
  }
  final out = <HttpImageRef>[];
  final seen = <String>{};
  final imageExtensions = const <String>{
    'png', 'jpg', 'jpeg', 'webp', 'gif', 'bmp', 'svg', 'avif',
  };

  bool looksLikeImageUrl(String value) {
    final uri = Uri.tryParse(value);
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) return false;
    final dot = uri.path.lastIndexOf('.');
    if (dot < 0) return false;
    return imageExtensions.contains(uri.path.substring(dot + 1).toLowerCase());
  }

  void addString(String raw, {bool preferBase64 = false, String mimeHint = ''}) {
    final value = raw.trim();
    if (value.isEmpty) return;
    if (value.startsWith('data:image/')) {
      final comma = value.indexOf(',');
      if (comma < 0) return;
      final meta = value.substring(5, comma); // image/png;base64
      if (!meta.toLowerCase().contains('base64')) return;
      final payload = value.substring(comma + 1).replaceAll(RegExp(r'\s+'), '');
      if (payload.isEmpty || !seen.add(payload)) return;
      out.add(HttpImageRef(
        value: payload,
        isBase64: true,
        mimeType: meta.split(';').first.trim(),
      ));
      return;
    }
    if (value.startsWith('http://') || value.startsWith('https://')) {
      if (!seen.add(value)) return;
      out.add(HttpImageRef(value: value, mimeType: mimeHint));
      return;
    }
    if (preferBase64 && _looksLikeBase64(value)) {
      final payload = value.replaceAll(RegExp(r'\s+'), '');
      if (!seen.add(payload)) return;
      out.add(HttpImageRef(value: payload, isBase64: true, mimeType: mimeHint));
    }
  }

  bool isImageKey(String lower) =>
      lower != 'url' &&
      lower != 'uri' &&
      lower != 'link' &&
      (lower.contains('image') ||
          lower == 'img' ||
          lower.startsWith('img_') ||
          lower == 'b64_json' ||
          lower.contains('base64'));

  void collectImageValue(Object? node, {String mimeHint = ''}) {
    if (node is String) {
      addString(node, preferBase64: true, mimeHint: mimeHint);
    } else if (node is List) {
      for (final item in node) {
        collectImageValue(item, mimeHint: mimeHint);
      }
    } else if (node is Map) {
      node.forEach((key, value) {
        final lower = '$key'.toLowerCase();
        if (value is String) {
          final base64Key = lower.contains('b64') || lower.contains('base64');
          addString(value, preferBase64: base64Key, mimeHint: mimeHint);
        } else {
          collectImageValue(value, mimeHint: mimeHint);
        }
      });
    }
  }

  void considerFreeString(String value) {
    final trimmed = value.trim();
    if (trimmed.startsWith('data:image/') || looksLikeImageUrl(trimmed)) {
      addString(trimmed);
    }
  }

  void walk(Object? node) {
    if (node is Map) {
      node.forEach((key, value) {
        final lower = '$key'.toLowerCase();
        if (isImageKey(lower)) {
          collectImageValue(value);
        } else if (value is String) {
          // 非图片字段：只认 data:image 与带图片扩展名的 URL。
          considerFreeString(value);
        } else {
          walk(value);
        }
      });
    } else if (node is List) {
      for (final item in node) {
        if (item is String) {
          considerFreeString(item);
        } else {
          walk(item);
        }
      }
    } else if (node is String) {
      considerFreeString(node);
    }
  }

  final configured = paths
      .map((path) => path.trim())
      .where((path) => path.isNotEmpty)
      .toList();
  if (configured.isNotEmpty) {
    for (final path in configured) {
      for (final value in _selectJsonPathValues(decoded, path)) {
        if (value is String) {
          addString(value, preferBase64: true);
        } else if (value is List) {
          for (final item in value) {
            if (item is String) addString(item, preferBase64: true);
          }
        } else if (value is Map) {
          collectImageValue(value);
        }
      }
    }
  } else {
    walk(decoded);
  }
  return out;
}

/// 简单 JSON 路径取值：`output.choices[].message.content[].image`、`data[0].url`、
/// 可选 `$` 前缀；`[]` / `[*]` 展开数组，`[n]` 取指定下标。
List<Object?> _selectJsonPathValues(Object? root, String rawPath) {
  var path = rawPath.trim();
  if (path.startsWith(r'$.')) {
    path = path.substring(2);
  } else if (path.startsWith(r'$')) {
    path = path.substring(1);
  }
  if (path.isEmpty) return const <Object?>[];
  var current = <Object?>[root];
  for (final token in path.split('.')) {
    if (token.isEmpty) continue;
    final match = RegExp(r'^([^\[\]]*)((?:\[[^\]]*\])*)$').firstMatch(token);
    if (match == null) return const <Object?>[];
    final name = match.group(1)!.trim();
    if (name.isNotEmpty) {
      final next = <Object?>[];
      for (final value in current) {
        if (value is Map && value.containsKey(name)) {
          next.add(value[name]);
        }
      }
      current = next;
    }
    final brackets = RegExp(r'\[([^\]]*)\]')
        .allMatches(match.group(2) ?? '')
        .map((m) => m.group(1)!.trim())
        .toList();
    for (final bracket in brackets) {
      final next = <Object?>[];
      for (final value in current) {
        if (bracket.isEmpty || bracket == '*') {
          if (value is List) next.addAll(value);
        } else {
          final index = int.tryParse(bracket);
          if (index != null && value is List && index >= 0 && index < value.length) {
            next.add(value[index]);
          }
        }
      }
      current = next;
    }
    if (current.isEmpty) return const <Object?>[];
  }
  return current;
}

/// 裸 base64（`b64_json` 之类）的粗判：长度够、字符集干净。
bool _looksLikeBase64(String value) {
  final compact = value.replaceAll(RegExp(r'\s+'), '');
  if (compact.length < 32 || compact.length % 4 != 0) return false;
  return RegExp(r'^[A-Za-z0-9+/]+={0,2}$').hasMatch(compact);
}
