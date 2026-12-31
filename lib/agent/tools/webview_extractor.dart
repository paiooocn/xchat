import 'dart:async';
import 'dart:convert';

import 'package:llm_api/llm_api.dart' show CancelToken;
import 'package:webview_all/webview_all.dart';

import 'bing_search.dart';
import 'browser_session.dart';
import 'search_filter.dart';

/// Thrown when the page came back as a captcha / bot-challenge wall.
class WebViewBlockedException implements Exception {
  WebViewBlockedException(this.url);

  final String url;

  @override
  String toString() => 'WebView 返回验证码/反爬页面：$url';
}

/// Outcome of [WebViewExtractor.evaluatePaged]: the merged (cross-page
/// de-duplicated) result list plus how the paging actually went, so callers can
/// tell the user *why* a "30 results / 3 pages" request only produced 10.
class PagedExtraction {
  PagedExtraction({
    required this.items,
    required this.pagesFetched,
    required this.pagesRequested,
    required this.nextSelector,
    this.trace = const <String>[],
    this.stalledReason = '',
  });

  /// Results from every page, merged in rank order, duplicates removed.
  final List<Map<String, Object?>> items;

  /// SERP pages actually parsed (1 = the first page only).
  final int pagesFetched;

  /// The page budget the caller asked for.
  final int pagesRequested;

  /// The resolved "next page" selector (empty ⇒ paging was impossible).
  final String nextSelector;

  /// Per-page trace (`第 2 页：via click`, `第 2 页：解析 10 条，新增 10`), for
  /// offline analysis of a paging run.
  final List<String> trace;

  /// Why paging stopped before [pagesRequested] (empty ⇒ it reached the budget).
  final String stalledReason;

  /// A one-line explanation when fewer pages than requested were parsed, else
  /// `null` (nothing worth reporting).
  String? get note {
    if (pagesRequested <= 1) return null;
    if (nextSelector.trim().isEmpty) {
      return '未找到「下一页」选择器，只解析了第 1 页（请配置 next_selector 或挂载解析脚本）';
    }
    if (stalledReason.isNotEmpty) {
      return '翻页提前结束：请求 $pagesRequested 页，实际解析 $pagesFetched 页'
          ' —— $stalledReason';
    }
    if (pagesFetched < pagesRequested) {
      return '翻页提前结束：请求 $pagesRequested 页，实际解析 $pagesFetched 页'
          '（没有下一页链接，或该页没有新增结果）';
    }
    return null;
  }
}

/// Drives a hidden (offscreen) WebView to load a URL, let its JavaScript run,
/// then evaluate an extraction script in the page context.
///
/// A process-wide singleton: an offscreen session owns a native WebView and a
/// browser engine (heavy), so it is created lazily, reused, and every
/// evaluation is serialized behind a single-flight lock.
///
/// Platform support comes from `webview_all` (Android / iOS / macOS / Windows /
/// Linux via WebKitGTK). On unsupported platforms [available] turns `false` and
/// [evaluate] throws, so callers can fall back to the HTTP/headless tiers.
class WebViewExtractor {
  WebViewExtractor._();

  static final WebViewExtractor _shared = WebViewExtractor._();

  static WebViewExtractor get shared => _shared;

  static const _ua =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36';

  /// Sent with every navigation: a real domestic Chrome user's requests carry
  /// a Chinese Accept-Language, and SERPs (Bing) do query understanding with it.
  static const _requestHeaders = <String, String>{
    'Accept-Language': 'zh-CN,zh;q=0.9',
  };

  /// How long to wait, per trigger, for a page change to become observable.
  static const _pageChangeTimeout = Duration(seconds: 10);

  /// Paging triggers, tried in this order (a winning one is tried first next
  /// time). Clicking is first on purpose: engines like Bing build the paged URL
  /// in their own pager JS — a raw `href` fetched as a fresh navigation gets
  /// answered with page 1 again.
  static const _strategies = <String>['click', 'assign', 'loadRequest'];

  /// How many trigger rounds one "next page" attempt may take.
  ///
  /// A SERP can need more than one round: the *first* paged navigation of a
  /// session is answered with page 1 again (Bing does this for 45 s and longer,
  /// so it is not a matter of waiting), yet that hop rewrites the pager `href`
  /// (Bing appends a fresh `FPIG`), and triggering *that* link does advance.
  /// Measured in WebKitGTK: click #1 → still page 1, click #2 → page 2
  /// (`sb_pagS=2`, different first result). Hence: repeat, don't wait.
  static const _advanceRounds = 3;

  OffscreenWebViewSession? _session;
  bool _unavailable = false;
  String _reason = '';
  Future<void> _lock = Future<void>.value();
  bool Function(Uri?)? _searchNavigation;

  /// Hosts whose session was already warmed up this run (see [_primeSession]).
  final Set<String> _primed = <String>{};

  /// Whether an offscreen WebView can be created on this platform.
  bool get available => !_unavailable;

  String get unavailableReason => _reason;

