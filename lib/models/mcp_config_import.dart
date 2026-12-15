/// 从 `mcp.json`（Claude Desktop / Cursor 格式）导入扩展（E2）。
///
/// **纯逻辑**：解析 + 明文密钥提取（值 → 保管库，定义里只留 `${VAR}`）。
/// 认两种形态：`command/args/env`（本机进程）与 `url/headers`（远程）。
///
/// 提取规则（宁可多提，不可漏进定义文件）：
/// * env / header / URL 查询串里**名字像鉴权字段**（`isSecretLikeField`）或
///   **值本身像密钥**（≥16 位、无空白、字母数字混排且不是 URL）的条目；
/// * 参数里的 `--key=value` / `KEY=VALUE` / `--key value` 形态同理；
/// * `Bearer xxx` 只提取 `xxx`，前缀 `Bearer ` 留在模板里。
library;

import 'dart:convert';

import '../core/json_utils.dart';
import 'extension_app.dart';

/// 一处被提取出来的明文密钥。
class McpImportSecret {
  const McpImportSecret({
    required this.varName,
    required this.where,
    required this.value,
  });

  /// 槽位变量名（大写蛇形）。
  final String varName;

  /// 人话位置（`env.AMAP_MAPS_API_KEY` / `headers.Authorization` / `url 查询串`）。
  final String where;

  /// 明文值（只用于写进保管库，UI 只展示掩码）。
  final String value;

  /// 掩码尾巴（预览用，绝不暴露中间）。
  String get maskedTail => maskSecret(value);
}

/// 一条待导入的 server。
class McpImportEntry {
  McpImportEntry({
    required this.serverName,
    required this.kind,
    required this.summary,
    required this.secrets,
    required this.extracted,
    required this.literal,
  });

  final String serverName;
  final ExtensionKind kind;

  /// 一行摘要（命令 / URL，已把密钥替换成 `${VAR}`）。
  final String summary;

  /// 检出的明文密钥（勾选「提取为槽位」时写进保管库）。
  final List<McpImportSecret> secrets;

  /// 提取后的定义（密钥处只剩 `${VAR}`）。
  final ExtensionApp extracted;

  /// 原样定义（用户取消勾选「提取为槽位」时用；不推荐）。
  final ExtensionApp literal;

  ExtensionApp buildApp({bool extractSecrets = true}) {
    final app = extractSecrets ? extracted : literal;
    // 导入时草稿不保留工具清单（stdio 需同步；HTTP 封装没有工具）。
    return app.copyWith(tools: const <ExtensionToolState>[]);
  }
}

/// 导入解析结果。
class McpImportResult {
  McpImportResult({required this.entries, this.error = ''});

  final List<McpImportEntry> entries;

  /// 非空 = 整体解析失败的原因。
  final String error;

  bool get ok => error.isEmpty && entries.isNotEmpty;
}

/// 解析一份 `mcp.json` 文本。
McpImportResult parseMcpJson(String text) {
  final trimmed = text.trim();
  if (trimmed.isEmpty) {
    return McpImportResult(entries: const [], error: '没有内容：请粘贴 mcp.json 或选择文件');
  }
  final Object? decoded;
  try {
    decoded = const JsonDecoder().convert(trimmed);
  } catch (error) {
    return McpImportResult(entries: const [], error: '不是合法 JSON：$error');
  }
  final root = asMap(decoded);
  Map<String, Object?> servers;
  if (root['mcpServers'] is Map) {
    servers = asMap(root['mcpServers']);
  } else {
    // 容错：顶层直接就是 {name: {command|url}} 的映射。
    servers = <String, Object?>{
      for (final entry in root.entries)
        if (entry.value is Map) entry.key: entry.value,
    };
  }
  final entries = <McpImportEntry>[];
  for (final entry in servers.entries) {
    final parsed = _parseServer(entry.key.trim(), asMap(entry.value));
    if (parsed != null) entries.add(parsed);
  }
  if (entries.isEmpty) {
    return McpImportResult(entries: const [], error: '没找到可导入的 server（需要 command 或 url）');
  }
  return McpImportResult(entries: entries);
}

// ---------------------------------------------------------------- 单条 server

