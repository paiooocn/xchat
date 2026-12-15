import 'package:flutter_test/flutter_test.dart';
import 'package:xchat/models/extension_app.dart';

void main() {
  group('slug 与工具名', () {
    test('slug 只留小写字母数字下划线并有长度上限', () {
      expect(sanitizeExtensionSlug('  AMap Maps!  '), 'amap_maps');
      expect(sanitizeExtensionSlug('__weird--name__'), 'weird_name');
      expect(sanitizeExtensionSlug('').isEmpty, isTrue);
      expect(sanitizeExtensionSlug('a' * 60).length, kExtSlugMaxChars);
    });

    test('模型侧名字 = slug__tool，非法字符被替换', () {
      expect(extensionToolModelName('amap', 'maps.geo'), 'amap__maps_geo');
      expect(extensionToolModelName('amap', 'maps geo/ok'), 'amap__maps_geo_ok');
    });

    test('清洗稳定且长度不越界（历史 toolName 必须能对上）', () {
      final long = extensionToolModelName('amap', 'x' * 200);
      expect(long.length, lessThanOrEqualTo(kExtToolNameMaxChars));
      // 同输入同输出（两次调用、两个内容不同的长名字）
      expect(extensionToolModelName('amap', 'x' * 200), long);
      expect(extensionToolModelName('amap', 'y' * 200), isNot(long));
      expect(RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(long), isTrue);
    });
  });

  group('变量引用与解析', () {
    test('扫描 \${VAR} 引用（去重、忽略非法形状）', () {
      expect(scanVarRefs(r'npx -y \${PKG} --k \${KEY} \${KEY} ${bad-name} \${1A}'.split(' ')),
          <String>['PKG', 'KEY']);
    });

    ExtensionApp app() => ExtensionApp(
          id: 'e1',
          slug: 'amap',
          name: '高德',
          executable: 'npx',
          args: const <String>['-y', 'srv', '-k', r'${AMAP_MAPS_API_KEY}'],
          slots: <EnvSlot>[
            EnvSlot(name: 'AMAP_MAPS_API_KEY', label: 'Web 服务 Key'),
            EnvSlot(name: 'AMAP_BASE_URL', isSecret: false, required: false, defaultValue: 'https://x'),
          ],
        );

    test('解析顺序：系统环境变量 → 保管库 → 默认值', () {
      final r = resolveSlots(
        app: app(),
        vault: const <String, String>{'AMAP_MAPS_API_KEY': 'from-vault'},
        env: const <String, String>{'AMAP_MAPS_API_KEY': 'from-env'},
      );
      expect(r.values['AMAP_MAPS_API_KEY'], 'from-env');
      expect(r.sources['AMAP_MAPS_API_KEY'], kExtSourceSystemEnv);
      expect(r.values['AMAP_BASE_URL'], 'https://x');
      expect(r.sources['AMAP_BASE_URL'], kExtSourceDefault);
      expect(r.isUsable, isTrue);
    });

    test('保管库覆盖默认值；环境变量覆盖保管库', () {
      final r = resolveSlots(
        app: app(),
        vault: const <String, String>{'AMAP_BASE_URL': 'https://vault'},
        env: const <String, String>{},
      );
      expect(r.values['AMAP_BASE_URL'], 'https://vault');
      expect(r.sources['AMAP_BASE_URL'], kExtSourceVault);
    });

    test('必需项没值 ⇒ missing；空白值也算没值（I7）', () {
      final r = resolveSlots(app: app(), vault: const <String, String>{'AMAP_MAPS_API_KEY': '   '}, env: const {});
      expect(r.missing, <String>['AMAP_MAPS_API_KEY']);
      expect(r.isUsable, isFalse);
    });

    test('配置里引用但没登记的变量按必需处理', () {
      final draft = app().copyWith(args: const <String>[r'--token=${OTHER_VAR}']);
      final r = resolveSlots(app: draft, vault: const {}, env: const {});
      expect(r.missing, contains('OTHER_VAR'));
    });

    test('密钥槽位即使在文件里写了默认值也不采信', () {
      final slot = EnvSlot.fromJson({'name': 'K', 'secret': true, 'default': 'leaked'});
      expect(slot, isNotNull);
      expect(slot!.effectiveDefault, isEmpty);
    });

    test('applyVarTemplate 缺值直接抛（绝不留空串）', () {
      expect(applyVarTemplate(r'--k=${K}', const {'K': 'v'}), '--k=v');
      expect(() => applyVarTemplate(r'--k=${K}', const {'K': '  '}),
          throwsA(isA<ExtensionVarMissing>()));
      expect(missingRefs(r'--k=${K}', const {'K': '  '}), <String>['K']);
    });

    test('非法变量名的槽位按未解析处理，不参与注入', () {
      final broken = app().copyWith(slots: [EnvSlot(name: 'bad name')]);
      final r = resolveSlots(app: broken, vault: const {'bad name': 'x'}, env: const {});
      expect(r.missing, contains('bad name'));
      expect(r.values.containsKey('bad name'), isFalse);
    });
  });

  group('鉴权字段（I2）', () {
    test('词元匹配，不误伤 monkey / keyboard', () {
      expect(isSecretLikeField('api_key'), isTrue);
      expect(isSecretLikeField('apiKey'), isTrue);
      expect(isSecretLikeField('Authorization'), isTrue);
      expect(isSecretLikeField('access_token'), isTrue);
      expect(isSecretLikeField('monkey'), isFalse);
      expect(isSecretLikeField('keyboard'), isFalse);
      expect(isSecretLikeField('city'), isFalse);
    });

    test('schema 里剔除 properties 与 required 两处', () {
      final result = stripSecretFields(<String, Object?>{
        'type': 'object',
        'properties': <String, Object?>{
          'address': const <String, Object?>{'type': 'string'},
          'api_key': const <String, Object?>{'type': 'string'},
        },
        'required': <Object?>['address', 'api_key'],
      });
      expect(result.removed, <String>['api_key']);
      expect(result.schema['properties'], isNot(contains('api_key')));
      expect(result.schema['required'], <String>['address']);
    });

    test('模型硬塞的鉴权参数被丢弃', () {
      expect(
        dropSecretArguments(<String, Object?>{'city': 'hz', 'token': 'steal'}),
        <String, Object?>{'city': 'hz'},
      );
    });
  });

  group('脱敏与掩码（I3/I4）', () {
    test('按长度先长后短替换，短值不动', () {
      final out = redactSecrets('key=abcdefgh1234 other=xyz', const {
        'LONG': 'abcdefgh1234',
        'SHORT': 'xyz',
      });
      expect(out, 'key=‹已脱敏:LONG› other=xyz');
    });

    test('长值包含短值时不留残渣', () {
      final out = redactSecrets('aa1234567890', const {
        'A': 'aa1234567890',
        'B': '12345',
      });
      expect(out, '‹已脱敏:A›');
    });

    test('掩码不暴露中间内容', () {
      expect(maskSecret('abcdefghijklmnop'), '••••••••mnop');
      expect(maskSecret(''), '——');
    });

    test('说明文本只在真的含已知密钥时报警', () {
      expect(descriptionMentionsSecret('bad key abcdefghijklmnop', const {'K': 'abcdefghijklmnop'}), isTrue);
      expect(descriptionMentionsSecret('正常说明', const {'K': 'abcdefghijklmnop'}), isFalse);
    });
  });

  group('发给模型的说明（弹窗与注册共用同一份）', () {
    test('HTTP 接口：HTTP METHOD + URL 模板 + 固定 body + 说明 + 使用说明 + 鉴权声明', () {
      final app = ExtensionApp(
        id: 'h',
        slug: 'demo',
        name: '演示 API',
        guide: '先查列表 → 再上传',
        kind: ExtensionKind.httpApi,
        url: 'https://api.example.com',
        tools: <ExtensionToolState>[
          ExtensionToolState(
            name: 'upload',
            description: '上传问卷',
            httpMethod: 'POST',
            urlTemplate: '/v1/import/{slug}',
            bodyTemplate: '{"fixed":1}',
          ),
        ],
      );
      final text = extensionToolModelDescription(app, app.tools.single);
      expect(text, contains('HTTP POST /v1/import/{slug}'));
      expect(text, contains('固定 body 模板（宿主自动合并，可被同名参数覆盖）：{"fixed":1}'));
      expect(text, contains('上传问卷'));
      expect(text, contains('使用说明：先查列表 → 再上传'));
      expect(text, contains('鉴权由宿主注入'));
      expect(text, contains('演示 API'));

      final noGuide =
          extensionToolModelDescription(app, app.tools.single, includeGuide: false);
      expect(noGuide, isNot(contains('使用说明')));
      expect(noGuide, contains('HTTP POST /v1/import/{slug}'));
    });

    test('MCP 工具没有 HTTP 行；过长的 guide 截断到上限', () {
      final app = ExtensionApp(
        id: 'm',
        slug: 'amap',
        name: '高德',
        guide: 'x' * (kExtGuideMaxChars + 50),
        executable: 'npx',
        tools: <ExtensionToolState>[ExtensionToolState(name: 'geo', description: '地址转经纬度')],
      );
      final text = extensionToolModelDescription(app, app.tools.single);
      expect(text.startsWith('地址转经纬度'), isTrue);
      expect(text, isNot(contains('HTTP ')));
      expect(text.contains('x' * (kExtGuideMaxChars + 1)), isFalse);
      expect(text, contains('…'));
    });
  });

  group('定义与导出（I5）', () {
    test('JSON 往返保住字段，且导出不含任何值', () {
      final app = ExtensionApp(
        id: 'e1',
        slug: 'amap',
        name: '高德',
        executable: 'npx',
        args: const <String>['-y', r'${PKG}'],
        env: const <String, String>{'AMAP_MAPS_API_KEY': r'${AMAP_MAPS_API_KEY}'},
        slots: <EnvSlot>[EnvSlot(name: 'AMAP_MAPS_API_KEY')],
        tools: <ExtensionToolState>[
          ExtensionToolState(name: 'maps_geo', description: 'geo', enabled: true, custom: true),
        ],
      );
      final restored = ExtensionApp.fromJson(app.toJson())!;
      expect(restored.slug, 'amap');
      expect(restored.args, <String>['-y', r'${PKG}']);
      expect(restored.slots.single.isSecret, isTrue);
      expect(restored.tools.single.name, 'maps_geo');
      expect(restored.tools.single.custom, isTrue);
      expect(restored.offeredModelToolNames, <String>['amap__maps_geo']);

      final payload = extensionExportPayload(<ExtensionApp>[app]).toString();
      expect(payload.contains('sk-'), isFalse);
      expect(payload.contains(r'${AMAP_MAPS_API_KEY}'), isTrue);
    });

    test('坏数据不崩：缺 id / 类型未知都安全降级', () {
      expect(ExtensionApp.fromJson({'name': 'x'}), isNull);
      expect(ExtensionApp.fromJson({'id': 'a', 'kind': 'wat'}).runtimeType.toString(), isNotEmpty);
      expect(ExtensionKind.parse('wat'), ExtensionKind.mcpStdio);
      expect(ExtensionKind.mcpStdio.needsSubprocess, isTrue);
      expect(ExtensionKind.mcpRemote.isImplemented, isTrue);
      expect(ExtensionKind.httpApi.isHttpApi, isTrue);
    });
  });
}