  /// Loads [url] in a fresh owned offscreen WebView, waits for the current
  /// document to finish, then executes [js]. The time budget begins at the
  /// call (including the serial queue and selector wait), not at page finish.
  /// Search pagination uses its separate persistent session; reading a page
  /// cannot reuse its DOM or login/cookie state on isolated-session platforms.
  Future<Object?> evaluate(
    Uri url,
    String js, {
    String waitSelector = '',
    Duration timeout = const Duration(seconds: 30),
    bool Function(Uri?)? allowNavigation,
    Future<void> Function(Uri)? verifyNavigation,
    CancelToken? cancel,
  }) {
    final budget = _FetchBudget(timeout, cancel);
    return budget.wait(
      () => _serial(() async {
        budget.check(); // Expired/cancelled queue items must never navigate.
        return _evaluate(
          url,
          js,
          waitSelector: waitSelector,
          budget: budget,
          allowNavigation: allowNavigation,
          verifyNavigation: verifyNavigation,
        );
      }),
    );
  }

  static bool _httpUri(Uri? uri) =>
      uri != null &&
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      uri.host.isNotEmpty &&
      uri.userInfo.isEmpty;

  static Uri? _pageUri(String? value) {
    final uri = value == null ? null : Uri.tryParse(value);
    return _httpUri(uri) ? uri!.removeFragment() : null;
  }

