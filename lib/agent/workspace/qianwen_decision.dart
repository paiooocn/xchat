import '../prompts/prompt_store.dart';
import '../prompts/decision_baseline.dart';
import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;
import '../../models/provider_config.dart';
import 'decision_provider.dart';

class DecisionFailure implements Exception {
  const DecisionFailure(this.message);
  final String message;
  @override
  String toString() => message;
}

class QianwenDecision implements DecisionProvider {
  QianwenDecision(
    this.service, {
    this.timeout = const Duration(seconds: 5),
    this.threshold = .8,
    this.clientFactory = http.Client.new,
    this.owners = const {},
    this.selectTools = true,
    this.fixedProject,
    this.prompts,
  });
  final ProviderConfig service;
  final Duration timeout;
  final double threshold;
  final bool selectTools;
  final String? fixedProject;
  final PromptSnapshot? prompts;
  String _instruction(String key, [String? summary]) {
    final id = 'decision.$key';
    return prompts?.render(id, {'summary': ?summary}) ??
        decisionBaseline[id]!.replaceAll('{{summary}}', summary ?? '');
  }

  final Map<String, String> owners;
  final http.Client Function() clientFactory;
  int? tokens;
  @override
  bool get remote => true;

  static Uri endpoint(String base) {
    final uri = Uri.tryParse(base.trim());
    if (uri == null ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        !(uri.scheme == 'https' ||
            uri.scheme == 'http' &&
                ['localhost', '127.0.0.1', '::1'].contains(uri.host))) {
      throw const DecisionFailure('请配置 HTTPS 服务地址');
    }
    final path = uri.path.replaceFirst(RegExp(r'/+$'), '');
    return uri.replace(
      path: switch (path) {
        '' => '/compatible-mode/v1/systemone',
        _ when path.endsWith('/systemone') => path,
        _ => '$path/systemone',
      },
    );
  }

  Future<Map> _post(Object state, Map questions) async {
    tokens = null;
    final url = endpoint(service.baseUrl);
    if (service.apiKey.trim().isEmpty) {
      throw const DecisionFailure('服务缺少 API Key');
    }
    final req = http.Request('POST', url)
      ..followRedirects = false
      ..headers.addAll({
        'Authorization': 'Bearer ${service.apiKey.trim()}',
        'Content-Type': 'application/json',
      })
      ..bodyBytes = utf8.encode(
        jsonEncode({
          'model': 'decision-model',
          'state': state,
          'questions': questions,
        }),
      );
    final client = clientFactory();
    try {
      final res = await client
          .send(req)
          .then(http.Response.fromStream)
          .timeout(timeout);
      if (res.statusCode != 200) {
        throw DecisionFailure('HTTP ${res.statusCode}，请检查地址、地域、密钥和权限');
      }
      final data = jsonDecode(utf8.decode(res.bodyBytes)) as Map;
      final usage = data['usage'];
      final n = usage is Map ? usage['input_tokens'] : null;
      if (n is int && n >= 0) tokens = n;
      if (data['model'] != 'decision-model' || data['answers'] is! Map) {
        throw const FormatException();
      }
      return data['answers'] as Map;
    } on TimeoutException {
      throw const DecisionFailure('决策请求超时');
    } on DecisionFailure {
      rethrow;
    } catch (_) {
      throw const DecisionFailure('网络异常或返回格式不符合千问决策协议');
    } finally {
      client.close();
    }
  }

  /// Phase selection never changes the task/project binding.
  Future<Set<String>> selectPhase({
    required String goal,
    required String phase,
    String? gap,
    required List<String> previous,
    required Map<String, String> candidates,
    List<String> planned = const [],
    List<String> needs = const [],
  }) async {
    final entries = candidates.entries.toList();
    final roles = {
      for (var i = 0; i < entries.length; i++)
        if (entries[i].key.startsWith('expertise:')) 'role$i': entries[i],
    };
    final answers = await _post(
      {'goal': goal, 'phase': phase, 'active': previous, 'missing': ?gap,
        if(planned.isNotEmpty) 'planner': planned,
        if(needs.isNotEmpty) 'operations': needs,
      },
      {
        if (roles.isNotEmpty)
          'primary': {
            'type': 'choice',
            'instructions': _instruction('primary'),
            'criteria': {
              'other': '无需专长或无匹配',
              for (final r in roles.entries) r.key: r.value.value,
            },
          },
        for (var i = 0; i < entries.length; i++)
          'need$i': {
            'type': 'noul',
            'instructions': _needInstruction(entries[i].key, entries[i].value),
          },
      },
    );
    final primary = _pick(answers['primary'], {
      for (final r in roles.entries) r.key: r.value.key,
    }, threshold);
    final selected = <String>{?primary};
    for (var i = 0; i < entries.length; i++) {
      final probability = _prob(answers['need$i']);
      if (probability == null) throw const DecisionFailure('阶段能力判断不完整');
      if (probability >= threshold) selected.add(entries[i].key);
    }
    return selected;
  }

