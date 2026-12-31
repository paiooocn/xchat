import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Device-local counters, scoped to the active data root. No prompt or key.
class DecisionUsage extends ChangeNotifier {
  DecisionUsage(String root) : _key = 'decision.usage.v1.$root';
  final String _key;
  Future<void> _tail = Future.value();
  Map<String, int> _data = {};
  int operator [](String name) => _data[name] ?? 0;
  bool unavailable = false;
  Future<void> load() => _update(null);
  Future<void> clear() => _update({});
  Future<void> record({
    required bool success,
    required int ms,
    required int? tokens,
    bool probe = false,
  }) => _update({
    'requests': 1,
    'ms': ms,
    if (probe) 'tests': 1,
    if (success) 'success': 1,
    if (!success && !probe) 'fallback': 1,
    if (tokens == null) 'unknown': 1,
    'tokens': ?tokens,
  });
  Future<void> _update(Map<String, int>? delta) =>
      _tail = _tail.then((_) async {
        try {
          final prefs = await SharedPreferences.getInstance();
          final raw = prefs.getString(_key);
          final current = raw == null || delta?.isEmpty == true
              ? <String, int>{}
              : Map<String, int>.from(jsonDecode(raw) as Map);
          if (delta != null) {
            for (final e in delta.entries) {
              current[e.key] = (current[e.key] ?? 0) + e.value;
            }
            if (!await prefs.setString(_key, jsonEncode(current))) {
              throw StateError('未写入');
            }
          }
          _data = current;
          unavailable = false;
        } catch (_) {
          unavailable = true;
        }
        notifyListeners();
      });
}