  Future<Object?> _evaluate(
    Uri url,
    String js, {
    required String waitSelector,
    required _FetchBudget budget,
    bool Function(Uri?)? allowNavigation,
    Future<void> Function(Uri)? verifyNavigation,
  }) async {
    bool permitted(Uri? uri) =>
        _httpUri(uri) && (allowNavigation?.call(uri) ?? true);
    Future<void> authorize(Uri? uri) async {
      budget.check();
      if (!permitted(uri)) {
        throw StateError('网页导航超出允许的 HTTP(S) 范围');
      }
      if (verifyNavigation != null) {
        await budget.wait(() => verifyNavigation(uri!));
      }
    }

    await authorize(url);
    final platform = WebViewPlatform.instance;
    if (platform == null || !platform.supportsOffscreenWebViews) {
      throw UnsupportedError('当前平台不支持离屏 WebView');
    }
    final capabilities = await budget.wait(platform.getSessionCapabilities);
    final WebViewSessionMode mode;
    if (capabilities.supports(WebViewSessionMode.isolatedIncognito)) {
      mode = WebViewSessionMode.isolatedIncognito;
    } else if (capabilities.supports(WebViewSessionMode.incognito) &&
        capabilities.incognitoSupport == WebViewIncognitoSupport.nativeStore) {
      mode = WebViewSessionMode.incognito;
    } else if (verifyNavigation != null) {
      // A scoped background task must not silently use a user's cookie store.
      throw UnsupportedError('当前平台无法创建独立的后台网页会话');
    } else {
      mode = WebViewSessionMode.shared;
    }

    final creating = OffscreenWebViewSession.fromPlatformCreationParams(
      PlatformWebViewControllerCreationParams(sessionMode: mode),
      onPermissionRequest: (request) {
        unawaited(request.deny().catchError((Object _) {}));
      },
    );
    final OffscreenWebViewSession session;
    try {
      session = await budget.wait(() => creating);
    } catch (_) {
      // If creation finishes after cancellation, release that late view too.
      unawaited(creating.then<void>(_closeFetch, onError: (Object _) {}));
      rethrow;
    }

    final controller = session.controller;
    final loaded = Completer<void>();
    var requested = false;
    var closed = false;
    var generation = 0;
    Uri? startedUrl;
    Uri? finishedUrl;
    String? failure;
    final httpErrors = <(Uri?, int)>[];

    void fail(String message, {bool afterNativeDecision = false}) {
      if (closed) return;
      failure ??= message;
      // Complete normally, then check the latched error. Native load-failed
      // may also emit FINISHED, which must not erase a failure.
      void wake() {
        if (!loaded.isCompleted) loaded.complete();
      }

      // Return the deny decision to the native policy handler before teardown.
      if (afterNativeDecision) {
        Timer.run(wake);
      } else {
        wake();
      }
    }

    void check() {
      budget.check();
      if (failure != null) throw StateError(failure!);
    }

    void checkHttp(Uri uri) {
      for (final (failedUrl, status) in httpErrors) {
        if (failedUrl == null || failedUrl == uri.removeFragment()) {
          throw StateError('网页主文档 HTTP $status');
        }
      }
    }

    try {
      await budget.wait(
        () => controller.setJavaScriptMode(JavaScriptMode.unrestricted),
      );
      await budget.wait(
        () => controller.setDownloadDelegate(
          WebViewDownloadDelegate(
            onDownloadRequest: (_) {
              if (requested) {
                fail('网页响应要求下载文件，网页读取工具不会保存文件', afterNativeDecision: true);
              }
              return const WebViewDownloadDecision.cancel();
            },
          ),
        ),
      );
      await budget.wait(
        () => controller.setNavigationDelegate(
          NavigationDelegate(
            onNavigationRequest: (request) async {
              if (closed) return NavigationDecision.prevent;
              try {
                await authorize(Uri.tryParse(request.url));
                if (closed || failure != null) {
                  return NavigationDecision.prevent;
                }
                return NavigationDecision.navigate;
              } catch (_) {
                if (requested) {
                  fail('网页导航或重定向超出允许范围、验证失败或已取消', afterNativeDecision: true);
                }
                return NavigationDecision.prevent;
              }
            },
            onPageStarted: (value) {
              if (closed || !requested) return;
              final uri = _pageUri(value);
              if (!permitted(uri)) {
                fail('网页开始加载了未授权的地址');
                return;
              }
              generation++;
              startedUrl = uri;
              finishedUrl = null;
            },
            onPageFinished: (value) {
              if (closed || !requested || startedUrl == null) return;
              final uri = _pageUri(value);
              if (!permitted(uri)) {
                fail('网页结束于未授权的地址');
                return;
              }
              finishedUrl = uri;
              if (!loaded.isCompleted) loaded.complete();
            },
            onWebResourceError: (error) {
              if (closed || !requested || error.isForMainFrame == false) return;
              final uri = _pageUri(error.url);
              if (error.isForMainFrame == true ||
                  uri == null ||
                  uri == startedUrl ||
                  uri == finishedUrl ||
                  uri == url.removeFragment()) {
                fail('网页加载失败（${error.errorCode}）：${error.description}');
              }
            },
            onHttpError: (error) {
              if (closed || !requested) return;
              final response = error.response;
              if (response == null || response.statusCode < 400) return;
              httpErrors.add((
                (response.uri ?? error.request?.uri)?.removeFragment(),
                response.statusCode,
              ));
            },
            onHttpAuthRequest: (request) {
              request.onCancel();
              if (requested) fail('网页需要 HTTP 身份验证，未提交任何凭据');
            },
            onSslAuthError: (request) {
              unawaited(request.cancel().catchError((Object _) {}));
              if (requested) fail('网页 TLS 证书验证失败');
            },
          ),
        ),
      );

      // No fingerprint spoofing, challenge solving, or HTTP fallback. A normal
      // real WebView should render the document using its native user agent.
      requested = true;
      await budget.wait(
        () => controller.loadRequest(url, headers: _requestHeaders),
      );
      await budget.wait(() => loaded.future);
      check();
      final completed = finishedUrl;
      if (completed == null || generation == 0) {
        throw StateError('未收到本次网页成功加载事件');
      }
      checkHttp(completed);
      final completedGeneration = generation;

      Future<Uri> document() async {
        check();
        if (generation != completedGeneration || finishedUrl == null) {
          throw StateError('网页在读取期间再次导航，请重试最终地址');
        }
        final raw = await budget.wait(
          () => controller.runJavaScriptReturningResult(
            'JSON.stringify({url:location.href, ready:document.readyState, body:!!document.body})',
          ),
        );
        final data = decodeObject(raw);
        final actual = _pageUri(data?['url'] as String?);
        if (actual == null ||
            data?['body'] != true ||
            !{'interactive', 'complete'}.contains(data?['ready'])) {
          throw StateError('当前文档尚未成功渲染');
        }
        // A SPA can change its path through history, but a different origin
        // requires a successful new main-frame load, not a stale event.
        if (actual.origin != completed.origin) {
          throw StateError('网页实际文档与完成加载事件不一致');
        }
        await authorize(actual);
        checkHttp(actual);
        check();
        if (generation != completedGeneration) {
          throw StateError('网页在读取期间再次导航');
        }
        return actual;
      }

      final first = await document();
      Future<void> ensureNotBlocked() async {
        final raw = await budget.wait(
          () => controller.runJavaScriptReturningResult('''
(function () {
  var wall = document.querySelector('#b_captcha,.sb_captcha,#challenge-form,form.challenge-form,.anomaly-modal');
  return JSON.stringify({wall:!!wall,text:document.body.innerText.slice(0,1600)});
})()'''),
        );
        final data = decodeObject(raw);
        if (data == null) throw StateError('无法检查网页渲染状态');
        if (data['wall'] == true ||
            BrowserSession.looksBlocked('${data['text'] ?? ''}')) {
          throw WebViewBlockedException(first.toString());
        }
      }

      await ensureNotBlocked();
      final selector = waitSelector.trim();
      if (selector.isNotEmpty) {
        final probe =
            '''
(function () {
  try { return document.querySelector(${jsonEncode(selector)}) ? "yes" : "no"; }
  catch (_) { return "invalid"; }
})()''';
        while (true) {
          check();
          if (generation != completedGeneration) {
            throw StateError('等待元素时网页再次导航');
          }
          final raw = await budget.wait(
            () => controller.runJavaScriptReturningResult(probe),
          );
          if ('$raw'.contains('invalid')) throw StateError('无效的 CSS 选择器');
          if (probeFound(raw)) break;
          await ensureNotBlocked();
          try {
            await budget.wait(
              () => Future<void>.delayed(const Duration(milliseconds: 250)),
            );
          } on TimeoutException {
            throw TimeoutException('等待网页选择器超时：$selector');
          }
        }
      }
      await ensureNotBlocked();
      final before = await document();
      final result = await budget.wait(
        () => controller.runJavaScriptReturningResult(js),
      );
      final after = await document();
      if (before != after) {
        throw StateError('网页地址在提取期间改变，请重试');
      }
      check();
      return result;
    } finally {
      closed = true;
      await _closeFetch(session);
    }
  }

