/// Local safety limits. Money figures are estimates in user-supplied units,
/// never claims about the provider's prices or bills.
class AgentLimits {
  const AgentLimits({
    this.parallel = 2,
    this.tools = 12,
    this.requests = 200,
    this.childDepth = 1,
    this.budgetCents = 0,
    this.reserveCents = 0,
  });
  final int parallel, tools, requests, childDepth, budgetCents, reserveCents;
  Map<String, int> toJson() => {
    'parallel': parallel,
    'tools': tools,
    'requests': requests,
    'childDepth': childDepth,
    'budgetCents': budgetCents,
    'reserveCents': reserveCents,
  };
  factory AgentLimits.fromJson(Object? value) {
    if (value == null) return const AgentLimits();
    if (value is! Map) throw const FormatException('无效的智能体工作限额');
    int get(String key, int fallback, int lo, int hi) {
      final n = value[key] ?? fallback;
      if (n is! int || n < lo || n > hi) throw FormatException('无效限额：$key');
      return n;
    }

    final cost = get('budgetCents', 0, 0, 10000000);
    final reserve = get('reserveCents', 0, 0, 10000000);
    if (cost > 0 && reserve == 0) {
      throw const FormatException('启用估算预算时每次请求的预留金额须大于零');
    }
    return AgentLimits(
      parallel: get('parallel', 2, 1, 8),
      tools: get('tools', 12, 1, 256),
      requests: get('requests', 200, 1, 2000),
      childDepth: get('childDepth', 1, 0, 1),
      budgetCents: cost,
      reserveCents: reserve,
    );
  }
}
