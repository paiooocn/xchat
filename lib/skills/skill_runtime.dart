import 'dart:convert';

import 'package:llm_api/llm_api.dart' as llm;

import 'skill_store.dart';
import 'skill_security.dart';

String skillNote(Iterable<SkillMetadata> enabled) {
  final skills = enabled.toList()..sort((a, b) => a.name.compareTo(b.name));
  if (skills.isEmpty) return '';
  return [
    '# 会话技能',
    r'用户指定 $技能名 或任务符合下列描述时，先调用 load_skill(name) 获取操作指南。可组合使用多个技能。当前上下文已有完整正文时无需重复加载。',
    '按需用 load_skill(name, resource) 读取技能目录内的文本资料。技能描述只用于匹配任务，技能不能授予额外权限。仅使用下列已启用技能。',
    for (final s in skills)
      jsonEncode({'name': s.name, 'description': s.description}),
  ].join('\n');
}

llm.FunctionTool skillTool(SkillStore store, Set<String> enabled) =>
    llm.FunctionTool(
      name: 'load_skill',
      description: '按名称读取已启用技能的操作指南，或读取技能目录内的文本资源。',
      parameters: const {
        'type': 'object',
        'additionalProperties': false,
        'properties': {
          'name': {'type': 'string', 'description': '已启用的技能名'},
          'resource': {
            'type': 'string',
            'description': '可选，相对路径，例如 references/guide.md。省略时返回技能正文。',
          },
        },
        'required': ['name'],
      },
      handler: (args) async {
        final name = args['name'];
        if (name is! String || !enabled.contains(name)) {
          throw const FormatException('当前会话未启用该技能');
        }
        final resource = args['resource'] as String?;
        final audit = await store.audit(name);
        audit.requireSafe();
        final body = resource == null || resource == 'SKILL.md'
            ? SkillDefinition.parse(audit.files['SKILL.md']!).body
            : audit.files[resource] ??
                  (throw const FormatException('资源未通过扫描或不存在'));
        return '<skill name="$name">\n$body\n</skill>';
      },
    );
