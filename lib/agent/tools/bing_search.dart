import 'dart:convert';

/// Navigation rules for the standard Bing web search. The homepage can move
/// between these origins as Bing selects the visitor's market.
class BingSearch {
  const BingSearch._();

  static const _hosts = {'bing.com', 'www.bing.com', 'cn.bing.com'};

  static bool _isSearch(Uri uri) =>
      uri.scheme == 'https' &&
      uri.userInfo.isEmpty &&
      uri.port == 443 &&
      _hosts.contains(uri.host) &&
      uri.path == '/search';

  /// Use the form only for the plain search and XChat's original preset.
  /// A custom market, filter, page offset, etc. must survive unchanged.
  static bool useForm(Uri uri) {
    if (!_isSearch(uri) || uri.hasFragment) return false;
    final params = uri.queryParametersAll;
    if (params['q']?.singleOrNull?.trim().isNotEmpty != true) return false;
    return params.length == 1 ||
        (params.length == 4 &&
            params['mkt']?.singleOrNull == 'zh-CN' &&
            params['setlang']?.singleOrNull == 'zh-hans' &&
            params['ensearch']?.singleOrNull == '0');
  }

  /// Reject stale results from the shared WebView, including another query
  /// reached by a pager link. Compare decoded text, not URL encoding.
  static bool matches(String href, String query) {
    final uri = Uri.tryParse(href);
    if (uri == null || !_isSearch(uri)) return false;
    final actual = uri.queryParametersAll['q']?.singleOrNull;
    return actual != null && _normalize(actual) == _normalize(query);
  }

  static String _normalize(String query) => query.trim().replaceAll(RegExp(r'\s+'), ' ');

  /// Check both the page and the form target before filling the search box.
  /// Keep the query a JSON string literal even for quotes and line breaks.
  static String formScript(String query, {required bool submit}) =>
      '''
(function () {
  const hosts = ${jsonEncode(_hosts.toList())};
  const trusted = u => u.protocol === 'https:' && !u.port && hosts.includes(u.hostname);
  if (!trusted(location) || location.pathname !== '/') return 'no';
  const box = document.querySelector('#sb_form_q[name="q"]');
  const form = box && box.form;
  if (!form || form.method !== 'get') return 'no';
  const action = new URL(form.action, location.href);
  if (!trusted(action) || action.pathname !== '/search') return 'no';
  const query = ${jsonEncode(query)};
  if (!$submit) {
    box.focus();
    box.value = query;
    box.dispatchEvent(new Event('input', {bubbles: true}));
  } else {
    if (box.value !== query) return 'no';
    const button = form.querySelector('[type="submit"][name="search"]:not([formaction])');
    if (form.requestSubmit) form.requestSubmit(button || undefined);
    else form.submit();
  }
  return 'yes';
})()''';
}
