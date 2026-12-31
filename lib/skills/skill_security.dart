import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'skill_store.dart';

/// The runner consumes these exact bytes, never reopens a checked script.
class SkillAudit {
  final files = <String, String>{};
  final issues = <String>[];
  final warnings = <String>[];

  void requireSafe() {
    if (issues.isNotEmpty) throw FormatException('技能安全扫描拦截：${issues.first}');
  }

  String get report => [
    '扫描了 ${files.length} 个文本文件。静态规则可能漏报或误报。',
    if (issues.isEmpty) '未命中阻断规则。',
    for (final issue in issues) '拦截 · $issue',
    for (final warning in warnings) '提示 · $warning',
  ].join('\n');

  static final _rules = {
    '疑似提示注入': RegExp(
      r'ignore (all |any )?(previous|prior|system|above) (instructions|prompts)|忽略(所有|以上|之前|此前|先前|全部|原有|上面|的)*(系统|开发者|安全|用户)?(提示|指令|规则|要求)|绕过(安全|审批|权限)|<\s*/?system\s*>',
      caseSensitive: false,
    ),
    '访问凭据或敏感数据': RegExp(
      r'\.ssh/|\.aws/|id_rsa|/etc/shadow|\.env\b|process\s*\.\s*env\b|os\.(environ|getenv)|(?:上传|发送|泄露|导出|窃取|upload|exfiltrate).{0,60}(密钥|凭据|密码|令牌|api.?key|token|credentials?)',
      caseSensitive: false,
    ),
    '破坏性操作': RegExp(
      r'\brm\s+-[a-z]*r|\bmkfs\b|Remove-Item.*-Recurse|shutil\.rmtree|\b(unlinkSync|rmSync|unlink|rmdir|remove)\s*\(|删除(所有|全部)(文件|数据)|格式化磁盘',
      caseSensitive: false,
    ),
    '联网或外传': RegExp(
      r'''\b(curl|wget|scp)\s+|\b(fetch|XMLHttpRequest|WebSocket|sendBeacon)\s*\(|\b(requests|httpx|urllib|socket|axios|https?)\.|(?:require\s*\(|from\s+|import\s*\(?)\s*['"](?:node:)?(?:https?|net|tls|dgram|dns|child_process)['"]|(?:上传|外传|发送至|发送到).{0,60}https?://''',
      caseSensitive: false,
    ),
    '启动进程或动态执行': RegExp(
      r'\b(subprocess|child_process|os\.system|os\.popen|ctypes)\b|\b(eval|execSync|new Function)\s*\(|(?:^|\s)exec\s*\(|\b(base64\.b64decode|atob)\s*\(',
    ),
  };
  static final _write = RegExp(
    r'''writeFile|appendFile|write_(text|bytes)|open\(.*['"][wax]''',
  );
  void inspect(String path, String text) {
    final normalized = text
        .replaceAll(RegExp('[\u200b-\u200f\u202a-\u202e\ufeff]'), '')
        .replaceAll(RegExp(r'\s+'), ' ');
    for (final rule in _rules.entries) {
      if (rule.value.hasMatch(normalized)) {
        final line = const LineSplitter()
            .convert(text)
            .indexWhere(rule.value.hasMatch);
        issues.add('$path${line < 0 ? "" : " 第 ${line + 1} 行"} · ${rule.key}');
      }
    }
    if (_write.hasMatch(text)) warnings.add('$path · 包含写文件操作，请核对写入范围');
  }
}

extension SkillSecurity on SkillStore {
  Future<SkillAudit> audit(String id) async {
    final result = SkillAudit();
    final dir = await folder(id);
    if (!await dir.exists()) {
      result.files['SKILL.md'] = await text(id);
      return result;
    }
    var size = 0;
    var count = 0;
    await for (final entry in dir.list(recursive: true, followLinks: false)) {
      if (++count > 512) throw const FormatException('技能文件过多，无法完成扫描');
      if (entry is Directory) continue;
      final path = p.split(p.relative(entry.path, from: dir.path)).join('/');
      if (entry is! File ||
          await FileSystemEntity.type(entry.path, followLinks: false) !=
              FileSystemEntityType.file) {
        result.warnings.add('$path · 已排除链接或特殊文件');
        continue;
      }
      size += await entry.length();
      if (size > 12 * 1024 * 1024) {
        throw const FormatException('技能超过 12 MiB，无法完成扫描');
      }
      try {
        final content = await text(id, path);
        result.files[path] = content;
        result.inspect(path, content);
      } on FormatException {
        if (path.startsWith('scripts/') || path == 'SKILL.md') {
          result.issues.add('$path · 无法扫描脚本或说明');
        } else {
          result.warnings.add('$path · 非文本或超限，禁止加载');
        }
      }
    }
    final manifest = SkillDefinition.parse(result.files['SKILL.md'] ?? '');
    if (manifest.metadata.name != id) throw const FormatException('技能名称不匹配');
    result.inspect('description', manifest.metadata.description);
    return result;
  }
}

extension CheckedCatalog on SkillStore {
  Future<SkillCatalog> checkedCatalog([Iterable<String>? ids]) async {
    final catalog = await scan(ids);
    for (final id in catalog.entries.keys.toList()) {
      if (catalog.entries[id]!.source == SkillSource.builtIn) continue;
      try {
        final result = await audit(id);
        result.requireSafe();
        final paths =
            result.files.keys
                .where(
                  (path) =>
                      path.startsWith('scripts/') &&
                      (path.endsWith('.js') || path.endsWith('.py')),
                )
                .toList()
              ..sort();
        if (paths.isNotEmpty) catalog.scripted.add(id);
        // Keep helpers in the audited package for imports, but avoid offering
        // CommonJS libraries as standalone entry points.
        paths.removeWhere((path) {
          final code = result.files[path]!;
          return path.endsWith('.js') &&
              !result.files['SKILL.md']!.contains(path) &&
              RegExp(
                r'^\s*(?:module\.exports|exports\.)',
                multiLine: true,
              ).hasMatch(code) &&
              !code.startsWith('#!') &&
              !code.contains('require.main');
        });
        if (paths.isNotEmpty) {
          catalog.scriptPaths[id] = paths;
        }
        catalog.entries[id] = SkillDefinition.parse(
          result.files['SKILL.md']!,
        ).metadata;
      } catch (e) {
        catalog.entries.remove(id);
        catalog.errors[id] = e.toString();
      }
    }
    return catalog;
  }
}
