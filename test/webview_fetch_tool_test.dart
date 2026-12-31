import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:llm_api/llm_api.dart' as llm;
import 'package:xchat/agent/tools/builtin_tools.dart';
import 'package:xchat/agent/tools/webview_tools.dart';
import 'package:xchat/agent/workspace/workspace_builtins.dart';

const _url = 'https://example.com/article';

Map<String, Object?> _probe({
  String url = _url,
  String mode = 'text',
  String content = '文档公开正文',
  String visible = '文档公开正文',
}) => {
  'url': url,
  'title': '测试网页',
  'readyState': 'complete',
  'found': true,
  'truncated': false,
  mode: content,
  if (mode == 'html') 'visible_text': visible,
  if (mode == 'outline') 'nodes': 1,
};

llm.ToolCall _call(Map<String, Object?> args) => llm.ToolCall(
  id: 'fetch',
  name: 'webview_fetch',
  arguments: jsonEncode(args),
);

llm.ToolRegistry _registry(
  FutureOr<Object?> Function(Uri url, String js, llm.CancelToken? token) run, {
  bool Function(Uri?)? allow,
  Future<void> Function(Uri)? verify,
}) => llm.ToolRegistry(
  WebViewTools.build(
    allowNavigation: allow,
    verifyNavigation: verify,
    evaluator: (
      url,
      js, {
      required waitSelector,
      required timeout,
      allowNavigation,
      verifyNavigation,
      cancel,
    }) async {
      expect(timeout, const Duration(seconds: 40));
      expect(allowNavigation?.call(url) ?? true, isTrue);
      return run(url, js, cancel);
    },
  ).where((tool) => tool.name == 'webview_fetch'),
);

