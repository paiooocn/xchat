import 'package:llm_api/llm_api.dart' as llm;

import '../../skills/skill_script.dart';
import '../../skills/skill_store.dart';
import 'resources.dart';
import 'work_files.dart';

/// A stage authorizes individual entry points, not every script in a skill.
/// The engine asks for approval before invoking this tool.
class WorkScript extends SkillScriptTool {
  WorkScript(
    SkillStore store,
    this.selected,
    this.files,
    this.resources,
    this.writable, {
    this.onRun,
    this.owner,
  }) : super(store, selected.map((id) => id.split(':')[1]).toSet(), files.root);

  final Set<String> selected;
  final WorkFiles files;
  final WorkspaceResources resources;
  final bool writable;
  final String? owner;

  /// Called with the capability id after a run exits successfully, so the
  /// report can cite the script as evidence.
  final void Function(String id)? onRun;

  @override
  String get description =>
      '${super.description} 仅允许当前阶段列出的 skill 和 script 组合。'
      '${writable ? "写回需明确授权。" : "当前不可写回。"}';

  @override
  Map<String, Object?> get parameters => {
    ...super.parameters,
    'properties': {
      ...super.parameters['properties'] as Map<String, Object?>,
      'skill': {'type': 'string', 'enum': enabled.toList()},
      'script': {
        'type': 'string',
        'enum': selected
            .map((id) => id.split(':').skip(2).join(':'))
            .toSet()
            .toList(),
      },
      if (!writable)
        'writableFiles': {
          'type': 'array',
          'items': {'type': 'string'},
          'maxItems': 0,
        },
    },
  };

  @override
  Future<Object?> call(
    Map<String, Object?> arguments, {
    llm.CancelToken? cancel,
  }) async {
    final script = (arguments['script'] as String).replaceFirst(
      RegExp(r'^\./'),
      '',
    );
    if (!selected.contains('script:${arguments["skill"]}:$script')) {
      throw const FormatException('当前阶段未选择该脚本');
    }
    final writes = List<String>.from(
      arguments['writableFiles'] as List? ?? const [],
    );
    if (writes.isNotEmpty && !writable) {
      throw const FormatException('当前任务未授权写回');
    }
    final inputs = {
      ...writes,
      ...List<String>.from(arguments['files'] as List? ?? const []),
    };
    if (inputs.length > 64) throw const FormatException('文件过多');
    return resources.use(
      files.root,
      () async {
        cancel?.throwIfCancelled();
        await files.before(name);
        for (final path in inputs) {
          await files.resolve(path);
        }
        if (!files.valid()) throw StateError('任务已变化');
        final result = await super.call(arguments, cancel: cancel);
        if (result is Map && result['exitCode'] == 0) {
          onRun?.call('script:${arguments["skill"]}:$script');
        }
        return result;
      },
      write: writes.isNotEmpty,
      owner: owner,
    );
  }
}
