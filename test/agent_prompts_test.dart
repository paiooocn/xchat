import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:llm_api/llm_api.dart' as llm;
import 'package:xchat/agent/prompts/decision_baseline.dart';
import 'package:xchat/agent/prompts/prompt_store.dart';
import 'package:xchat/models/session.dart';
import 'package:xchat/models/session_message.dart';
import 'package:xchat/models/provider_config.dart';

class _Bundle extends CachingAssetBundle {
  _Bundle(this.change);
  final String Function(String, String) change;
  @override
  Future<ByteData> load(String key) async {
    final text = await File(key).readAsString();
    return ByteData.sublistView(
      Uint8List.fromList(utf8.encode(change(key, text))),
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late PromptStore store;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('xchat_prompt_test_');
    store = PromptStore(dir.path);
  });
  tearDown(() async {
    await dir.delete(recursive: true);
  });
  test(
    'all roles and conditional workflows render the pre-migration baseline byte for byte',
    () async {
      final snap = await store.current();
      final builder = PromptBuilder(snap);
      final baseline = jsonDecode(
        await File('test/fixtures/m12/request_baseline.json').readAsString(),
      );
      for (final id in ['global', 'plan', 'work', 'inventory', 'review']) {
        expect(builder.role(id), baseline[id == 'global' ? 'global_' : id]);
      }
      for (final e in (baseline['toolLimits'] as Map).entries) {
        expect(PromptBuilder.toolLimit(e.key as String), e.value);
      }
      expect(PromptBuilder.toolLimit('review', approvedReads: 2), 3);
      expect(
        () => PromptBuilder.toolLimit('review', approvedReads: 7),
        throwsArgumentError,
      );
      final lines = (baseline['workLines'] as List).cast<String>();
      for (final pending in [false, true]) {
        for (final remote in [false, true]) {
          for (final repairing in [false, true]) {
            final v = builder.work(
              goal: '示例"{{pending}}"',
              phase: '审查',
              selected: ['read_file'],
              pendingGoals: pending ? ['复核'] : [],
              remote: remote,
              repairing: repairing,
              added: ['X'],
              expertise: ['专长'],
            );
            expect(
              v,
              [
                baseline['work'],
                pending
                    ? lines[0].replaceAll('{{pending}}', '["复核"]')
                    : lines[1],
                remote ? lines[2] : lines[3],
                lines[4],
                lines[5],
                if (repairing) lines[6].replaceAll('{{added}}', '["X"]'),
                lines[7].replaceAll(
                  '{{plan}}',
                  jsonEncode({
                    'goal': '示例"{{pending}}"',
                    'phase': '审查',
                    'capabilities': ['read_file'],
                  }),
                ),
                '专长',
              ].join('\n'),
            );
          }
        }
      }
      for (final e in decisionBaseline.entries) {
        expect(snap.modules[e.key]!.text, e.value);
        expect(snap.modules[e.key]!.editable, false);
      }
    },
  );
  test(
    'request assembly preserves system notes, ordering, live tools and user scope',
    () async {
      final snap = await store.current();
      final session = Session(
        id: 'session',
        sandbox: 'fake',
        createdAt: DateTime.utc(2020),
        updatedAt: DateTime.utc(2020),
        model: 'stub',
      )..systemPrompt = PromptBuilder(snap).role('global');
      session.messages.add(
        SessionMessage(id: 'ask', role: MessageRole.user, content: '查询'),
      );
      const tool = llm.ToolDefinition(
        name: 'list_tasks',
        description: '查询',
        parameters: {'type': 'object', 'properties': {}},
      );
      Future<llm.ChatRequest> request(List<llm.ToolDefinition> tools) =>
          PromptBuilder.request(
            session,
            provider: ProviderConfig(id: 'p', name: 'stub'),
            systemNote: PromptBuilder.runtimeNote(['RUNTIME', null, 'MEMORY']),
            scope: {'taskId': 't'},
            skills: {},
            tools: tools,
            taskId: null,
            reasoning: null,
          );
      final r = await request([tool]);
      expect(r.messages.map((m) => m.role.name), ['system', 'user']);
      expect(
        r.messages.first.text,
        '${session.systemPrompt}\n\nRUNTIME\n\nMEMORY',
      );
      expect(
        r.messages.last.text,
        '【本轮状态】{"taskId":"t","tools":["list_tasks"],"skills":[]}\n查询',
      );
      expect(r.tools.single.toJson(), tool.toJson());
      expect((await request([])).tools, isEmpty);
    },
  );
  test(
    'upgrades rebase append, retain replace + differences, preserve task pins; new modules auto-discover',
    () async {
      final initial = await store.current();
      await store.save('global', 'append', '追加说明');
      await store.save('work', 'replace', '自定义执行');
      final saved = await store.current(), pinned = await store.forTask('t');
      final upgraded = PromptStore(
        dir.path,
        bundle: _Bundle((p, s) {
          if (p.endsWith('roles/global.md') || p.endsWith('roles/work.md')) {
            return '新版\n';
          }
          if (p.endsWith('manifest.json')) {
            final d = jsonDecode(s) as Map;
            d['packageVersion'] = '1.2.0';
            final list = d['modules'] as List;
            list.add({
              ...list.first as Map,
              'id': 'new.role',
              'path': 'roles/global.md',
            });
            return jsonEncode(d);
          }
          return s;
        }),
      );
      final changed = await upgraded.current();
      expect(changed.render('global'), '新版\n追加说明');
      expect(changed.render('work'), '自定义执行');
      expect(changed.modules['work']!.baseText, initial.render('work'));
      expect(changed.warnings['work'], contains('上游'));
      expect(changed.modules, contains('new.role'));
      expect(
        (await upgraded.forTask('t')).render('global'),
        pinned.render('global'),
      );
      expect(
        (await upgraded.forTask('t2')).render('global'),
        changed.render('global'),
      );
      expect(
        (await upgraded.revision(saved.revision)).render('global'),
        saved.render('global'),
      );
      await upgraded.rollback('builtin');
      expect((await upgraded.current()).render('global'), '新版');
    },
  );
  test(
    'incompatible draft falls back without deletion; validate dependencies, variables and schema before use',
    () async {
      await store.importConfig(
        jsonEncode({
          'schemaVersion': 1,
          'modules': {
            'work.pending': {
              'mode': 'replace',
              'content': '原稿 {{bad}}',
              'baseVersion': '2.0.0',
            },
          },
        }),
      );
      final snap = await store.current();
      expect(snap.modules['work.pending']!.custom, contains('原稿'));
      expect(
        snap.modules['work.pending']!.effective,
        snap.modules['work.pending']!.text,
      );
      expect(snap.warnings['work.pending'], contains('内置'));
    },
  );
  test(
    'read-only boundaries, template limits, root isolation, sanitized exports and traces',
    () async {
      final base = await store.current();
      await expectLater(
        store.save('work.boundary', 'replace', '拒绝'),
        throwsFormatException,
      );
      await expectLater(
        store.save('work.pending', 'replace', '无变量'),
        throwsFormatException,
      );
      await expectLater(
        store.save('global', 'append', 'a' * 8200),
        throwsFormatException,
      );
      await store.save('global', 'replace', '按规定操作');
      final snap = await store.current();
      final other = PromptStore('${dir.path}/other');
      expect((await other.current()).render('global'), base.render('global'));
      final exported = await store.exportConfig();
      await other.importConfig(exported);
      expect((await other.current()).render('global'), '按规定操作');
      await other.save('global', 'builtin', '');
      expect((await other.current()).render('global'), base.render('global'));
      final entries = (await store.history()).toSet();
      expect(entries, containsAll(['builtin', snap.revision]));
      await store.trace(
        snap,
        role: 'work',
        session: 's',
        task: 't',
        run: 'r',
        model: 'stub',
        selected: ['skill:math', 'expertise:review'],
        rendered: 'PRIVATE REQUEST SECRET',
      );
      final log = await store.diagnostics('t');
      expect(log.single['digest'], matches(RegExp(r'^[0-9a-f]{64}$')));
      expect(log.single['skills'], ['skill:math']);
      expect(jsonEncode(log), isNot(contains('PRIVATE REQUEST')));
      expect(exported, isNot(contains('diagnostics')));
      await store.save('global', 'append', 'api_key=private-test-token');
      await expectLater(store.exportConfig(), throwsFormatException);
      await expectLater(store.forTask('../escape'), throwsFormatException);
      await expectLater(store.revision('../x'), throwsFormatException);
    },
  );
  test(
    'manifest rejects missing/cyclic dependency, invalid version, and required variable mismatches',
    () async {
      for (final issue in ['dependency', 'cycle', 'version', 'variable']) {
        final broken = PromptStore(
          dir.path,
          bundle: _Bundle((p, s) {
            if (!p.endsWith('manifest.json')) return s;
            final d = jsonDecode(s) as Map;
            final m = (d['modules'] as List).first;
            if (issue == 'dependency') m['depends'] = ['absent'];
            if (issue == 'cycle') m['depends'] = [m['id']];
            if (issue == 'version') m['version'] = 'bad';
            if (issue == 'variable') m['variables'] = ['absent'];
            return jsonEncode(d);
          }),
        );
        await expectLater(broken.current(), throwsFormatException);
      }
    },
  );
}