  static Future<void> _closeFetch(OffscreenWebViewSession session) async {
    try {
      await session.close().timeout(const Duration(seconds: 3));
    } catch (_) {
      // The owned controller is never reused, even if native cleanup fails.
    }
  }

  /// A JS platform may return an object, JSON string, or an encoded string
  /// containing JSON. Other shapes are not successful page metadata.
  static Map<String, dynamic>? decodeObject(Object? raw) {
    Object? value = raw;
    for (var i = 0; i < 2 && value is String; i++) {
      try {
        value = jsonDecode(value);
      } catch (_) {
        return null;
      }
    }
    return value is Map ? Map<String, dynamic>.from(value) : null;
  }

  /// Loads [url] and returns the rendered `outerHTML` of the document.
  ///
  /// Used to dump a page to disk for offline inspection when extraction fails.
  /// Use the same navigation as [evaluatePaged] for Bing diagnostics.
  Future<String> captureHtml(
    Uri url, {
    String waitSelector = '',
    Duration timeout = const Duration(seconds: 30),
  }) => _serial(
    () => _captureHtml(url, waitSelector: waitSelector, timeout: timeout),
  );

  Future<String> _captureHtml(
    Uri url, {
    required String waitSelector,
    required Duration timeout,
  }) async {
    final session = await _ensure();
    final controller = session.controller;
    await controller.setJavaScriptMode(JavaScriptMode.unrestricted);
    if (BingSearch.useForm(url)) {
      await _openBing(controller, url, timeout);
    } else {
      await _applyUserAgent(controller);
      await _loadAndWait(controller, url, timeout);
      await _patchFingerprint(controller);
    }
    if (waitSelector.trim().isNotEmpty) {
      await _waitFor(controller, waitSelector.trim(), timeout);
    }
    try {
      return '${await controller.runJavaScriptReturningResult('document.documentElement.outerHTML')}';
    } catch (_) {
      return '';
    }
  }

  /// Loads [url], then advances to the next SERP page ([nextSelector]) up to
  /// [maxPages] times, merging every page into **one** de-duplicated list.
  ///
  /// Advancing is *verified*, not assumed. For each next page the triggers
  /// [_strategies] are tried in order — (1) a full mouse-event sequence on the
  /// "next" control, so the site's own pager JS runs and builds the real paged
  /// URL; (2) `location.assign(nextHref)` inside the page; (3) a plain
  /// `loadRequest(nextHref)` — and after every trigger the extraction script
  /// must return a *different* result set before the page counts as fetched.
  ///
  /// This matters because SERP pagination is context-sensitive: Bing's pager
  /// `href` (`…&first=11&FORM=PORE`) fetched as a fresh navigation is answered
  /// with page 1 again, and a stale DOM still satisfies the ready selector — so
  /// "the selector matched" is no evidence that the page advanced. A page that
  /// stayed identical stops paging and is reported via [PagedExtraction.note]
  /// instead of silently shortening the result list.
  ///
  /// [verifyBingPages] retries a mismatched first page once with the same
  /// query. The manual raw view leaves this off to show the original response.
  Future<PagedExtraction> evaluatePaged(
    Uri url,
    String js, {
    String readySelector = '',
    String nextSelector = '',
    int maxPages = 1,
    bool verifyBingPages = false,
    Duration timeout = const Duration(seconds: 30),
    bool Function(Uri?)? allowNavigation,
  }) => _serial(() async {
    _searchNavigation = allowNavigation;
    try {
    return await _evaluatePaged(
      url,
      js,
      readySelector: readySelector,
      nextSelector: nextSelector,
      maxPages: maxPages,
      verifyBingPages: verifyBingPages,
      timeout: timeout,
    );
    } finally {
      _searchNavigation = null;
    }
  });

