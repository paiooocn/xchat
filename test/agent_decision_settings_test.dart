import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xchat/agent/workspace/decision_usage.dart';
import 'package:xchat/models/app_config.dart';
import 'package:xchat/models/decision_config.dart';
import 'package:xchat/state/app_state.dart';
import 'package:xchat/ui/pages/providers_page.dart';
import 'sidebar_tab_test.dart' show buildState;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'old config stays offline, new config has only a provider reference',
    () {
      expect(AppConfig.fromJson({}).decision.enabled, false);
      final cfg = AppConfig(
        decision: const DecisionConfig(
          enabled: true,
          providerId: 'a',
          seconds: 9,
        ),
      );
      final saved = AppConfig.fromJson(cfg.toJson()).decision;
      expect(saved.toJson(), cfg.decision.toJson());
      expect(saved.toJson().containsKey('api_key'), false);
    },
  );
  test(
    'local counters survive restart, distinguish missing usage and clear',
    () async {
      SharedPreferences.setMockInitialValues({});
      final usage = DecisionUsage('sample');
      await Future.wait([
        usage.record(success: true, ms: 30, tokens: 21, probe: true),
        usage.record(success: false, ms: 20, tokens: null),
      ]);
      final restored = DecisionUsage('sample');
      await restored.load();
      expect(restored['requests'], 2);
      expect(restored['tokens'], 21);
      expect(restored['unknown'], 1);
      expect(restored['fallback'], 1);
      await restored.clear();
      expect(restored['requests'], 0);
    },
  );
  testWidgets(
    'provider page keeps decision service separate and validates key',
    (tester) async {
      late AppState app;
      await tester.runAsync(() async {
        app = await buildState();
      });
      final service = app.config.providers.first;
      app.config.decision = DecisionConfig(providerId: service.id);
      service.apiKey = '';
      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: app,
          child: const MaterialApp(home: ProvidersPage()),
        ),
      );
      await tester.tap(find.text('智能体决策模型'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('启用千问远程决策'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(find.text('请选择已配置密钥的服务'), findsOneWidget);
      expect(app.config.decision.enabled, false);
    },
  );
}
