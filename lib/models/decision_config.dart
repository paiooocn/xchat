import '../core/json_utils.dart';
import 'provider_config.dart';

class DecisionConfig {
  const DecisionConfig({
    this.enabled = false,
    this.providerId = '',
    this.seconds = 5,
    this.threshold = .8,
    this.price = .3,
    this.tools = true,
    this.focused = false,
    this.maxProjects = 40,
    this.maxTools = 60,
  });
  final bool enabled, tools, focused;
  final String providerId;
  final int seconds, maxProjects, maxTools;
  final double threshold, price;
  ProviderConfig? resolve(Iterable<ProviderConfig> services) => services
      .where((e) => e.id == providerId && providerId.isNotEmpty)
      .singleOrNull;
  Map<String, Object> toJson() => {
    'enabled': enabled,
    'provider': providerId,
    'timeout': seconds,
    'threshold': threshold,
    'input_price': price,
    'tools': tools,
    'focused': focused,
    'projects': maxProjects,
    'capabilities': maxTools,
  };
  factory DecisionConfig.fromJson(Object? value) {
    final m = asMap(value);
    int bounded(String key, int fallback, int max) {
      final n = asDouble(m[key]);
      return n != null && n >= 1 && n <= max ? n.toInt() : fallback;
    }

    final t = asDouble(m['threshold']), p = asDouble(m['input_price']);
    return DecisionConfig(
      enabled: m['enabled'] == true,
      providerId: asString(m['provider']) ?? '',
      seconds: bounded('timeout', 5, 30),
      threshold: t != null && t >= .8 && t <= 1 ? t : .8,
      price: p != null && p.isFinite && p >= 0 ? p : .3,
      tools: m['tools'] != false,
      focused: m['focused'] == true,
      maxProjects: bounded('projects', 40, 100),
      maxTools: bounded('capabilities', 60, 60),
    );
  }
}