  Future<PagedExtraction> _evaluatePaged(
    Uri url,
    String js, {
    required String readySelector,
    required String nextSelector,
    required int maxPages,
    required bool verifyBingPages,
    required Duration timeout,
  }) async {
    final session = await _ensure();
    final controller = session.controller;
    await controller.setJavaScriptMode(JavaScriptMode.unrestricted);
    final bingQuery = BingSearch.useForm(url) ? url.queryParameters['q'] : null;

    final pages = maxPages < 1 ? 1 : maxPages;
    final all = <Map<String, Object?>>[];
    final seen = <String>{};
    final trace = <String>[];
    var fetched = 0;
    var stalled = '';
    var strategy = '';

    if (bingQuery != null) {
      trace.add(await _openBing(controller, url, timeout));
    } else {
      await _applyUserAgent(controller);
      await _primeSession(controller, url);
      await _loadAndWait(controller, url, timeout);
      await _patchFingerprint(controller);
    }
    if (await _looksBlocked(controller)) {
      throw WebViewBlockedException(url.toString());
    }

    var retried = false;
    while (fetched < pages) {
      final page = fetched;
      if (page > 0) {
        final advanced = await _advance(
          controller,
          nextSelector,
          js,
          prefer: strategy,
        );
        if (!advanced.ok) {
          stalled = advanced.reason;
          trace.add('第 ${page + 1} 页未加载：${advanced.reason}');
          break;
        }
        strategy = advanced.strategy;
        trace.add('第 ${page + 1} 页：via ${advanced.strategy}');
        if (bingQuery == null) await _patchFingerprint(controller);
        if (await _looksBlocked(controller)) {
          if (bingQuery == null) throw WebViewBlockedException(url.toString());
          stalled = 'Bing 翻页时要求验证，已保留之前的结果';
          break;
        }
      }
      if (readySelector.trim().isNotEmpty) {
        await _waitFor(controller, readySelector.trim(), timeout);
      }
      if (bingQuery != null &&
          !BingSearch.matches(await _currentHref(controller), bingQuery)) {
        if (page == 0) throw StateError('Bing 返回的页面与本次查询不符');
        stalled = 'Bing 翻页后的查询词发生变化，已保留之前的结果';
        break;
      }
      final items = decodeResults(
        await controller.runJavaScriptReturningResult(js),
      );
      if (bingQuery != null &&
          verifyBingPages &&
          !SearchFilter.matchesPage(bingQuery, items)) {
        if (await _looksBlocked(controller)) {
          throw WebViewBlockedException(url.toString());
        }
        final reason = items.isEmpty ? 'Bing 未返回网页结果' : 'Bing 返回的整页结果与查询无关';
        if (page > 0) {
          stalled = reason;
          break;
        }
        if (retried) {
          if (items.isNotEmpty) throw StateError('$reason，已用原词重试一次');
          // Let the normal empty-page path collect diagnostics for manual searches.
          stalled = reason;
          break;
        }
        retried = true;
        trace.add('$reason，原词重试');
        trace.add(await _openBing(controller, url, timeout));
        if (await _looksBlocked(controller)) {
          throw WebViewBlockedException(url.toString());
        }
        continue;
      }
      fetched++;
      var added = 0;
      for (final item in items) {
        final url0 = '${item['url'] ?? ''}';
        if (url0.isNotEmpty && seen.add(url0)) {
          all.add(item);
          added++;
        }
      }
      trace.add('第 ${page + 1} 页：解析 ${items.length} 条，新增 $added');
      // No new URL ⇒ the page did not advance (see _advance) or is empty —
      // asking for further pages would repeat the same result.
      if (added == 0) {
        stalled = stalled.isEmpty
            ? '第 ${page + 1} 页与上一页结果完全相同（引擎拒绝了翻页请求）'
            : stalled;
        break;
      }
    }
    return PagedExtraction(
      items: all,
      pagesFetched: fetched,
      pagesRequested: pages,
      nextSelector: nextSelector.trim(),
      trace: trace,
      stalledReason: stalled,
    );
  }

  /// Advances the web view to the next result page and verifies that the parsed
  /// result set actually changed. Returns the strategy that worked, or a reason
  /// why paging could not proceed.
  ///
  /// Up to [_advanceRounds] rounds are run, each re-reading the pager `href`
  /// from the (possibly rewritten) DOM: a hop that navigated but kept the same
  /// result set is *retried*, not treated as a dead end — see [_advanceRounds].
  Future<_PagingAttempt> _advance(
    WebViewController controller,
    String selector,
    String js, {
    String prefer = '',
  }) async {
    if (selector.trim().isEmpty) {
      return _PagingAttempt(false, '', '未配置「下一页」选择器');
    }
    // The previously successful strategy goes first; the rest keep their order.
    final order = <String>[
      if (prefer.isNotEmpty) prefer,
      ..._strategies.where((s) => s != prefer),
    ];
    var navigated = '';
    for (var round = 0; round < _advanceRounds; round++) {
      final before = await _signature(controller, js);
      final hrefBefore = await _currentHref(controller);
      final nextHref = await _nextHref(controller, selector);
      var triggered = false;
      for (final candidate in order) {
        if (!await _trigger(controller, candidate, selector, nextHref)) {
          continue;
        }
        triggered = true;
        if (await _waitForChange(controller, js, before, hrefBefore)) {
          return _PagingAttempt(true, candidate, '');
        }
        final hrefNow = await _currentHref(controller);
        if (hrefNow.isNotEmpty && hrefNow != hrefBefore) {
          // The hop went through, but the engine answered it with the same
          // result set (page 1) — the other triggers would only re-request that
          // very URL, so break out and retry from the rewritten DOM.
          navigated = hrefNow;
          break;
        }
      }
      if (!triggered) {
        return _PagingAttempt(false, '', '未找到可点击的「下一页」元素（$selector）');
      }
      if (navigated.isEmpty) {
        // The page did not move at all: repeating the trigger cannot help.
        return _PagingAttempt(
          false,
          '',
          '触发「下一页」($selector) 后页面未变化（location 仍为 $hrefBefore）',
        );
      }
    }
    return _PagingAttempt(
      false,
      '',
      '已导航到 $navigated，但结果集与上一页相同'
          '（引擎忽略了分页参数，已重试 $_advanceRounds 轮）',
    );
  }