McpImportEntry? _parseServer(String rawName, Map<String, Object?> server) {
  if (server.isEmpty) return null;
  final name = rawName.isEmpty ? 'mcp' : rawName;
  final slug = sanitizeExtensionSlug(name);
  final url = (asString(server['url']) ?? '').trim();
  final command = (asString(server['command']) ?? '').trim();
  if (url.isNotEmpty) return _parseRemote(name, slug, server, url);
  if (command.isNotEmpty) return _parseStdio(name, slug, server, command);
  return null;
}

McpImportEntry _parseStdio(
  String name,
  String slug,
  Map<String, Object?> server,
  String command,
) {
  final secrets = <McpImportSecret>[];
  final args = asStringList(server['args']);
  final envRaw = asMap(server['env']);

  // --- env：密钥替换成 ${VAR}
  final envLiteral = <String, String>{};
  final envExtracted = <String, String>{};
  final slots = <String, EnvSlot>{};
  envRaw.forEach((key, value) {
    final k = key.trim();
    if (k.isEmpty) return;
    final v = value?.toString() ?? '';
    envLiteral[k] = v;
    if (_shouldExtract(k, v) && extractableSecretValue(v) != null) {
      final varName = _uniqueName(slots.keys, snakeUpper(k), fallback: 'SECRET');
      slots.putIfAbsent(
        varName,
        () => EnvSlot(name: varName, label: '$name · $k'),
      );
      secrets.add(McpImportSecret(
        varName: varName,
        where: 'env.$k',
        value: extractableSecretValue(v)!,
      ));
      final prefix = _bearerPrefix(v);
      envExtracted[k] = '$prefix\${$varName}';
    } else {
      envExtracted[k] = v;
    }
  });

  // --- args：逐项扫描 --key=value / KEY=VALUE / --key value
  final argsLiteral = <String>[];
  final argsExtracted = <String>[];
  for (var i = 0; i < args.length; i++) {
    final arg = args[i];
    argsLiteral.add(arg);
    final extracted = _extractFromArg(
      arg: arg,
      next: i + 1 < args.length ? args[i + 1] : null,
      name: name,
      slots: slots,
      secrets: secrets,
    );
    argsExtracted.add(extracted.text);
    if (extracted.nextText != null) {
      // 两段式参数（`--key value`）保持两个 arg，只把值换掉。
      argsLiteral.add(args[i + 1]);
      argsExtracted.add(extracted.nextText!);
      i++;
    }
  }

  ExtensionApp build({
    required String executable,
    required List<String> args,
    required Map<String, String> env,
    required List<EnvSlot> slotList,
  }) =>
      ExtensionApp(
        id: '',
        slug: slug,
        name: name,
        kind: ExtensionKind.mcpStdio,
        executable: executable,
        args: args,
        env: env,
        slots: slotList,
      );

  return McpImportEntry(
    serverName: name,
    kind: ExtensionKind.mcpStdio,
    summary: <String>[command, ...argsExtracted].join(' '),
    secrets: secrets,
    extracted: build(
      executable: command,
      args: argsExtracted,
      env: envExtracted,
      slotList: slots.values.toList(),
    ),
    literal: build(
      executable: command,
      args: argsLiteral,
      env: envLiteral,
      slotList: const <EnvSlot>[],
    ),
  );
}

