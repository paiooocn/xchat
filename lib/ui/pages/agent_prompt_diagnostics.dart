import 'package:flutter/material.dart';

/// Only render the allowlisted execution metadata. Never dump arbitrary trace
/// keys (a newer app might record additional fields).
Future<void> showPromptDiagnostics(
  BuildContext context,
  Future<List<Map<String, dynamic>>> records, {
  String? sessionId,
}) => showDialog<void>(
  context: context,
  builder: (context) => AlertDialog(
    title: const Text('提示词版本记录'),
    content: SizedBox(
      width: 560,
      height: 400,
      child: FutureBuilder<List<Map<String, dynamic>>>(
        future: records,
        builder: (context, s) {
          if (s.hasError) return const Text('无法读取版本记录。');
          if (!s.hasData) {
            return const Center(child: CircularProgressIndicator());
          }
          final rows = s.requireData
              .where((e) => sessionId == null || e['session'] == sessionId)
              .toList();
          if (rows.isEmpty) return const Text('本次执行暂无提示词版本记录。');
          return ListView.builder(
            itemCount: rows.length,
            itemBuilder: (context, i) {
              final row = rows[i];
              String field(String k) =>
                  row[k] is String ? row[k] as String : '—';
              String ids(String k) => row[k] is List
                  ? (row[k] as List).whereType<String>().join('、')
                  : '';
              final time = DateTime.tryParse(field('time'))?.toLocal();
              return ExpansionTile(
                title: Text('${field("role")} · ${field("model")}'),
                subtitle: Text(
                  '${time ?? "—"} · 资源包 ${field("packageVersion")}',
                ),
                children: [
                  Padding(
                    padding: const EdgeInsets.all(12),
                    child: SelectableText(
                      [
                        '配置版本：${field("revision")}',
                        '组合摘要（SHA-256）：${field("digest")}',
                        if (row['task'] is String) '任务：${field("task")}',
                        if (row['run'] is String) '执行批次：${field("run")}',
                        '会话：${field("session")}',
                        '专长：${ids("expertise").isEmpty ? "无" : ids("expertise")}',
                        '技能：${ids("skills").isEmpty ? "无" : ids("skills")}',
                      ].join('\n'),
                    ),
                  ),
                ],
              );
            },
          );
        },
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('关闭'),
      ),
    ],
  ),
);
