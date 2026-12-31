import 'dart:convert';

/// A skill's dependency metadata describes capabilities, not permissions.
/// The caller must intersect these IDs with the task's live authorized catalog.
enum SkillDependencyOrigin { explicitRequired, explicitRecommended, inferred }

class SkillDependencyResolution {
  const SkillDependencyResolution({
    required this.availableRequired,
    required this.availableRecommended,
    required this.unavailableRequired,
    required this.unavailableRecommended,
    required this.unknownRequired,
    required this.unknownRecommended,
  });
  final List<String> availableRequired, availableRecommended;
  final List<String> unavailableRequired, unavailableRecommended;
  final List<String> unknownRequired, unknownRecommended;
}

class SkillToolDependencies {
  const SkillToolDependencies.empty()
    : required = const [],
      recommended = const [],
      origins = const {};

  SkillToolDependencies._(Map<String, SkillDependencyOrigin> source)
    : required = List.unmodifiable(
        source.keys.where(
          (k) => source[k] == SkillDependencyOrigin.explicitRequired,
        ),
      ),
      recommended = List.unmodifiable(
        source.keys.where(
          (k) => source[k] != SkillDependencyOrigin.explicitRequired,
        ),
      ),
      origins = Map.unmodifiable(source);

  final List<String> required, recommended;
  final Map<String, SkillDependencyOrigin> origins;

  // Catalog IDs are opaque strings (including prefixed external tool IDs).
  // Do not interpret a shell command, path, regex or glob as a capability.
  static final _id = RegExp(r'^[a-zA-Z_][a-zA-Z0-9_.:-]{0,127}$');

  /// Explicit required/recommended fields replace best-effort Markdown
  /// inference. The standard Agent Skills allowed-tools field is advisory
  /// only: it does not require every listed tool or grant pre-approval.
  static SkillToolDependencies parse(
    Map<Object?, Object?> fields,
    String body,
  ) {
    final result = <String, SkillDependencyOrigin>{};
    void add(String id, SkillDependencyOrigin origin) {
      if (result.containsKey(id) && result[id]!.index <= origin.index) {
        return;
      }
      if (result.length >= 64 && !result.containsKey(id)) {
        if (origin == SkillDependencyOrigin.inferred) return;
        throw const FormatException('技能依赖最多声明 64 个工具');
      }
      result[id] = origin;
    }

    void declared(Object? value, SkillDependencyOrigin origin) {
      final items = value is String ? value.split(RegExp(r'[\s,]+')) : value;
      if (items is! List ||
          items.any((v) => v is! String || !_id.hasMatch(v))) {
        throw const FormatException('技能工具依赖须为工具 ID 列表');
      }
      for (final name in items.cast<String>()) {
        add(name, origin);
      }
    }

    final explicit =
        fields.containsKey('required-tools') ||
        fields.containsKey('recommended-tools') ||
        fields.containsKey('tool-dependencies');
    if (fields.containsKey('required-tools')) {
      declared(
        fields['required-tools'],
        SkillDependencyOrigin.explicitRequired,
      );
    }
    if (fields.containsKey('recommended-tools')) {
      declared(
        fields['recommended-tools'],
        SkillDependencyOrigin.explicitRecommended,
      );
    }
    if (fields.containsKey('tool-dependencies')) {
      final group = fields['tool-dependencies'];
      if (group is! Map ||
          group.keys.any((key) => !['required', 'recommended'].contains(key))) {
        throw const FormatException(
          'tool-dependencies 须包含 required 或 recommended 工具 ID 列表',
        );
      }
      if (group.containsKey('required')) {
        declared(group['required'], SkillDependencyOrigin.explicitRequired);
      }
      if (group.containsKey('recommended')) {
        declared(
          group['recommended'],
          SkillDependencyOrigin.explicitRecommended,
        );
      }
    }
    final allowed = fields['allowed-tools'];
    if (!explicit && allowed != null) {
      // Standard Agent Skills may contain permission syntax e.g.
      // Bash(git:*) or Bash(npm:*). Keep only exact standalone IDs,
      // never split arguments into purported tool names.
      final tokens = allowed is String
          ? _allowedItems(allowed)
          : allowed is List
          ? allowed.whereType<String>()
          : const <String>[];
      for (final token in tokens.where(_id.hasMatch)) {
        add(token, SkillDependencyOrigin.explicitRecommended);
      }
    }
    if (!explicit) {
      for (final token in _references(body)) {
        add(token, SkillDependencyOrigin.inferred);
      }
    }
    return SkillToolDependencies._(result);
  }

