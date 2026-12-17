import 'package:flutter_test/flutter_test.dart';
import 'package:xchat/models/extension_app.dart';
import 'package:xchat/models/extension_http.dart';
import 'package:xchat/models/http_api_doc_import.dart';

const String _sampleDoc = '''
你可以通过 HTTP 接口（不需要浏览器、不需要登录）操作「问卷web」这个问卷平台，请按下面的方式接入。

应用地址：https://qua.kmmbkj.cn/
API Key：-uIpTzPEPf8AyHEsqCvaEdUgxe400h-uCy-0anF84Wg
鉴权：所有请求带请求头 X-API-Key: -uIpTzPEPf8AyHEsqCvaEdUgxe400h-uCy-0anF84Wg
     （也支持 Authorization: Bearer -uIpTzPEPf8AyHEsqCvaEdUgxe400h-uCy-0anF84Wg，或查询参数 ?api_key=-uIpTzPEPf8AyHEsqCvaEdUgxe400h-uCy-0anF84Wg）

第一步（必做）：GET https://qua.kmmbkj.cn/admin/agent-ops
  返回完整的 markdown API 文档（本应用所有可用接口的入参 / 出参 / 错误码），后续调用以它为准。

常用接口：
- 获取「生成 md 问卷」的提示词：GET https://qua.kmmbkj.cn/admin/prompt
- 问卷列表：GET https://qua.kmmbkj.cn/admin/api/questionnaires
- 单份问卷定义（与「编辑」请求体同构）：GET https://qua.kmmbkj.cn/admin/api/questionnaires/{slug}
- 上传新问卷（整份 .md 文本）：POST https://qua.kmmbkj.cn/admin/import
  body: {"slug": "<标识>", "content": "<整份 md，含 YAML front matter>"}
- 编辑问卷（整份替换，不是增量）：POST https://qua.kmmbkj.cn/admin/q/{slug}/edit
  body: 上面「单份问卷定义」的响应体（改完需要的字段后整体回传）
- 导出答卷数据 XLSX：GET https://qua.kmmbkj.cn/admin/q/{slug}/export
- 生成 1080×1920 分享海报：GET https://qua.kmmbkj.cn/admin/q/{slug}/poster
  换底图（图片二进制直传）：POST https://qua.kmmbkj.cn/admin/q/{slug}/poster/bg

典型流程：先 GET /admin/prompt 拿到 md 格式说明 → 把用户给的 Word / Excel / TXT 原始问卷转成 .md →
POST /admin/import 上传 → GET /admin/api/questionnaires 取回填写短码（/q/{code}）发给填写者 →
需要数据时 GET /admin/q/{slug}/export 取回 XLSX。

注意：此 Key 等同管理员权限，不要写进公开日志或仓库；调用失败先看响应体里的 detail。
''';

const String _apiKey = '-uIpTzPEPf8AyHEsqCvaEdUgxe400h-uCy-0anF84Wg';