({String text, String? nextText}) _extractFromArg({
  required String arg,
  required String? next,
  required String name,
  required Map<String, EnvSlot> slots,
  required List<McpImportSecret> secrets,
}) {
  final eq = arg.indexOf('=');
  if (eq > 0) {
    final left = arg.substring(0, eq);
    final right = arg.substring(eq + 1);
    final key = left.replaceFirst(RegExp(r'^-+'), '');
    if (_shouldExtract(key, right)) {
      final secretValue = extractableSecretValue(right);
      if (secretValue != null) {
        final varName = _uniqueName(slots.keys, snakeUpper(key), fallback: 'SECRET');
        slots.putIfAbsent(varName, () => EnvSlot(name: varName, label: '$name · $key'));
        secrets.add(McpImportSecret(
          varName: varName,
          where: 'args.$key',
          value: secretValue,
        ));
        final prefix = _bearerPrefix(right);
        return (text: '$left=$prefix\${$varName}', nextText: null);
      }
    }
    return (text: arg, nextText: null);
  }
  if (arg.startsWith('-') && next != null && !next.startsWith('-')) {
    final key = arg.replaceFirst(RegExp(r'^-+'), '');
    if (_shouldExtract(key, next)) {
      final secretValue = extractableSecretValue(next);
      if (secretValue != null) {
        final varName = _uniqueName(slots.keys, snakeUpper(key), fallback: 'SECRET');
        slots.putIfAbsent(varName, () => EnvSlot(name: varName, label: '$name · $key'));
        secrets.add(McpImportSecret(
          varName: varName,
          where: 'args.$key',
          value: secretValue,
        ));
        return (text: arg, nextText: '${_bearerPrefix(next)}\${$varName}');
      }
    }
  }
  return (text: arg, nextText: null);
}

McpImportEntry _parseRemote(
  String name,
  String slug,
  Map<String, Object?> server,
  String rawUrl,
) {
  final secrets = <McpImportSecret>[];
  final slots = <String, EnvSlot>{};

  // --- URL 查询串里的密钥
  final rewrittenUrl = _rewriteUrlSecrets(rawUrl, name, slug, slots, secrets);

  // --- headers
  final headerLiteral = <String, String>{};
  final headerExtracted = <String, String>{};
  asMap(server['headers']).forEach((key, value) {
    final k = key.trim();
    if (k.isEmpty) return;
    final v = value?.toString() ?? '';
    headerLiteral[k] = v;
    if (_shouldExtract(k, v)) {
      final secretValue = extractableSecretValue(v);
      if (secretValue != null) {
        final hint = snakeUpper(k);
        final varName = _uniqueName(
          slots.keys,
          slug.isEmpty ? hint : '${snakeUpper(slug)}_$hint',
          fallback: 'SECRET',
        );
        slots.putIfAbsent(varName, () => EnvSlot(name: varName, label: '$name · $k'));
        secrets.add(McpImportSecret(
          varName: varName,
          where: 'headers.$k',
          value: secretValue,
        ));
        headerExtracted[k] = '${_bearerPrefix(v)}\${$varName}';
      } else {
        headerExtracted[k] = v;
      }
    } else {
      headerExtracted[k] = v;
    }
  });

  ExtensionApp build({
    required String url,
    required Map<String, String> headers,
    required List<EnvSlot> slotList,
  }) =>
      ExtensionApp(
        id: '',
        slug: slug,
        name: name,
        kind: ExtensionKind.mcpRemote,
        url: url,
        headers: headers,
        slots: slotList,
      );

  return McpImportEntry(
    serverName: name,
    kind: ExtensionKind.mcpRemote,
    summary: rewrittenUrl,
    secrets: secrets,
    extracted: build(
      url: rewrittenUrl,
      headers: headerExtracted,
      slotList: slots.values.toList(),
    ),
    literal: build(
      url: rawUrl,
      headers: headerLiteral,
      slotList: const <EnvSlot>[],
    ),
  );
}

/// 把 URL 查询串里像密钥的参数值换成 `${VAR}`（手工拼串以保住 `${}` 字面量）。
String _rewriteUrlSecrets(
  String url,
  String name,
  String slug,
  Map<String, EnvSlot> slots,
  List<McpImportSecret> secrets,
) {
  final qIndex = url.indexOf('?');
  if (qIndex < 0) return url;
  final head = url.substring(0, qIndex);
  final rest = url.substring(qIndex + 1);
  final hashIndex = rest.indexOf('#');
  final query = hashIndex < 0 ? rest : rest.substring(0, hashIndex);
  if (query.isEmpty) return url;
  final parts = query.split('&');
  final out = <String>[];
  for (final part in parts) {
    final eq = part.indexOf('=');
    if (eq <= 0) {
      out.add(part);
      continue;
    }
    final key = Uri.decodeQueryComponent(part.substring(0, eq));
    final value = Uri.decodeQueryComponent(part.substring(eq + 1));
    if (_shouldExtract(key, value)) {
      final secretValue = extractableSecretValue(value);
      if (secretValue != null) {
        final hint = snakeUpper(key);
        final varName = _uniqueName(
          slots.keys,
          slug.isEmpty ? hint : '${snakeUpper(slug)}_$hint',
          fallback: 'SECRET',
        );
        slots.putIfAbsent(varName, () => EnvSlot(name: varName, label: '$name · 查询串 $key'));
        secrets.add(McpImportSecret(
          varName: varName,
          where: 'url 查询串 $key',
          value: secretValue,
        ));
        final prefix = _bearerPrefix(value);
        out.add('${part.substring(0, eq)}=$prefix\${$varName}');
        continue;
      }
    }
    out.add(part);
  }
  final fragment = hashIndex < 0 ? '' : rest.substring(hashIndex);
  return '$head?${out.join('&')}$fragment';
}