  /// Runs one paging trigger; returns whether it could be issued at all.
  Future<bool> _trigger(
    WebViewController controller,
    String strategy,
    String selector,
    String nextHref,
  ) async {
    switch (strategy) {
      case 'click':
        return _click(controller, selector);
      case 'assign':
        return nextHref.isEmpty ? false : _assign(controller, nextHref);
      case 'loadRequest':
        if (!nextHref.startsWith('http')) return false;
        try {
          await controller.loadRequest(
            Uri.parse(nextHref),
            headers: _requestHeaders,
          );
          return true;
        } catch (_) {
          return false;
        }
      default:
        return false;
    }
  }

  /// The "next page" URL the DOM advertises. Kept only as a fallback: for Bing
  /// this href is *not* the URL a browser ends up on (its pager JS rewrites it
  /// with the search context and `FORM=PERE`), so fetching it as a fresh
  /// navigation returns page 1 again.
  Future<String> _nextHref(
    WebViewController controller,
    String selector,
  ) async {
    final js =
        '''
(function () {
  var el = document.querySelector(${jsonEncode(selector)});
  if (!el) return '';
  var href = el.href || '';
  if (!href) return '';
  try { return new URL(href, location.href).href; } catch (e) { return href; }
})()''';
    return _clean(await _eval(controller, js));
  }

  /// Clicks the first element matching [selector] with a full mouse sequence:
  /// pager handlers are commonly bound to `mousedown` (Bing uses it for click
  /// telemetry and to build the paged URL) and a bare `el.click()` never runs
  /// them. Returns whether the element existed.
  Future<bool> _click(WebViewController controller, String selector) async {
    if (selector.trim().isEmpty) return false;
    final js =
        '''
(function () {
  var el = document.querySelector(${jsonEncode(selector)});
  if (!el) return 'no';
  if (typeof el.scrollIntoView === 'function') el.scrollIntoView({block: 'center'});
  var opts = {bubbles: true, cancelable: true, view: window};
  ['mousedown', 'mouseup', 'click'].forEach(function (type) {
    el.dispatchEvent(new MouseEvent(type, opts));
  });
  return 'yes';
})()''';
    try {
      return probeFound(await controller.runJavaScriptReturningResult(js));
    } catch (_) {
      return false;
    }
  }

  /// Navigates from inside the page (`location.assign`), so the request carries
  /// the browser context a real pager click would send (cookies, referer, and
  /// the JS-set context cookies like Bing's `SRCHHPGUSR`).
  Future<bool> _assign(WebViewController controller, String href) async {
    try {
      final result = await _eval(
        controller,
        'location.assign(${jsonEncode(href)}), "ok"',
      );
      return result.contains('ok');
    } catch (_) {
      return false;
    }
  }