void main() {
  group('从给 Agent 的接入文档创建 HTTP API 封装', () {
    test('识别名称 / slug / 应用地址 / 鉴权头 / 密钥槽位', () {
      final doc = parseHttpApiDoc(_sampleDoc);
      expect(doc.ok, isTrue, reason: doc.error);
      expect(doc.name, '问卷web');
      // 「问卷web」的 ascii 部分 web 太通用 ⇒ slug 用主机首段 qua
      expect(doc.slug, 'qua');
      expect(doc.baseUrl, 'https://qua.kmmbkj.cn/');
      expect(doc.headers, <String, String>{'X-API-Key': r'${QUA_API_KEY}'});
      expect(doc.slots.single.name, 'QUA_API_KEY');
      expect(doc.slots.single.isSecret, isTrue);
      expect(doc.secrets.single.varName, 'QUA_API_KEY');
      expect(doc.secrets.single.value, _apiKey);
      // 定义里不许出现明文
      expect(doc.headers.values.join(), isNot(contains(_apiKey)));
      expect(doc.tools.any((tool) => tool.urlTemplate.contains(_apiKey)), isFalse);
    });

    test('识别出 9 个接口：method / 相对 URL 模板 / 说明 / 参数', () {
      final doc = parseHttpApiDoc(_sampleDoc);
      expect(doc.tools, hasLength(9));
      final byName = <String, ExtensionToolState>{
        for (final tool in doc.tools) tool.name: tool,
      };
      expect(byName.keys, <String>[
        'admin_agent_ops',
        'admin_prompt',
        'admin_api_questionnaires',
        'admin_api_questionnaires_slug',
        'admin_import',
        'admin_q_slug_edit',
        'admin_q_slug_export',
        'admin_q_slug_poster',
        'admin_q_slug_poster_bg',
      ]);

      // 「第一步（必做）」没有中文标签 ⇒ 用下一行说明兜底
      final ops = byName['admin_agent_ops']!;
      expect(ops.httpMethod, 'GET');
      expect(ops.urlTemplate, '/admin/agent-ops');
      expect(ops.description, contains('返回完整的 markdown API 文档'));

      final prompt = byName['admin_prompt']!;
      expect(prompt.description, '获取「生成 md 问卷」的提示词');
      expect(prompt.httpMethod, 'GET');
      expect(prompt.urlTemplate, '/admin/prompt');
      expect(prompt.params, isEmpty);
      expect(prompt.enabled, isFalse, reason: 'P4：导入的工具默认不启用');

      // {slug} 自动变成 path 参数
      final one = byName['admin_api_questionnaires_slug']!;
      expect(one.urlTemplate, '/admin/api/questionnaires/{slug}');
      expect(one.params.single.name, 'slug');
      expect(one.params.single.location, kHttpParamPath);
      expect(one.params.single.required, isTrue);

      // body 示例 JSON ⇒ body 参数（描述取自 <占位> 文字）
      final upload = byName['admin_import']!;
      expect(upload.httpMethod, 'POST');
      expect(upload.urlTemplate, '/admin/import');
      expect(upload.params.map((p) => p.name), <String>['slug', 'content']);
      expect(upload.params.every((p) => p.location == kHttpParamBody), isTrue);
      expect(upload.params.last.description, '整份 md，含 YAML front matter');

      // body 是中文说明（不是 JSON）⇒ 不生成 body 参数，只留 path 参数
      final edit = byName['admin_q_slug_edit']!;
      expect(edit.params.map((p) => p.name), <String>['slug']);

      // 「典型流程」里的裸写法（没有 method）不算接口
      expect(doc.tools.where((t) => t.name.contains('prompt_2')), isEmpty);
    });

    test('body 示例里的嵌套对象/数组 ⇒ object / array 参数（不再是字符串）', () {
      final doc = parseHttpApiDoc('''
「万相生图」接入说明
应用地址：https://api.example.com
API Key：demo-key-0123456789abcdef
鉴权：所有请求带请求头 Authorization: Bearer demo-key-0123456789abcdef
- 万相生图：POST /generate
  body: {"model": "wan2.7-image-pro", "input": {"messages": [{"role": "user", "content": [{"text": "<画面描述>"}]}]}, "parameters": {"size": "2K", "n": 1}, "refs": ["a", "b"]}
''');
      expect(doc.ok, isTrue, reason: doc.error);
      final tool = doc.tools.single;
      final byName = <String, HttpParamSpec>{
        for (final p in tool.params) p.name: p,
      };
      expect(byName['model']!.type, 'string');
      expect(byName['input']!.type, 'object');
      expect(byName['parameters']!.type, 'object');
      expect(byName['refs']!.type, 'array');
      expect(byName['input']!.description, contains('JSON 对象'));
      expect(byName['input']!.description, contains('messages'));

      // 导入的定义直接构建请求：嵌套 body 仍是 JSON 对象/数组。
      final app = doc.toApp();
      final spec = buildHttpRequestSpec(
        app: app,
        tool: tool,
        arguments: <String, Object?>{
          'model': 'wan2.7-image-pro',
          'input': <String, Object?>{
            'messages': <Object?>[
              <String, Object?>{'role': 'user'},
            ],
          },
          'parameters': <String, Object?>{'size': '2K', 'n': 1},
          'refs': <Object?>['a', 'b'],
        },
        values: const <String, String>{'EXAMPLE_API_KEY': 'demo-key-0123456789abcdef'},
      );
      final body = spec.body! as Map;
      expect(body['input'], isA<Map>());
      expect((body['parameters'] as Map)['size'], '2K');
      expect(body['refs'], <Object?>['a', 'b']);
    });

    test('抽「典型流程」当使用说明（会拼进工具说明发给模型）', () {
      final doc = parseHttpApiDoc(_sampleDoc);
      expect(doc.guide, contains('典型流程'));
      expect(doc.guide, contains('/admin/import'));
      expect(doc.guide, contains('取回 XLSX'));
      expect(doc.guide, isNot(contains('注意')));
      expect(doc.toApp().guide, doc.guide);
    });

    test('使用说明 / 典型流程：容忍 Markdown 标题、加粗、列表符与多行正文', () {
      final doc = parseHttpApiDoc('''
「演示 API」接入说明
应用地址：https://api.demo.com
API Key：demo-key-0123456789abcdef
鉴权：所有请求带请求头 Authorization: Bearer demo-key-0123456789abcdef

## 典型流程
1. 先调用列表接口确认数据。
2. 再调用详情接口取单条。

### **使用说明**
- 一次最多提交 20 条。
- 失败时看返回的 code 与 message。

## 接口列表
- 列表：GET /v1/items
''');
      expect(doc.ok, isTrue, reason: doc.error);
      expect(doc.guide, contains('典型流程'));
      expect(doc.guide, contains('先调用列表接口'));
      expect(doc.guide, contains('一次最多提交 20 条'));
      expect(doc.guide, isNot(contains('接口列表')));
      expect(doc.toApp().guide, doc.guide);

      // 单行加粗 / 列表符 / 句中带「典型流程：」也认。
      final inline = parseHttpApiDoc('''
「演示 API」接入说明
应用地址：https://api.demo.com
API Key：demo-key-0123456789abcdef
鉴权：带 X-API-Key
- **典型流程**：先查列表，再取详情。
- 列表：GET /v1/items
''');
      expect(inline.ok, isTrue, reason: inline.error);
      expect(inline.guide, contains('先查列表，再取详情'));

      final prose = parseHttpApiDoc('''
「演示 API」接入说明
应用地址：https://api.demo.com
API Key：demo-key-0123456789abcdef
鉴权：带 X-API-Key
接入前请阅读本文档，典型流程：先取清单再调用。
- 列表：GET /v1/items
''');
      expect(prose.ok, isTrue, reason: prose.error);
      expect(prose.guide, contains('先取清单再调用'));

      // 合并标题「使用说明 / 典型流程」独占一行后隔空行再写正文。
      final combined = parseHttpApiDoc('''
「演示 API」接入说明
应用地址：https://api.demo.com
API Key：demo-key-0123456789abcdef
鉴权：带 X-API-Key
### 使用说明 / 典型流程

先取清单，再按 id 取详情。
- 列表：GET /v1/items
''');
      expect(combined.ok, isTrue, reason: combined.error);
      expect(combined.guide, contains('先取清单，再按 id 取详情'));
    });

    test('生成的扩展定义可直接用：HTTP 封装 / allowlist 含主机 / 工具名合法', () {
      final doc = parseHttpApiDoc(_sampleDoc);
      final app = doc.toApp();
      expect(app.kind, ExtensionKind.httpApi);
      expect(app.url, 'https://qua.kmmbkj.cn/');
      expect(app.headers['X-API-Key'], r'${QUA_API_KEY}');
      expect(app.slots.single.name, 'QUA_API_KEY');
      expect(app.tools, hasLength(9));
      expect(httpHostAllowlist(app), <String>['qua.kmmbkj.cn']);
      for (final tool in app.tools) {
        final model = app.modelToolName(tool.name);
        expect(RegExp(r'^[A-Za-z0-9_-]{1,64}$').hasMatch(model), isTrue, reason: model);
      }
    });
  });

  group('解析边界', () {
    test('只有 Bearer 鉴权 ⇒ Authorization: Bearer \${VAR}', () {
      final doc = parseHttpApiDoc('''
「演示 API」接入说明
服务地址：https://api.demo.com
Token：demo-token-1234567890
鉴权：Authorization: Bearer demo-token-1234567890
- 列表：GET https://api.demo.com/v1/items
''');
      expect(doc.ok, isTrue, reason: doc.error);
      expect(doc.headers['Authorization'], r'Bearer ${DEMO_API_KEY}');
      expect(doc.secrets.single.varName, 'DEMO_API_KEY');
      expect(doc.tools.single.httpMethod, 'GET');
      expect(doc.tools.single.urlTemplate, '/v1/items');
    });

    test('URL 里写了明文 key ⇒ 换成 \${VAR}；异源 URL 保留绝对地址；重名工具加后缀', () {
      final doc = parseHttpApiDoc('''
应用地址：https://api.demo.com
API Key：demo-key-0123456789abcdef
鉴权：带 X-API-Key 头
- 查 A：GET https://api.demo.com/v1/a?key=demo-key-0123456789abcdef
- 查 B：GET https://other.example.org/v1/a
- 查 A2：GET /v1/a?page={page}
''');
      expect(doc.ok, isTrue, reason: doc.error);
      final a = doc.tools[0];
      expect(a.urlTemplate, '/v1/a?key=\${DEMO_API_KEY}');
      final b = doc.tools[1];
      expect(b.urlTemplate, 'https://other.example.org/v1/a');
      final a2 = doc.tools[2];
      expect(a2.name, 'v1_a_2');
      expect(a2.params.single.name, 'page');
      expect(a2.params.single.location, kHttpParamQuery);
    });

    test('没有端点 / 空文本 ⇒ 明确错误', () {
      expect(parseHttpApiDoc('').error, contains('没有内容'));
      expect(parseHttpApiDoc('这里只有一段介绍，没有任何接口地址').error, contains('没有识别到接口'));
    });

    test('没有 API Key ⇒ 仍能解析端点，但给提醒', () {
      final doc = parseHttpApiDoc('''
「无鉴权站」文档
应用地址：https://open.example.com
- 列表：GET https://open.example.com/list
''');
      expect(doc.ok, isTrue);
      expect(doc.secrets, isEmpty);
      expect(doc.headers, isEmpty);
      expect(doc.notes.join(), contains('没有识别到 API Key'));
      expect(doc.tools.single.urlTemplate, '/list');
    });
  });

  group('给 Agent 的编写提示词', () {
    test('提示词内嵌的示例文档能被一次解析成功（提示词与解析规则一致）', () {
      expect(kHttpApiDocAgentPrompt, contains(kHttpApiDocAgentPromptExample));
      // 明确区分「扩展级使用说明」与「工具级说明」，避免两者写反。
      expect(kHttpApiDocAgentPrompt, contains('扩展级「使用说明」'));
      expect(kHttpApiDocAgentPrompt, contains('工具级「说明」'));
      expect(kHttpApiDocAgentPrompt, contains('不要在这里写单个接口自身'));
      final doc = parseHttpApiDoc(kHttpApiDocAgentPromptExample);
      expect(doc.ok, isTrue, reason: doc.error);
      expect(doc.name, '示例条目服务');
      expect(doc.baseUrl, 'https://demo.example.com/');
      expect(doc.headers, <String, String>{'X-API-Key': r'${DEMO_API_KEY}'});
      expect(doc.slots.single.name, 'DEMO_API_KEY');
      expect(doc.guide, startsWith('典型流程：'));
      expect(doc.tools, hasLength(5));
      // 典型流程段里不写端点 ⇒ 不会被误当成接口（否则会多出/串到别的说明）。
      expect(
        doc.tools.map((tool) => '${tool.httpMethod} ${tool.urlTemplate}').toList(),
        <String>[
          'GET /v1/items',
          'GET /v1/items?page={page}&size={size}',
          'GET /v1/items/{slug}',
          'POST /v1/items',
          'DELETE /v1/items/{slug}',
        ],
      );
      final detail = doc.tools.firstWhere(
        (tool) => tool.httpMethod == 'GET' && tool.urlTemplate == '/v1/items/{slug}',
      );
      expect(detail.description, '条目详情');
      expect(detail.params.map((p) => p.name), <String>['slug']);
      expect(detail.params.single.location, kHttpParamPath);
      final create = doc.tools.firstWhere((tool) => tool.httpMethod == 'POST');
      expect(
        create.params.map((p) => '${p.name}:${p.location}:${p.type}').toList(),
        <String>[
          'title:body:string',
          'content:body:string',
          'published:body:boolean',
        ],
      );
      expect(create.params.first.description, '标题');
    });
  });
}