  static Iterable<String> _allowedItems(String text) sync* {
    final buffer = StringBuffer();
    var parentheses = 0;
    for (final rune in text.runes) {
      if (rune == 40) parentheses++;
      if (rune == 41 && parentheses > 0) parentheses--;
      if ((rune == 32 || rune == 9 || rune == 10 || rune == 13 || rune == 44) &&
          parentheses == 0) {
        if (buffer.isNotEmpty) {
          yield buffer.toString();
          buffer.clear();
        }
      } else {
        buffer.writeCharCode(rune);
      }
    }
    if (buffer.isNotEmpty) yield buffer.toString();
  }

  static final _toolWords = RegExp(
    r'工具|\btools?\b|\bfunction\b|\binvoke\b|\bcall\b|调用|使用',
    caseSensitive: false,
  );
  static final _negative = RegExp(
    r'禁止|不要|不得|不能|避免|不使用|不调用|\b(?:avoid|never|forbid|prohibit|without|do not|don.t|not)\b',
    caseSensitive: false,
  );
  static final _inline = RegExp(r'(?<!`)`([^`\r\n]+)`(?!`)');
  static final _call = RegExp(r'^([a-zA-Z_][a-zA-Z0-9_.:-]{0,127})\s*\(');

  /// Recognize only deliberately formatted references in tool-use context.
  /// Names merely mentioned in narrative, examples/fences or arbitrary text
  /// are not declarations. Even an inferred reference remains a suggestion.
  static Iterable<String> _references(String body) sync* {
    var fenced = false;
    var fence = '';
    var toolSection = false;
    var comment = false;
    for (final raw in const LineSplitter().convert(body)) {
      var line = raw.trim();
      if (comment) {
        final end = line.indexOf('-->');
        if (end < 0) continue;
        line = line.substring(end + 3);
        comment = false;
      }
      // Discard HTML comments, including those spanning multiple lines.
      // Their contents are not visible skill instructions.
      final commentStart = line.indexOf('<!--');
      if (commentStart >= 0) {
        final commentEnd = line.indexOf('-->', commentStart + 4);
        comment = commentEnd < 0;
        line = line.substring(0, commentStart);
      }
      if (line.startsWith('```') || line.startsWith('~~~')) {
        final marker = line.substring(0, 3);
        if (!fenced) {
          fenced = true;
          fence = marker;
        } else if (marker == fence) {
          fenced = false;
        }
        continue;
      }
      if (fenced || line.startsWith('>') || line.startsWith('<!--')) continue;
      if (line.startsWith('#')) {
        toolSection = _toolWords.hasMatch(line);
      }
      if (_negative.hasMatch(line)) continue;
      final contextual = toolSection || _toolWords.hasMatch(line);
      for (final match in _inline.allMatches(line)) {
        final code = match.group(1)!;
        final call = _call.firstMatch(code);
        if (call != null) {
          final id = call.group(1)!;
          if (contextual) yield id;
        } else if (contextual &&
            _id.hasMatch(code) &&
            (code.contains('_') ||
                code.contains(':') ||
                RegExp(r'工具|\btools?\b', caseSensitive: false).hasMatch(line) ||
                toolSection)) {
          yield code;
        }
      }
    }
  }

  /// Keep unknown names distinct from installed-but-unavailable tools.
  /// An available catalog always wins even if an auxiliary known list is old.
  SkillDependencyResolution resolve({
    required Iterable<String> available,
    required Iterable<String> known,
  }) {
    final active = available.toSet();
    final recognized = {...known, ...active};
    List<String> select(List<String> names, bool Function(String) test) =>
        List.unmodifiable(names.where(test));
    return SkillDependencyResolution(
      availableRequired: select(required, active.contains),
      availableRecommended: select(recommended, active.contains),
      unavailableRequired: select(
        required,
        (s) => recognized.contains(s) && !active.contains(s),
      ),
      unavailableRecommended: select(
        recommended,
        (s) => recognized.contains(s) && !active.contains(s),
      ),
      unknownRequired: select(required, (s) => !recognized.contains(s)),
      unknownRecommended: select(recommended, (s) => !recognized.contains(s)),
    );
  }
}
