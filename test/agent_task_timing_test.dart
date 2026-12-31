import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xchat/data/agent_store.dart';
import 'package:xchat/models/agent_task_timing.dart';
import 'package:xchat/models/agent_workspace.dart';

import 'sidebar_tab_test.dart' show buildState;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('cross-day elapsed, subsecond, missing and reversed clocks', () {
    final start = DateTime(2026, 12, 30, 23, 59, 50).toUtc();
    final end = start.add(const Duration(days: 1, seconds: 14));
    String format(DateTime? a, DateTime b) => AgentTaskTiming.reportText({
      'startedAt': a?.toIso8601String(),
      'endedAt': b.toIso8601String(),
    });
    final text = format(start, end);
    expect(text, contains('2026-12-30 23:59:50'));
    expect(text, contains('2027-01-01 00:00:04'));
    expect(text, contains('总耗时：1 天 14 秒'));
    expect(format(start, start), contains('不到 1 秒'));
    expect(format(null, end), contains('总耗时：未知（历史记录缺失）'));
    expect(format(end, start), contains('总耗时：未知（系统时间异常）'));
  });

  test(
    'queue, interrupted recovery and completed continuation keep distinct cycles',
    () async {
      final app = await buildState();
      addTearDown(app.dispose);
      var db = await AgentStore.open(app.paths);
      final p = await db.linkProject('项目', app.paths.projectsDir);
      final req = await db.append('origin', 'user', '做事', projectId: p);
      await db.claim(req);
      final id = await db.dispatch(
        req,
        title: '做事',
        phase: '处理',
        capabilities: [],
        writable: false,
      );
      await db.append('reply', 'assistant', '已受理', replyTo: req);
      expect(db.tasks.single.fields['taskTiming'], isEmpty);
      await db.transition(
        id,
        WorkStatus.queued,
        WorkStatus.paused,
        'before-start',
        report: '暂停',
      );
      await db.transition(
        id,
        WorkStatus.paused,
        WorkStatus.queued,
        'before-start',
      );
      expect(db.tasks.single.fields['taskTiming'], isEmpty);
      await db.start(db.tasks.single, 'r1');
      final start = (db.tasks.single.fields['taskTiming'] as Map)['startedAt'];
      expect(start, isA<String>());
      await db.transition(
        id,
        WorkStatus.running,
        WorkStatus.waitingApproval,
        'r1',
      );
      await db.transition(
        id,
        WorkStatus.waitingApproval,
        WorkStatus.interrupted,
        'r1',
        report: '中断',
      );
      db = await AgentStore.open(app.paths);
      await db.transition(id, WorkStatus.interrupted, WorkStatus.queued, 'r1');
      await db.start(db.tasks.single, 'r2');
      expect((db.tasks.single.fields['taskTiming'] as Map)['startedAt'], start);
      await db.transition(
        id,
        WorkStatus.running,
        WorkStatus.completed,
        'r2',
        report: '第一轮完成',
      );
      final first = db.timeline.last;
      final timing = first['taskTiming'] as Map;
      expect(timing['startedAt'], start);
      expect(timing['endedAt'], db.tasks.single.fields['updatedAt']);
      expect(db.tasks.single.fields['result'], '第一轮完成');
      expect(db.timeline.where((r) => r['taskTiming'] != null), hasLength(1));

      final next = await db.append(
        'next',
        'user',
        '接着做新工作',
        projectId: p,
        taskId: id,
        deferTask: true,
      );
      await db.claim(next);
      expect(
        await db.dispatch(
          next,
          target: id,
          title: '接着做',
          phase: '处理',
          capabilities: [],
          writable: false,
        ),
        id,
      );
      expect(db.tasks.single.fields['taskTiming'], isEmpty);
      await db.start(db.tasks.single, 'r3');
      final newStart =
          (db.tasks.single.fields['taskTiming'] as Map)['startedAt'];
      expect(
        DateTime.parse(
          newStart as String,
        ).isBefore(DateTime.parse(timing['endedAt'] as String)),
        isFalse,
      );
      await db.transition(
        id,
        WorkStatus.running,
        WorkStatus.completed,
        'r3',
        report: '第二轮完成',
      );
      expect(db.timeline.where((r) => r['taskTiming'] != null), hasLength(1));
      await db.append('reply2', 'assistant', '接续成功', replyTo: next);
      db = await AgentStore.open(app.paths);
      expect(db.timeline.where((r) => r['taskTiming'] != null), hasLength(2));
      expect(db.messageById(first['id'] as String), first);
      expect((db.timeline.last['taskTiming'] as Map)['startedAt'], newStart);
    },
  );

  test(
    'older in-progress task has unknown start, not a fabricated resume or message timestamp',
    () async {
      final app = await buildState();
      addTearDown(app.dispose);
      var db = await AgentStore.open(app.paths);
      final p = await db.linkProject('旧项目', app.paths.projectsDir);
      final id = await db.createTask(p, '旧任务');
      await db.start(db.tasks.single, 'legacy-run');
      // Isolated fixture on disk representing the prior schema.
      final file = File(db.statePath);
      final snapshot = jsonDecode(await file.readAsString()) as Map;
      (snapshot['tasks'] as List).single.remove('taskTiming');
      await file.writeAsString(jsonEncode(snapshot));
      db = await AgentStore.open(app.paths);
      await db.transition(
        id,
        WorkStatus.running,
        WorkStatus.interrupted,
        'legacy-run',
      );
      await db.transition(
        id,
        WorkStatus.interrupted,
        WorkStatus.queued,
        'legacy-run',
      );
      await db.start(db.tasks.single, 'resume');
      expect(
        (db.tasks.single.fields['taskTiming'] as Map)['startedAt'],
        isNull,
      );
      await db.transition(
        id,
        WorkStatus.running,
        WorkStatus.completed,
        'resume',
        report: '旧任务完成',
      );
      expect(db.timeline.single['text'], contains('开始时间：未知'));
      expect(db.timeline.single['text'], contains('总耗时：未知'));
      expect(
        (db.timeline.single['taskTiming'] as Map)['endedAt'],
        db.tasks.single.fields['updatedAt'],
      );
    },
  );
}