  /// Polls until the extraction script sees a different result set (or the URL
  /// changed and results are gone). Returns `false` at the timeout.
  Future<bool> _waitForChange(
    WebViewController controller,
    String js,
    String before,
    String hrefBefore,
  ) async {
    final deadline = DateTime.now().add(_pageChangeTimeout);
    while (DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 400));
      final signature = await _signature(controller, js);
      if (signature == before) continue;
      // `_signature` renders as "<first-url>|<count>"; a page that parses to
      // nothing is not progress, it is a broken/empty page.
      if (!signature.endsWith('|0')) return true;
      final href = await _currentHref(controller);
      if (href.isEmpty || href == hrefBefore) continue;
      return true;
    }
    return false;
  }

  /// Cheap identity of the current result set: first result URL + item count.
  Future<String> _signature(WebViewController controller, String js) async {
    final items = decodeResults(await _eval(controller, js));
    final first = items.isEmpty ? '' : '${items.first['url'] ?? ''}';
    return '$first|${items.length}';
  }

  Future<String> _currentHref(WebViewController controller) =>
      _eval(controller, 'location.href').then(_clean);

  /// Evaluates [js] in the page, returning `''` on any failure (probing must
  /// never abort a paging run).
  Future<String> _eval(WebViewController controller, String js) async {
    try {
      return '${await controller.runJavaScriptReturningResult(js)}';
    } catch (_) {
      return '';
    }
  }

  /// Strips the JSON-ish quoting some engines put around string results.
  static String _clean(String raw) {
    var value = raw.trim();
    if (value.length >= 2 && value.startsWith('"') && value.endsWith('"')) {
      value = value.substring(1, value.length - 1);
    }
    return value.replaceAll(r'\"', '"').trim();
  }

  /// Let Bing's own form choose the market, form fields and referrer. Do
  /// not overwrite the browser's session cookies or navigator properties.
  Future<String> _openBing(
    WebViewController controller,
    Uri url,
    Duration timeout,
  ) async {
    final query = url.queryParameters['q']!;
    await _applyUserAgent(controller, native: true);
    final home = Uri.parse(url.origin);
    await _loadAndWait(controller, home, timeout);
    if (await _looksBlocked(controller)) {
      throw WebViewBlockedException(home.toString());
    }

    final filled = await _eval(
      controller,
      BingSearch.formScript(query, submit: false),
    );
    if (probeFound(filled)) {
      // Let the homepage's input handlers update their search context.
      await Future<void>.delayed(const Duration(milliseconds: 650));
      await _navigateAndWait(controller, timeout, () async {
        final sent = await _eval(
          controller,
          BingSearch.formScript(query, submit: true),
        );
        return probeFound(sent);
      });
      if (BingSearch.matches(await _currentHref(controller), query)) {
        return 'Bing 首页表单';
      }
      if (await _looksBlocked(controller)) {
        throw WebViewBlockedException(url.toString());
      }
    }
    // A different homepage layout may lack the form. Keep the configured
    // search URL and original query in that case.
    await _loadAndWait(controller, url, timeout);
    return 'Bing 搜索 URL';
  }

  Future<void> _loadAndWait(
    WebViewController controller,
    Uri url,
    Duration timeout,
  ) => _navigateAndWait(controller, timeout, () async {
    await controller.loadRequest(url, headers: _requestHeaders);
    return true;
  });

  /// Register the delegate before either a form submission or a URL load.
  Future<void> _navigateAndWait(
    WebViewController controller,
    Duration timeout,
    Future<bool> Function() navigate,
  ) async {
    final loaded = Completer<void>();
    final policy = _searchNavigation;
    var blocked = false;
    await controller.setNavigationDelegate(
      NavigationDelegate(
        onNavigationRequest: policy == null ? null : (request) {
          if (policy(Uri.tryParse(request.url))) return NavigationDecision.navigate;
          blocked = true;
          if (!loaded.isCompleted) loaded.complete();
          return NavigationDecision.prevent;
        },
        onPageFinished: (_) {
          if (!loaded.isCompleted) loaded.complete();
        },
      ),
    );
    if (!await navigate()) return;
    try {
      await loaded.future.timeout(timeout);
    } on TimeoutException {
      // A partial render is still worth parsing.
    }
    if (blocked) throw StateError('搜索重定向超出公开 HTTP(S) 范围');
  }

  Future<void> _applyUserAgent(
    WebViewController controller, {
    bool native = false,
  }) async {
    try {
      await controller.setUserAgent(native ? null : _ua);
    } catch (_) {
      // Some engines refuse UA overrides — not fatal.
    }
  }

  /// Only for pages using the desktop UA override. Standard Bing searches
  /// keep the WebView's own navigator properties throughout navigation.
  ///
  /// Best-effort by design: patches cannot reach scripts that read `navigator`
  /// before injection, so the caller must not depend on them.
  Future<void> _patchFingerprint(WebViewController controller) async {
    await _eval(controller, _fingerprintPatchJs());
  }

  static String _fingerprintPatchJs() =>
      '''
(function () {
  try {
    var ua = ${jsonEncode(_ua)};
    var defs = {
      userAgent: ua,
      appVersion: ua.replace('Mozilla/', ''),
      platform: 'Win32',
      vendor: 'Google Inc.',
      language: 'zh-CN',
      languages: ['zh-CN', 'zh', 'en']
    };
    Object.keys(defs).forEach(function (key) {
      try {
        Object.defineProperty(navigator, key, {
          get: function () { return defs[key]; },
          configurable: true
        });
      } catch (e) {}
    });
    var brands = [
      { brand: 'Chromium', version: '124' },
      { brand: 'Google Chrome', version: '124' },
      { brand: 'Not-A.Brand', version: '99' }
    ];
    var uad = {
      brands: brands,
      mobile: false,
      platform: 'Windows',
      toJSON: function () {
        return { brands: brands, mobile: false, platform: 'Windows' };
      },
      getHighEntropyValues: function () {
        return Promise.resolve({
          brands: brands,
          mobile: false,
          platform: 'Windows',
          platformVersion: '15.0.0',
          architecture: 'x86',
          bitness: '64',
          model: '',
          fullVersionList: brands,
          uaFullVersion: '124.0.0.0',
          wow64: false
        });
      }
    };
    Object.defineProperty(navigator, 'userAgentData', {
      get: function () { return uad; },
      configurable: true
    });
  } catch (e) {}
  return 'ok';
})()''';

  /// Warm other engines once per session. Bing loads its own form instead.
  Future<void> _primeSession(WebViewController controller, Uri url) async {
    final host = url.host;
    if (host.isEmpty || !_primed.add(host)) return;
    try {
      final origin = Uri(scheme: url.scheme, host: host);
      await _loadAndWait(controller, origin, const Duration(seconds: 15));
    } catch (_) {
      // Warm-up is best-effort.
    }
  }

  /// Releases the offscreen session (idempotent).
  Future<void> close() async {
    final session = _session;
    _session = null;
    if (session == null) return;
    try {
      await session.close();
    } catch (_) {
      // Best-effort: the finalizer also releases the native view.
    }
  }

  Future<T> _serial<T>(Future<T> Function() action) {
    final result = _lock.then((_) => action());
    _lock = result.then((_) {}, onError: (_) {});
    return result;
  }

  Future<OffscreenWebViewSession> _ensure() async {
    if (_unavailable) throw StateError(_reason);
    final existing = _session;
    if (existing != null) return existing;
    try {
      final session = await OffscreenWebViewSession.create();
      _session = session;
      return session;
    } catch (error) {
      _unavailable = error is UnsupportedError;
      _reason = '创建离屏 WebView 失败：$error';
      throw StateError(_reason);
    }
  }

  Future<bool> _waitFor(
    WebViewController controller,
    String selector,
    Duration timeout,
  ) async {
    final deadline = DateTime.now().add(timeout);
    // The probe returns the *string* "yes"/"no", not a number: some engines
    // surface JS numbers as doubles, so `1` arrives as `1.0` and never
    // compares equal to "1" — which made the wait always time out even when
    // the selector was present.
    final probe =
        'document.querySelector(${jsonEncode(selector)}) ? "yes" : "no"';
    while (DateTime.now().isBefore(deadline)) {
      try {
        if (probeFound(await controller.runJavaScriptReturningResult(probe))) {
          return true;
        }
      } catch (_) {
        // Keep polling until the deadline.
      }
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }
    return false;
  }

  /// Whether a `runJavaScriptReturningResult` payload means "selector found".
  ///
  /// Accepts `yes` / `"yes"` / `true`; anything else (including `1`) is false.
  static bool probeFound(Object? raw) {
    final text = '$raw'.trim().toLowerCase();
    return const {'yes', '"yes"', 'true', '"true"'}.contains(text);
  }

  Future<bool> _looksBlocked(WebViewController controller) async {
    try {
      final text = await controller.runJavaScriptReturningResult(
        'document.body ? document.body.innerText.slice(0, 600) : ""',
      );
      return BrowserSession.looksBlocked('$text');
    } catch (_) {
      return false;
    }
  }

  /// Decodes an extraction script's JSON-string result into result maps.
  ///
  /// Handles engines that hand the JS string back JSON-encoded (with
  /// surrounding quotes), so it may need to decode twice.
  static List<Map<String, Object?>> decodeResults(Object? raw) {
    Object? value = raw;
    for (var i = 0; i < 2 && value is String; i++) {
      final trimmed = value.trim();
      if (trimmed.isEmpty) return const <Map<String, Object?>>[];
      try {
        value = jsonDecode(trimmed);
      } catch (_) {
        return const <Map<String, Object?>>[];
      }
    }
    if (value is! List) return const <Map<String, Object?>>[];
    final out = <Map<String, Object?>>[];
    for (final item in value) {
      if (item is! Map) continue;
      out.add({
        'title': '${item['title'] ?? ''}'.trim(),
        'url': '${item['url'] ?? ''}'.trim(),
        'snippet': '${item['snippet'] ?? ''}'.trim(),
      });
    }
    return out;
  }
}