void main() {
  test('ordinary registry exposes one fetch with explicit modes and safe bounds', () {
    final tools = BuiltinTools.build(
      sandbox: '',
      enabled: const ['webview_fetch'],
    );
    expect(tools.map((t) => t.name), ['webview_fetch']);
    final props = tools.single.parameters['properties'] as Map;
    expect((props['mode'] as Map)['enum'], ['text', 'html', 'outline']);
    expect((props['max_chars'] as Map)['maximum'], WebViewTools.maxFetchChars);
    expect(tools.single.description, contains('默认 mode=text'));
  });

  test('real handler defaults to text and normalizes native JSON encodings', () async {
    final source = _probe();
    for (final raw in [source, jsonEncode(source), jsonEncode(jsonEncode(source))]) {
      final registry = _registry((url, js, token) {
        expect(url.toString(), _url);
        expect(js, contains('innerText'));
        expect(js, isNot(contains('textContent')));
        expect(js, contains('document.readyState'));
        return raw;
      });
      final result = await registry.invoke(_call({'url': _url}));
      expect(result.isError, isFalse);
      final data = jsonDecode(result.content) as Map;
      expect(data['mode'], 'text');
      expect(data['requested_url'], _url);
      expect(data['url'], _url);
      expect(data['title'], '测试网页');
      expect(data['text'], '文档公开正文');
      expect(data['body_evidence'], isTrue);
      expect(WorkspaceBuiltins.successful('webview_fetch', result.content), isTrue);
    }
  });

  test('escaped long body is truncated before encoding, preserving a valid receipt', () async {
    final source = _probe(content: List.filled(10000, '"\\\n').join());
    final registry = _registry((_, _, _) => source);
    final result = await registry.invoke(_call({'url': _url, 'max_chars': 20000}));
    expect(result.isError, isFalse);
    expect(result.content.length, lessThan(24000));
    final data = jsonDecode(result.content) as Map;
    expect(data['truncated'], isTrue);
    expect((data['text'] as String).length, lessThanOrEqualTo(20000));
    expect(WorkspaceBuiltins.successful('webview_fetch', result.content), isTrue);
  });

  test('strict invalid parameters fail before native evaluator', () async {
    var hit = 0;
    final registry = _registry((_, _, _) {
      hit++;
      return _probe();
    });
    for (final args in [
      {'url': 'file:///tmp/local'},
      {'url': 'javascript:alert(1)'},
      {'url': 'https://example.com:bad/'},
      {'url': 'https://user:pass@example.com/article'},
      {'url': _url, 'mode': 'wrong'},
      {'url': _url, 'mode': 1},
      {'url': _url, 'mode': 'outline', 'selector': '#article'},
      {'url': _url, 'max_chars': 0},
      {'url': _url, 'max_chars': 20001},
      {'url': _url, 'max_chars': 1.5},
      {'url': _url, 'selector': 1},
      {'url': _url, 'wait_selector': List.filled(1025, 'x').join()},
      {'url': _url, 'unexpected': true},
    ]) {
      expect((await registry.invoke(_call(args))).isError, isTrue, reason: '$args');
    }
    expect(hit, 0);
  });

  test('ordinary local HTTP remains available; workspace URL scope is verified', () async {
    const local = 'http://127.0.0.1:8080/fixture';
    final ordinary = _registry((_, _, _) => _probe(url: local));
    expect((await ordinary.invoke(_call({'url': local}))).isError, isFalse);

    final checked = <Uri>[];
    var calls = 0;
    final scoped = _registry(
      (uri, _, _) {
        calls++;
        return _probe(url: 'https://example.org/final');
      },
      allow: WorkspaceBuiltins.publicUri,
      verify: (uri) async { checked.add(uri); },
    );
    expect((await scoped.invoke(_call({'url': local}))).isError, isTrue);
    expect(calls, 0);
    final result = await scoped.invoke(_call({'url': _url}));
    expect(result.isError, isFalse);
    expect(checked.map((u) => u.toString()), [_url, 'https://example.org/final']);
    expect((jsonDecode(result.content) as Map)['url'], 'https://example.org/final');

    final rejected = _registry(
      (_, _, _) => _probe(url: local),
      allow: WorkspaceBuiltins.publicUri,
    );
    expect((await rejected.invoke(_call({'url': _url}))).isError, isTrue);
  });

  test('ready/found/visible body and outline semantics distinguish real evidence', () async {
    for (final source in [
      _probe()..['found'] = false,
      _probe()..['readyState'] = 'loading',
      _probe(content: '  '),
      _probe()..remove('url'),
      _probe()..remove('title'),
      {'text': 'unverified'},
    ]) {
      final result = await _registry((_, _, _) => source)
          .invoke(_call({'url': _url}));
      expect(result.isError, isTrue);
      expect(WorkspaceBuiltins.successful('webview_fetch', result.content), isFalse);
    }
    final outline = await _registry((_, _, _) =>
        _probe(mode: 'outline', content: 'body\n  article'))
        .invoke(_call({'url': _url, 'mode': 'outline'}));
    expect(outline.isError, isFalse);
    expect((jsonDecode(outline.content) as Map)['body_evidence'], isFalse);
    expect(WorkspaceBuiltins.successful('webview_fetch', outline.content), isFalse);

    final emptyHtml = await _registry((_, _, _) =>
        _probe(mode: 'html', content: '<body></body>', visible: ''))
        .invoke(_call({'url': _url, 'mode': 'html'}));
    expect(emptyHtml.isError, isFalse);
    expect(WorkspaceBuiltins.successful('webview_fetch', emptyHtml.content), isFalse);

    final html = await _registry((_, _, _) =>
        _probe(mode: 'html', content: '<article>正文</article>'))
        .invoke(_call({'url': _url, 'mode': 'html'}));
    expect(html.isError, isFalse);
    expect(WorkspaceBuiltins.successful('webview_fetch', html.content), isTrue);
  });

  test('per-call registry timeout signals queued native work without cancelling turn', () async {
    final entered = Completer<llm.CancelToken>();
    var executed = false;
    final registry = _registry((_, _, token) async {
      entered.complete(token!);
      await token.whenCancelled;
      token.throwIfCancelled();
      executed = true;
      return _probe();
    })..timeout = const Duration(milliseconds: 30);
    final parent = llm.CancelToken();
    final resultFuture = registry.invoke(_call({'url': _url}), cancel: parent);
    final child = await entered.future.timeout(const Duration(seconds: 2));
    final result = await resultFuture;
    expect(result.isError, isTrue);
    expect(result.content, contains('timed out'));
    await child.whenCancelled.timeout(const Duration(seconds: 2));
    expect(parent.isCancelled, isFalse);
    expect(executed, isFalse);
  });

  test('parent cancellation reaches native evaluator and aborts the tool', () async {
    final entered = Completer<llm.CancelToken>();
    final registry = _registry((_, _, token) async {
      entered.complete(token!);
      await token.whenCancelled;
      token.throwIfCancelled();
      return _probe();
    });
    final parent = llm.CancelToken();
    final result = registry.invoke(_call({'url': _url}), cancel: parent);
    final child = await entered.future.timeout(const Duration(seconds: 2));
    final caught = expectLater(result, throwsA(isA<llm.RequestCancelledException>()));
    parent.cancel('fixture stop');
    await caught;
    await child.whenCancelled.timeout(const Duration(seconds: 2));
    expect(child.isCancelled, isTrue);
  });
}
