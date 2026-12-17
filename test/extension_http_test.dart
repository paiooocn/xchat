import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:xchat/models/extension_app.dart';
import 'package:xchat/models/extension_http.dart';

ExtensionApp _app({
  String url = 'https://api.example.com',
  List<ExtensionToolState> tools = const <ExtensionToolState>[],
  Map<String, String> headers = const <String, String>{},
  List<EnvSlot> slots = const <EnvSlot>[],
}) =>
    ExtensionApp(
      id: 'id',
      slug: 'demo',
      name: '演示',
      kind: ExtensionKind.httpApi,
      url: url,
      headers: headers,
      slots: slots,
      tools: tools,
    );

void main() {
  group('HTTP 封装：schema 与 allowlist', () {
    test('由参数表生成 schema（类型 / 必填 / 枚举）', () {
      final tool = ExtensionToolState(
        name: 'geo',
        params: <HttpParamSpec>[
          HttpParamSpec(
            name: 'city',
            location: kHttpParamPath,
            description: '城市',
          ),
          HttpParamSpec(
            name: 'limit',
            type: 'integer',
            required: false,
            enumValues: const <String>['1', '2'],
          ),
        ],
      );
      final schema = httpToolInputSchema(tool);
      final properties = schema['properties'] as Map;
      expect((properties['city'] as Map)['type'], 'string');
      expect((properties['city'] as Map)['description'], '城市');
      expect((properties['limit'] as Map)['enum'], <String>['1', '2']);
      expect(schema['required'], <String>['city']);
    });

    test('object / array 参数生成嵌套 schema（模型会传 JSON 对象/数组而非字符串）', () {
      final tool = ExtensionToolState(
        name: 'generate',
        httpMethod: 'POST',
        urlTemplate: '/generate',
        params: <HttpParamSpec>[
          HttpParamSpec(name: 'input', location: kHttpParamBody, type: 'object'),
          HttpParamSpec(
            name: 'images',
            location: kHttpParamBody,
            type: 'array',
            required: false,
          ),
        ],
      );
      final schema = httpToolInputSchema(tool);
      final properties = schema['properties'] as Map;
      final input = properties['input'] as Map;
      expect(input['type'], 'object');
      expect(input['additionalProperties'], isTrue);
      final images = properties['images'] as Map;
      expect(images['type'], 'array');
      expect(images['items'], isA<Map>());
    });

    test('allowlist 来自基础地址与绝对 URL 模板，相对模板沿用基础地址', () {
      final app = _app(
        url: 'https://api.example.com',
        tools: <ExtensionToolState>[
          ExtensionToolState(name: 'a', urlTemplate: '/v1/a'),
          ExtensionToolState(name: 'b', urlTemplate: 'https://other.example.com/v1/b'),
        ],
      );
      expect(httpHostAllowlist(app), <String>['api.example.com', 'other.example.com']);
    });
  });

  group('HTTP 封装：请求构建（I6 / 参数校验）', () {
    test('path 参数被百分号编码（/ 不能拆出新路径段），query 与已有查询串合并', () {
      final tool = ExtensionToolState(
        name: 'geo',
        httpMethod: 'GET',
        urlTemplate: '/v1/geo/{city}?lang={lang}',
        params: <HttpParamSpec>[
          HttpParamSpec(name: 'city', location: kHttpParamPath),
          HttpParamSpec(name: 'lang', location: kHttpParamQuery),
        ],
      );
      final app = _app(tools: <ExtensionToolState>[tool]);
      final spec = buildHttpRequestSpec(
        app: app,
        tool: tool,
        arguments: const <String, Object?>{'city': '杭州/西湖', 'lang': 'zh'},
        values: const <String, String>{},
      );
      expect(spec.method, 'GET');
      expect(spec.uri.host, 'api.example.com');
      expect(spec.uri.pathSegments, <String>['v1', 'geo', '杭州/西湖']);
      expect(spec.uri.queryParameters['lang'], 'zh');
    });

    test('query 位置参数进查询串；布尔/整数转换；枚举不命中报错', () {
      final tool = ExtensionToolState(
        name: 'list',
        httpMethod: 'GET',
        urlTemplate: '/v1/list?page={page}',
        params: <HttpParamSpec>[
          HttpParamSpec(name: 'page', location: kHttpParamQuery, type: 'integer'),
          HttpParamSpec(name: 'active', location: kHttpParamQuery, type: 'boolean'),
          HttpParamSpec(
            name: 'mode',
            location: kHttpParamQuery,
            enumValues: const <String>['fast', 'full'],
          ),
        ],
      );
      final app = _app(tools: <ExtensionToolState>[tool]);
      final spec = buildHttpRequestSpec(
        app: app,
        tool: tool,
        arguments: const <String, Object?>{
          'page': '2',
          'active': true,
          'mode': 'fast',
        },
        values: const <String, String>{},
      );
      expect(spec.uri.queryParameters['page'], '2');
      expect(spec.uri.queryParameters['active'], 'true');
      expect(spec.uri.queryParameters['mode'], 'fast');

      expect(
        () => buildHttpRequestSpec(
          app: app,
          tool: tool,
          arguments: const <String, Object?>{'page': '2', 'active': false, 'mode': 'x'},
          values: const <String, String>{},
        ),
        throwsA(isA<HttpApiException>()),
      );
      expect(
        () => buildHttpRequestSpec(
          app: app,
          tool: tool,
          arguments: const <String, Object?>{'page': 'abc', 'active': false, 'mode': 'fast'},
          values: const <String, String>{},
        ),
        throwsA(isA<HttpApiException>()),
      );
    });

    test('缺必填参数 / 路径占位没取值 ⇒ 抛 HttpApiException', () {
      final tool = ExtensionToolState(
        name: 'geo',
        urlTemplate: '/v1/geo/{city}',
        params: <HttpParamSpec>[HttpParamSpec(name: 'city', location: kHttpParamPath)],
      );
      final app = _app(tools: <ExtensionToolState>[tool]);
      expect(
        () => buildHttpRequestSpec(
          app: app,
          tool: tool,
          arguments: const <String, Object?>{},
          values: const <String, String>{},
        ),
        throwsA(isA<HttpApiException>()),
      );

      // 声明了 path 参数但模板里没有对应 {占位}
      final tool2 = ExtensionToolState(
        name: 'geo',
        urlTemplate: '/v1/geo',
        params: <HttpParamSpec>[HttpParamSpec(name: 'city', location: kHttpParamPath)],
      );
      expect(
        () => buildHttpRequestSpec(
          app: app,
          tool: tool2,
          arguments: const <String, Object?>{'city': 'hz'},
          values: const <String, String>{},
        ),
        throwsA(
          isA<HttpApiException>().having((e) => e.message, 'message', contains('没有对应的 {占位}')),
        ),
      );
    });

    test('POST：固定 body 模板（支持 \${VAR}）+ 模型填的 body 参数合并；GET 不接受 body 参数', () {
      final tool = ExtensionToolState(
        name: 'create',
        httpMethod: 'POST',
        urlTemplate: 'https://api.example.com/v1/items',
        bodyTemplate: '{"source":"\${SOURCE}","fixed":1}',
        params: <HttpParamSpec>[
          HttpParamSpec(name: 'title', location: kHttpParamBody),
          HttpParamSpec(name: 'count', location: kHttpParamBody, type: 'integer', required: false),
        ],
      );
      final app = _app(
        tools: <ExtensionToolState>[tool],
        slots: <EnvSlot>[
          EnvSlot(name: 'SOURCE', isSecret: false, defaultValue: 'chat'),
        ],
      );
      final resolution = resolveSlots(app: app, vault: const {}, env: const {});
      final spec = buildHttpRequestSpec(
        app: app,
        tool: tool,
        arguments: const <String, Object?>{'title': 'T', 'count': 2},
        values: resolution.values,
      );
      expect(spec.body, <String, Object?>{
        'source': 'chat',
        'fixed': 1,
        'title': 'T',
        'count': 2,
      });

      final getTool = ExtensionToolState(
        name: 'g',
        httpMethod: 'GET',
        urlTemplate: '/v1/items',
        params: <HttpParamSpec>[HttpParamSpec(name: 'title', location: kHttpParamBody)],
      );
      expect(
        () => buildHttpRequestSpec(
          app: app,
          tool: getTool,
          arguments: const <String, Object?>{'title': 'T'},
          values: const <String, String>{},
        ),
        throwsA(isA<HttpApiException>()),
      );
    });

    test('嵌套 body：object / array 原样发出（不被序列化成字符串），JSON 字符串也解析回对象', () {
      final tool = ExtensionToolState(
        name: 'generate',
        httpMethod: 'POST',
        urlTemplate: 'https://api.example.com/generate',
        params: <HttpParamSpec>[
          HttpParamSpec(name: 'model', location: kHttpParamBody),
          HttpParamSpec(name: 'input', location: kHttpParamBody, type: 'object'),
          HttpParamSpec(
            name: 'parameters',
            location: kHttpParamBody,
            type: 'object',
            required: false,
          ),
        ],
      );
      final app = _app(tools: <ExtensionToolState>[tool]);
      final nested = <String, Object?>{
        'messages': <Object?>[
          <String, Object?>{
            'role': 'user',
            'content': <Object?>[
              <String, Object?>{'text': 'a cat'},
            ],
          },
        ],
      };
      final spec = buildHttpRequestSpec(
        app: app,
        tool: tool,
        arguments: <String, Object?>{
          'model': 'wan2.7-image',
          'input': nested,
          'parameters': <String, Object?>{'size': '2K', 'n': 1},
        },
        values: const <String, String>{},
      );
      expect(spec.body, isA<Map>());
      final body = spec.body! as Map;
      expect(body['input'], isA<Map>());
      expect((body['input'] as Map)['messages'], isA<List>());
      expect((body['parameters'] as Map)['size'], '2K');
      expect((body['parameters'] as Map)['n'], 1);

      // 模型把对象写成 JSON 字符串也容忍：解析回对象再发。
      final spec2 = buildHttpRequestSpec(
        app: app,
        tool: tool,
        arguments: <String, Object?>{
          'model': 'wan2.7-image',
          'input': '{"messages":[{"role":"user"}]}',
          // 可选 object 传空串 ⇒ 按未提供处理（不往 body 里发空串）。
          'parameters': '',
        },
        values: const <String, String>{},
      );
      final body2 = spec2.body! as Map;
      expect(body2['input'], <String, Object?>{
        'messages': <Object?>[
          <String, Object?>{'role': 'user'},
        ],
      });
      expect(body2.containsKey('parameters'), isFalse);

      // 不是 JSON 对象的字符串 ⇒ 明确报错（不静默当字符串发出去）。
      expect(
        () => buildHttpRequestSpec(
          app: app,
          tool: tool,
          arguments: const <String, Object?>{'model': 'm', 'input': 'not-json'},
          values: const <String, String>{},
        ),
        throwsA(
          isA<HttpApiException>().having(
            (e) => e.message,
            'message',
            contains('需要 JSON 对象'),
          ),
        ),
      );
    });

    test('array 参数：接受数组与 JSON 数组字符串；对象/字符串不匹配时报错', () {
      final tool = ExtensionToolState(
        name: 'batch',
        httpMethod: 'POST',
        urlTemplate: 'https://api.example.com/batch',
        params: <HttpParamSpec>[
          HttpParamSpec(name: 'items', location: kHttpParamBody, type: 'array'),
        ],
      );
      final app = _app(tools: <ExtensionToolState>[tool]);
      final spec = buildHttpRequestSpec(
        app: app,
        tool: tool,
        arguments: <String, Object?>{
          'items': '[{"id":1}]',
        },
        values: const <String, String>{},
      );
      expect((spec.body! as Map)['items'], <Object?>[
        <String, Object?>{'id': 1},
      ]);
      expect(
        () => buildHttpRequestSpec(
          app: app,
          tool: tool,
          arguments: const <String, Object?>{'items': '{"id":1}'},
          values: const <String, String>{},
        ),
        throwsA(isA<HttpApiException>()),
      );
    });

    test('槽位缺值 ⇒ 抛 ExtensionVarMissing（绝不留空串）', () {
      final tool = ExtensionToolState(
        name: 'geo',
        urlTemplate: '/v1/geo?k=\${MISSING_KEY}',
      );
      final app = _app(tools: <ExtensionToolState>[tool]);
      expect(
        () => buildHttpRequestSpec(
          app: app,
          tool: tool,
          arguments: const <String, Object?>{},
          values: const <String, String>{},
        ),
        throwsA(isA<ExtensionVarMissing>()),
      );
    });

    test('Header 模板里的 \${VAR} 解析；缺值硬失败', () {
      final app = _app(
        headers: const <String, String>{'Authorization': 'Bearer \${KEY}'},
      );
      expect(
        resolveHttpHeaders(app, const <String, String>{'KEY': 'abc'}),
        <String, String>{'Authorization': 'Bearer abc'},
      );
      expect(
        () => resolveHttpHeaders(app, const <String, String>{}),
        throwsA(isA<ExtensionVarMissing>()),
      );
    });
  });

  group('响应图片结果提取', () {
    const body = '{"request_id":"x","output":{"choices":[{"message":{"role":"assistant",'
        '"content":[{"type":"image","image":"https://cdn.example.com/a.png?Expires=1&Signature=x"}]}}]},'
        '"usage":{"image_count":1}}';

    test('自动识别图片字段（DashScope 结构）；非图片 URL / 非 JSON 不命中', () {
      final auto = extractHttpImageRefs(body);
      expect(auto, hasLength(1));
      expect(auto.single.isBase64, isFalse);
      expect(auto.single.value, startsWith('https://cdn.example.com/a.png'));
      expect(extractHttpImageRefs('{"url":"https://api.example.com/items/1"}'), isEmpty);
      expect(extractHttpImageRefs('not json'), isEmpty);
    });

    test('按配置路径取值（[] 展开 / [0] 下标 / \$ 前缀）', () {
      final refs = extractHttpImageRefs(
        body,
        paths: const <String>['output.choices[].message.content[].image'],
      );
      expect(refs, hasLength(1));
      expect(refs.single.value, startsWith('https://cdn.example.com/a.png'));

      final indexed = extractHttpImageRefs(
        body,
        paths: const <String>[r'$.output.choices[0].message.content[0].image'],
      );
      expect(indexed, hasLength(1));
    });

    test('data URI 与 b64_json 识别为 base64 引用', () {
      final payload = base64Encode(List<int>.filled(48, 7));
      final fromB64 = extractHttpImageRefs(
        jsonEncode(<String, Object?>{
          'data': <Object?>[
            <String, Object?>{'b64_json': payload},
          ],
        }),
      );
      expect(fromB64, hasLength(1));
      expect(fromB64.single.isBase64, isTrue);
      expect(fromB64.single.value, payload);

      final fromUri = extractHttpImageRefs('{"image":"data:image/png;base64,$payload"}');
      expect(fromUri, hasLength(1));
      expect(fromUri.single.isBase64, isTrue);
      expect(fromUri.single.mimeType, 'image/png');
    });
  });

  group('序列化往返', () {
    test('HTTP 接口字段（method / url / params / body）进 JSON 并能读回', () {
      final tool = ExtensionToolState(
        name: 'geo',
        enabled: true,
        httpMethod: 'POST',
        urlTemplate: 'https://api.example.com/geo/{city}',
        bodyTemplate: '{"a":1}',
        params: <HttpParamSpec>[
          HttpParamSpec(
            name: 'city',
            location: kHttpParamPath,
            description: '城市',
            enumValues: const <String>['hz', 'sh'],
          ),
        ],
        imageResultPaths: const <String>['output.choices[].message.content[].image'],
      );
      final app = _app(
        headers: const <String, String>{'X-Key': '\${API_KEY}'},
        tools: <ExtensionToolState>[tool],
      );
      final restored = ExtensionApp.fromJson(app.toJson())!;
      expect(restored.url, 'https://api.example.com');
      expect(restored.headers['X-Key'], '\${API_KEY}');
      final t = restored.tools.single;
      expect(t.httpMethod, 'POST');
      expect(t.urlTemplate, 'https://api.example.com/geo/{city}');
      expect(t.bodyTemplate, '{"a":1}');
      expect(t.imageResultPaths, <String>['output.choices[].message.content[].image']);
      expect(t.params.single.location, kHttpParamPath);
      expect(t.params.single.enumValues, <String>['hz', 'sh']);
      // varRefs 要扫到接口 URL / body / header 里的引用
      expect(restored.varRefs, contains('API_KEY'));
    });

    test('MCP 工具不写 HTTP 字段（旧文件字节不变）', () {
      final tool = ExtensionToolState(name: 'maps_geo', description: 'geo');
      final json = tool.toJson();
      expect(json.containsKey('method'), isFalse);
      expect(json.containsKey('url'), isFalse);
      expect(json.containsKey('params'), isFalse);
    });
  });
}