/// Outcome of one paging attempt (see [WebViewExtractor._advance]).
class _PagingAttempt {
  _PagingAttempt(this.ok, this.strategy, this.reason);

  final bool ok;

  /// The trigger that made the page advance (`click` / `assign` / `loadRequest`).
  final String strategy;

  /// Why paging stopped (empty when [ok]).
  final String reason;
}


/// Single monotonic timeout across queue, native setup, navigation and JS.
class _FetchBudget {
  _FetchBudget(this.timeout, this.cancel) : watch = Stopwatch()..start();
  final Duration timeout;
  final CancelToken? cancel;
  final Stopwatch watch;

  Duration get remaining => timeout - watch.elapsed;

  void check() {
    cancel?.throwIfCancelled();
    if (remaining <= Duration.zero) {
      throw TimeoutException('网页加载/读取超时', timeout);
    }
  }

  Future<T> wait<T>(Future<T> Function() operation) async {
    check();
    final future = operation();
    final pending = cancel == null
        ? future
        : Future.any<T>([
            future,
            cancel!.whenCancelled.then<T>((_) {
              cancel!.throwIfCancelled();
              throw StateError('已取消');
            }),
          ]);
    final value = await pending.timeout(
      remaining > Duration.zero ? remaining : Duration.zero,
      onTimeout: () => throw TimeoutException('网页加载/读取超时', timeout),
    );
    check();
    return value;
  }
}