// ---------------------------------------------------------------- 判定/工具

/// 「名字像鉴权字段」或「值本身像密钥」。
bool _shouldExtract(String key, String value) {
  if (isSecretLikeField(key)) return true;
  return _looksLikeSecretValue(value);
}

/// 值是否像密钥：够长、无空白、字母与数字混排、不是 URL / 路径 / 中文。
bool _looksLikeSecretValue(String raw) {
  final value = raw.trim();
  if (value.length < 16 || value.length > 512) return false;
  if (RegExp(r'\s').hasMatch(value)) return false;
  if (value.startsWith('http://') || value.startsWith('https://')) return false;
  if (value.startsWith('/') || value.startsWith('.')) return false;
  final hasLetter = RegExp(r'[A-Za-z]').hasMatch(value);
  final hasDigit = RegExp(r'[0-9]').hasMatch(value);
  return hasLetter && hasDigit;
}

/// 可提取的密钥值：`Bearer xxx` 只取 `xxx`；空白/过短返回 null。
String? extractableSecretValue(String raw) {
  final trimmed = raw.trim();
  final noPrefix = trimmed.replaceFirst(
    RegExp(r'^(bearer|token|basic)\s+', caseSensitive: false),
    '',
  );
  if (noPrefix.trim().length < 4) return null;
  return noPrefix.trim();
}

/// 原值里的鉴权前缀（`Bearer ` / `Token ` / `Basic `），没有就是空串。
String _bearerPrefix(String raw) {
  final match = RegExp(r'^(bearer|token|basic)\s+', caseSensitive: false)
      .firstMatch(raw.trim());
  if (match == null) return '';
  return '${match.group(0)!.trim()} ';
}

/// `X-Api-Key` / `tavilyApiKey` / `api-key` → `X_API_KEY` / `TAVILY_API_KEY` / `API_KEY`。
String snakeUpper(String raw) {
  final withSep = raw
      .replaceAllMapped(RegExp(r'([a-z0-9])([A-Z])'), (m) => '${m[1]}_${m[2]}')
      .replaceAll(RegExp(r'[^A-Za-z0-9]+'), '_')
      .replaceAll(RegExp(r'_+'), '_')
      .replaceAll(RegExp(r'^_+|_+$'), '');
  final upper = withSep.toUpperCase();
  if (upper.isEmpty) return 'SECRET';
  if (!RegExp(r'^[A-Za-z_]').hasMatch(upper)) return 'V_$upper';
  return upper;
}

String _uniqueName(Iterable<String> taken, String want, {required String fallback}) {
  final used = taken.toSet();
  var base = sanitizeVarName(want);
  if (base.isEmpty) base = fallback;
  if (!used.contains(base)) return base;
  for (var i = 2; i < 100; i++) {
    final candidate = '${base}_$i';
    if (!used.contains(candidate)) return candidate;
  }
  return base;
}

/// 变量名清洗（与 `EnvSlot.hasValidName` 对齐）。
String sanitizeVarName(String raw) {
  var out = raw.trim().toUpperCase().replaceAll(RegExp(r'[^A-Z0-9_]+'), '_');
  out = out.replaceAll(RegExp(r'_+'), '_').replaceAll(RegExp(r'^_+|_+$'), '');
  if (out.isEmpty) return '';
  if (!RegExp(r'^[A-Z_]').hasMatch(out)) out = 'V_$out';
  return out;
}
