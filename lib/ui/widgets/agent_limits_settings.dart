import 'package:flutter/material.dart';
import '../../data/agent_store.dart';
import '../../models/agent_limits.dart';

/// Staged, validated changes: a running task keeps its original budget.
Future<void> editAgentLimits(BuildContext context, AgentStore store) async {
  final key = GlobalKey<FormState>();
  final values = {...store.limits.toJson()};
  String? error;
  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, update) {
        Widget field(String id, String title, int min, int max) =>
            TextFormField(
              initialValue: values[id].toString(),
              keyboardType: TextInputType.number,
              decoration: InputDecoration(labelText: title),
              validator: (s) {
                final n = int.tryParse(s ?? '');
                return n == null || n < min || n > max
                    ? '请输入 $min 至 $max 的整数'
                    : null;
              },
              onSaved: (s) => values[id] = int.parse(s!),
            );
        return AlertDialog(
          title: const Text('智能体运行限额'),
          scrollable: true,
          content: Form(
            key: key,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text('并发上限用于后续调度。其他限额在新任务创建时固定，工作和子会话共用，接续不会重置。'),
                field('parallel', '并发工作任务', 1, 8),
                field('tools', '每任务执行工具次数', 1, 256),
                field('requests', '每任务模型请求次数', 1, 2000),
                field('childDepth', '允许子会话层数（0 或 1）', 0, 1),
                field('budgetCents', '估算总预算（分；0 不限制）', 0, 10000000),
                field('reserveCents', '每次模型请求预留（分）', 0, 10000000),
                const Text(
                  '按你填写的单次金额在请求前保守预留，包括工作、子会话、压缩和阶段决策。不是供应商账单，不含统筹会话或外部工具收费。',
                ),
                if (error != null)
                  Text(
                    error!,
                    style: TextStyle(color: Theme.of(ctx).colorScheme.error),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () async {
                if (!key.currentState!.validate()) return;
                key.currentState!.save();
                try {
                  await store.setLimits(AgentLimits.fromJson(values));
                  if (ctx.mounted) Navigator.pop(ctx);
                } catch (e) {
                  if (ctx.mounted) update(() => error = '$e');
                }
              },
              child: const Text('保存'),
            ),
          ],
        );
      },
    ),
  );
}
