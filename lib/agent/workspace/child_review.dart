import 'dart:convert';
import 'package:llm_api/llm_api.dart' as llm;

import 'resources.dart';
import 'work_files.dart';

/// A child may inspect only specifically named materials in its parent's
/// *currently selected* read_file grant. Never pass the parent's registry.
class ChildReview {
  ChildReview._(this.goal, this.paths, this.readLimit);
  final String goal;
  final List<String> paths;
  final int readLimit;
  final _seen = <String>{};
  final evidence = <String>{};
  var _calls = 0;
  bool get inspectedAll => paths.every(_seen.contains);

  static ChildReview? parse(Map<String, Object?> args, List<String> selected) {
    if (args.isEmpty && selected.contains('inventory_root')) return null;
    if (!selected.contains('read_file') ||
        args.keys.any((k) => !{'goal', 'paths', 'maxReads'}.contains(k))) {
      throw StateError('文件委派须已选择 read_file，只允许明确的只读目标和材料清单');
    }
    final goal = args['goal'];
    final raw = args['paths'];
    final limit = args['maxReads'] ?? 4;
    if (goal is! String ||
        goal.trim().isEmpty ||
        goal.length > 320 ||
        raw is! List ||
        raw.isEmpty ||
        raw.length > 4 ||
        limit is! int ||
        limit < raw.length ||
        limit > 6 ||
        raw.any((p) => p is! String || p.isEmpty || p.length > 240)) {
      throw const FormatException('须提供简短目标、1–4 个不同相对文件路径和足以查阅材料的 1–6 次预算');
    }
    final paths = raw.cast<String>().toSet();
    if (paths.length != raw.length) throw const FormatException('材料路径重复');
    return ChildReview._(goal.trim(), List.unmodifiable(paths), limit);
  }

  static Map<String, Object?> schema(bool files) => llm.objectSchema(
    properties: {
      if (files) ...{
        'goal': llm.stringSchema(description: '独立只读子目标，须同时给出 paths'),
        'paths': {
          'type': 'array',
          'items': llm.stringSchema(),
          'minItems': 1,
          'maxItems': 4,
          'uniqueItems': true,
        },
        'maxReads': llm.integerSchema(minimum: 1, maximum: 6),
      },
    },
  );

  /// Limit *bytes*, not UTF-16 units. Avoid retaining whole tool outputs
  /// in the parent even for a model which quotes its inputs verbatim.
  static String clip(String value, int bytes) {
    final buffer = StringBuffer();
    var count = 0;
    for (final r in value.runes) {
      count += r <= 0x7f
          ? 1
          : r <= 0x7ff
          ? 2
          : r <= 0xffff
          ? 3
          : 4;
      if (count > bytes) break;
      buffer.writeCharCode(r);
    }
    return buffer.toString();
  }

  llm.LlmTool reader(
    WorkFiles files,
    WorkspaceResources resources,
    int pageBytes, {
    String? owner,
  }) => llm.FunctionTool(
    name: 'read_file',
    description: '仅查阅委派清单中的文件，可按行分页。不得把材料原文粘入摘要。',
    parameters: llm.objectSchema(
      properties: {
        'path': llm.stringSchema(enumValues: paths),
        'start_line': llm.integerSchema(minimum: 1),
        'end_line': llm.integerSchema(minimum: 1),
      },
      required: ['path'],
    ),
    handler: (a) async {
      final path = a['path'];
      if (++_calls > readLimit) throw StateError('子会话读取预算已用完');
      if (path is! String ||
          !paths.contains(path) ||
          a.keys.any((k) => !{'path', 'start_line', 'end_line'}.contains(k))) {
        throw StateError('文件不在本次材料清单中');
      }
      final text = await resources.use(
        files.root,
        () => files.execute('read_file', a),
        owner: owner,
      );
      final brief = clip(text, pageBytes);
      evidence.add('$path:${a['start_line'] ?? 1}');
      _seen.add(path);
      return brief.length == text.length
          ? text
          : '$brief\n[本次输出已截断，请使用行范围复核；未显示部分不可据此推断。]';
    },
  );

  Map<String, Object?> receipt(String id, String answer) {
    if (!inspectedAll || answer.trim().isEmpty) throw StateError('子会话未完成材料核对');
    return {
      'sessionId': id,
      'status': 'reviewed',
      'summary': clip(answer.trim(), 900),
      'evidence': evidence.toList(),
      'changedFiles': const [],
      'verification': '已核对材料清单中 ${_seen.length} 个文件的引用页面；不代表已读取各文件全部内容',
      'openIssues': const ['父任务仍需核验子会话结论并完成整体验收'],
    };
  }

  String request(String parent, String constraints) => jsonEncode({
    'parentTaskId': parent,
    'goal': goal,
    'materials': paths,
    'parentConstraints': clip(constraints, 1200),
    'readLimit': readLimit,
    'output': '仅返回简短结论、依据和未决事项，不复制原文，不写文件，不再委派。',
  });
}
