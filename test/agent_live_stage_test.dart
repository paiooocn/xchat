import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xchat/models/app_config.dart';
import 'package:xchat/models/extension_app.dart';
import 'package:xchat/agent/workspace/planning.dart';
import 'package:xchat/agent/workspace/qianwen_decision.dart';
import 'sidebar_tab_test.dart' show buildState;

// Opt in with XCHAT_LIVE_ROOT. Uses the configured paid models and copies of
// installed skills, plus synthetic data and loopback-only extension endpoints.
void main() {
  final http = HttpOverrides.current;
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = http;
  final root = Platform.environment['XCHAT_LIVE_ROOT'];
  test(
    'live stage routing with isolated publishing fixtures',
    () async {
      final app = await buildState();
      final dir = Directory(app.paths.root);
      addTearDown(() async {
        app.dispose();
        await dir.delete(recursive: true);
      });
      app.config = AppConfig.fromJson(
        jsonDecode(await File('$root/config.json').readAsString()),
      );
      final cfg = app.config.decision;
      expect(cfg.enabled && cfg.tools, isTrue);
      final service = cfg.resolve(app.config.providers)!;
      debugPrint('models ${app.appFeatureTarget.$2} decision ${service.id}');
      final skill = Directory('$root/skills');
      await for (final entry in skill.list(
        recursive: true,
        followLinks: false,
      )) {
        if (entry is File) {
          final f = File(
            '${app.paths.skillsDir}${entry.path.substring(skill.path.length)}',
          );
          await f.parent.create(recursive: true);
          await entry.copy(f.path);
        }
      }
      await Link(
        '${app.paths.runtimeDir}/node-v24.24.0',
      ).create('$root/runtime/node-v24.24.0');
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final base = 'http://127.0.0.1:${server.port}';
      final hits = <String>[];
      server.listen((r) async {
        final res = r.response;
        res.headers.contentType = ContentType.json;
        if (r.uri.path == '/schedule') {
          hits.add('http');
          res.write(
            jsonEncode({'issue': 'LIME-482', 'deadline': '2031-02-07'}),
          );
        } else if (r.method == 'POST') {
          final body = jsonDecode(await utf8.decoder.bind(r).join());
          final method = body['method'];
          if (method == 'server/discover') {
            res.write(
              jsonEncode({
                'jsonrpc': '2.0',
                'id': body['id'],
                'error': {'code': -32601, 'message': 'Method not found'},
              }),
            );
          } else if (body['id'] == null) {
            res.statusCode = 202;
          } else {
            if (method == 'tools/call') hits.add('mcp');
            res.write(
              jsonEncode({
                'jsonrpc': '2.0',
                'id': body['id'],
                'result': switch (method) {
                  'initialize' => {
                    'protocolVersion': body['params']['protocolVersion'],
                    'capabilities': {'tools': {}},
                    'serverInfo': {'name': 'editorial', 'version': '1.0'},
                  },
                  'tools/list' => {
                    'tools': [
                      {
                        'name': 'brief',
                        'description': '查询编辑部投稿要求',
                        'inputSchema': {'type': 'object', 'properties': {}},
                      },
                    ],
                  },
                  'tools/call' => {
                    'content': [
                      {'type': 'text', 'text': '栏目代号 PINE-719，要求短篇，避免套话。'},
                    ],
                  },
                  _ => {},
                },
              }),
            );
          }
        } else {
          res.statusCode = 405;
        }
        await res.close();
      });
      final mcp = ExtensionApp(
        id: 'desk',
        slug: 'desk',
        name: '编辑部',
        kind: ExtensionKind.mcpRemote,
        url: '$base/mcp',
        tools: [
          ExtensionToolState(
            name: 'brief',
            enabled: true,
            description: '查询编辑部投稿要求和栏目代号，无参数',
          ),
        ],
      );
      final api = ExtensionApp(
        id: 'pub',
        slug: 'pub',
        name: '出版日历',
        kind: ExtensionKind.httpApi,
        url: base,
        tools: [
          ExtensionToolState(
            name: 'schedule',
            enabled: true,
            urlTemplate: '/schedule',
            description: '查询出版日历的刊期编号与截稿日期，无参数',
          ),
        ],
      );
      Future<dynamic> readConfig(String file) async =>
          jsonDecode(await File('$root/$file').readAsString());
      final overrides = File('$root/expertises.json');
      if (await overrides.exists()) {
        await overrides.copy(app.paths.expertiseFile);
        app.expertises = await app.expertiseRepository.load();
      }
      final extensions = await readConfig('extensions/apps.json');
      final vault = await readConfig('extensions/vault.json');
      app.extensionHub.vault = Map<String, String>.from(
        (vault is List ? vault.first : vault)['vars'],
      );
      app.extensionHub.apps = [
        mcp,
        api,
        for (final e in extensions['extensions']) ?ExtensionApp.fromJson(e),
      ];
      final catalog = await Planning.catalog(app, writable: true);
      final counts = <String, int>{};
      for (final id in catalog.keys) {
        final k = id.contains(':') ? id.split(':').first : 'project';
        counts[k] = (counts[k] ?? 0) + 1;
      }
      debugPrint(
        'catalog ${catalog.length} $counts sensitive=${catalog.values.where((v) => Planning.sensitive(app, [v])).length}',
      );
      final proj = await Directory.systemTemp.createTemp('agent-review');
      addTearDown(() => proj.delete(recursive: true));
      await File(
        '${proj.path}/draft.md',
      ).writeAsString('清晨，林清推开门。她深吸一口气。这一刻她终于明白，命运的齿轮开始转动。');
      final check = await app.extensionHub.sessionFor(mcp, sandbox: proj.path);
      expect((await check.listTools()).single['name'], 'brief');
      final a = app.agent;
      await a.ready;
      final db = a.store!;
      await db.linkProject('试刊', proj.path);
      a.select(db.projects.single);
      a.draft.text =
          '我想把项目里的 draft.md 投给试刊。请根据编辑部最新的投稿要求，帮我判断这篇稿子适合投哪个栏目，给出栏目代号。稿子里有没有明显的 AI 腔？请指出具体位置、给出检测依据和一句自然的改写。还想知道最近一期的刊期编号和截稿日期。最后给我一份可以直接参考的投稿建议。';
      await a.send();
      var last = '';
      for (var i = 0; i < 1800; i++) {
        for (final r in app.approvalCenter.pending.toList()) {
          bool checkScript() {
            final args = jsonDecode(r.arguments) as Map;
            return args['skill'] == 'story-deslop' &&
                {
                  'scripts/check-ai-patterns.js',
                  'scripts/check-degeneration.js',
                }.contains(
                  (args['script'] as String?)?.replaceFirst(
                    RegExp(r'^\./'),
                    '',
                  ),
                ) &&
                ((args['writableFiles'] as List?) ?? []).isEmpty &&
                ((args['files'] as List?) ?? []).every((f) => f == 'draft.md');
          }

          final ok =
              r.scope?.root == proj.path &&
              ({
                    'project_read',
                    'set_phase',
                    'request_capabilities',
                    'read_file',
                    'glob',
                    'list_dir',
                    'file_stats',
                    'grep_file',
                    'load_skill',
                    ...mcp.offeredModelToolNames,
                    ...api.offeredModelToolNames,
                  }.contains(r.tool) ||
                  r.tool == 'skill_run_script' && checkScript());
          debugPrint('approval ${r.tool} $ok');
          app.approvalCenter.resolve(r.id, ok);
        }
        final current = jsonEncode(
          db.tasks.map((t) => [t.status.name, t.fields['phases']]).toList(),
        );
        if (last != current) {
          debugPrint(current);
          last = current;
        }
        if (!a.busy && !db.tasks.any((t) => t.active)) break;
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      debugPrint(
        'global error ${a.error} hits $hits decisions ${app.decisionUsage["success"]}/${app.decisionUsage["requests"]}',
      );
      for (final e in db.timeline.skip(1)) {
        debugPrint(
          'report ${e["text"].toString().substring(0, e["text"].toString().length.clamp(0, 450))}',
        );
      }
      if (app.decisionUsage['fallback'] > 0) {
        try {
          await QianwenDecision(service).probe();
          debugPrint('probe OK');
        } on DecisionFailure catch (e) {
          debugPrint('probe $e');
        }
      }
      final t = db.tasks.single;
      final session = await db.read(t.sessionId);
      for (final m in session.messages.where((m) => m.toolName != null)) {
        final s = m.content ?? '';
        debugPrint(
          'result ${m.toolName} ${s.substring(0, s.length.clamp(0, 135))}',
        );
      }
      await app.extensionHub.disconnect(mcp);
      expect(t.status.name, 'completed');
      final phases = (t.fields['phases'] as List).cast<Map>();
      debugPrint('autonomous phases ${phases.length}');
      expect(phases.length, greaterThan(1), reason: '复杂任务应自主分阶段');
      expect(phases.every((p) => p['source'] == '千问决策模型'), isTrue);
      final report = session.messages.last.content ?? '';
      for (final fact in ['PINE-719', 'LIME-482', '2031']) {
        expect(report, contains(fact));
      }
      expect(
        phases.any(
          (p) => (p['capabilities'] as List).toSet().containsAll({
            'expertise:office',
            'skill:story-deslop',
            'script:story-deslop:scripts/check-ai-patterns.js',
          }),
        ),
        isTrue,
      );
      expect(hits, containsAll(['mcp', 'http']));
      expect(app.decisionUsage['success'], greaterThanOrEqualTo(3));
      expect(
        session.messages.any(
          (m) =>
              m.toolName == 'skill_run_script' &&
              (m.content ?? '').contains('trailer-summary'),
        ),
        isTrue,
      );
    },
    skip: root == null,
    timeout: const Timeout(Duration(minutes: 4)),
  );
}