  String _needInstruction(String id, String summary) {
    if (const {
      'web_search',
      'webview_fetch',
      'http_fetch',
      'datetime',
    }.contains(id)) {
      return _instruction('need', summary);
    }
    if (id.startsWith('expertise:')) {
      return _instruction('expertise', summary);
    }
    if (id.startsWith('skill:') || id.startsWith('script:')) {
      return _instruction('skill', summary);
    }
    if (id.startsWith('http:') || id.startsWith('mcp:')) {
      return _instruction('external', summary);
    }
    return _instruction('tool', summary);
  }

  Future<void> probe() async {
    final answers = await _post('测试样本：苹果属于水果。', {
      'category': {
        'type': 'choice',
        'criteria': {'fruit': '水果', 'other': '其他'},
      },
      'check': {'type': 'noul', 'instructions': '是否提到了苹果？'},
      'rank': {
        'type': 'score',
        'instructions': '与水果的相关程度',
        'criteria': ['无关', '一般', '相关'],
      },
    });
    final rank = answers['rank'];
    if (_pick(answers['category'], {'fruit': 'fruit', 'other': 'other'}, 0) ==
            null ||
        _prob(answers['check']) == null ||
        rank is! Map ||
        rank['type'] != 'score' ||
        rank['score'] is! num ||
        !(rank['score'] as num).toDouble().isFinite ||
        rank['score'] < 0 ||
        rank['score'] > 2) {
      throw const DecisionFailure('测试响应缺少有效的分类、判断或评分');
    }
  }

  static double? _prob(dynamic answer) {
    if (answer is! Map || answer['type'] != 'noul') return null;
    final n = answer['noul'];
    return n is num && n >= 0 && n <= 1 ? n.toDouble() : null;
  }

  static String? _pick(dynamic a, Map<String, String> options, double min) {
    if (a is! Map || a['type'] != 'choice') return null;
    final n = a['confidence'];
    return n is num && n >= min && n <= 1 ? options[a['choice']] : null;
  }

  @override
  Future<Decision> choose(DecisionInput input) async {
    final projects = <String, String>{},
        tasks = <String, String>{},
        tools = <String, String>{};
    Map choice(
      Map<String, String> values,
      Map<String, String> aliases,
      String prompt,
    ) {
      final criteria = {'other': '不确定、无匹配或无需选择'};
      for (final e in values.entries) {
        final key = 'c${aliases.length}';
        aliases[key] = e.key;
        criteria[key] = e.value;
      }
      return {'type': 'choice', 'instructions': prompt, 'criteria': criteria};
    }

    final questions = <String, Object>{
      if (fixedProject == null)
        'project': choice(input.projects, projects, _instruction('project')),
      if (input.tasks.isNotEmpty)
        'task': choice(
          {
            for (final t in input.tasks.entries)
              t.key: fixedProject != null
                  ? t.value
                  : '${input.projects[owners[t.key]] ?? ""} · ${t.value}',
          },
          tasks,
          _instruction('task'),
        ),
    };
    if (selectTools) {
      for (final entry in input.capabilities.entries.take(60)) {
        final id = 'need${tools.length}';
        tools[id] = entry.key;
        questions[id] = {
          'type': 'noul',
          'instructions': _instruction('need', entry.value),
        };
      }
    }
    final answers = await _post({'request': input.goal}, questions);
    if (fixedProject != null &&
        selectTools &&
        !tools.keys.any((id) => _prob(answers[id]) != null)) {
      throw const DecisionFailure('缺少能力判断，回退至本地派发');
    }
    final project =
        fixedProject ?? _pick(answers['project'], projects, threshold);
    final taskAnswer = answers['task'];
    final task = _pick(taskAnswer, tasks, threshold);
    if (taskAnswer != null &&
        task == null &&
        (taskAnswer is! Map || taskAnswer['choice'] != 'other')) {
      throw const DecisionFailure('任务选项无效或不确定');
    }
    if (project == null || task != null && owners[task] != project) {
      throw const DecisionFailure('未能可靠确定项目或任务');
    }
    return (
      project: project,
      task: task,
      capabilities: {
        for (final e in tools.entries)
          if ((_prob(answers[e.key]) ?? 0) >= threshold) e.value,
      },
      confidence: fixedProject == null
          ? (answers['project']['confidence'] as num).toDouble()
          : 1.0,
      inputTokens: tokens,
    );
  }
}
