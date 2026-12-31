import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xchat/ui/pages/agent_prompt_diagnostics.dart';

void main() {
  testWidgets(
    'diagnostics filter the session and display only version metadata',
    (t) async {
      await t.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              child: const Text('打开'),
              onPressed: () => showPromptDiagnostics(
                context,
                Future.value([
                  {
                    'session': 's1',
                    'role': 'work',
                    'model': 'test',
                    'revision': 'r42',
                    'digest': 'abc',
                    'request': 'must-not-render',
                  },
                  {'session': 's2', 'role': 'another-role', 'model': 'private'},
                ]),
                sessionId: 's1',
              ),
            ),
          ),
        ),
      );
      await t.tap(find.text('打开'));
      await t.pumpAndSettle();
      expect(find.textContaining('another-role'), findsNothing);
      await t.tap(find.text('work · test'));
      await t.pumpAndSettle();
      expect(find.textContaining('r42'), findsOneWidget);
      expect(find.textContaining('must-not-render'), findsNothing);
    },
  );
}
