import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/services/ai/ai_insights_service.dart';

void main() {
  group('AIInsightsService prompt leak sanitization', () {
    test('strips echoed Daily Briefing instructions from cached response', () {
      const leakedBriefing =
          'A concise operational summary of yesterday in under 45 words. '
          'Write plain sentences only (no markdown headings or bullet points inside this section). '
          'Yesterday at Al Meera, operations recorded 17 orders generating 344 QAR in revenue. '
          'Revenue showed a positive trend, increasing by twenty percent compared to the seven-day average. '
          'Chicken Siomai led total item sales with seven units sold.';

      final cleaned = AIInsightsService.cleanBriefingTextForTesting(leakedBriefing);

      expect(
        cleaned,
        'Yesterday at Al Meera, operations recorded 17 orders generating 344 QAR in revenue. '
        'Revenue showed a positive trend, increasing by twenty percent compared to the seven-day average. '
        'Chicken Siomai led total item sales with seven units sold.',
      );
      expect(cleaned.toLowerCase(), isNot(contains('under 45 words')));
      expect(cleaned.toLowerCase(), isNot(contains('plain sentences only')));
    });

    test('strips multi-branch echoed Daily Briefing instruction', () {
      const leaked =
          'A concise operational summary of yesterday in under 45 words covering all branches. '
          'Write plain sentences only (no markdown headings or bullet points inside this section). '
          'Combined sales reached 1,200 QAR across 35 orders.';

      final cleaned = AIInsightsService.cleanBriefingTextForTesting(leaked);
      expect(cleaned, 'Combined sales reached 1,200 QAR across 35 orders.');
    });

    test('drops placeholder Title / Description / Action alert row', () {
      const rawAlerts = '''
- Type | Severity | Title | Description | Action
- [Type] | [Severity] | [Title] | [Description] | [Action]
- <category> | <severity> | <short title> | <concise detail> | <concrete action>
- --- | --- | --- | --- | ---
- Operations | Low | Normal Operations | No critical outliers or negative deviations were detected for this shift | Maintain standard monitoring protocols
''';

      final alerts = AIInsightsService.parseAlertLinesForTesting(rawAlerts);

      expect(alerts.length, 1);
      expect(alerts.first.title, 'Normal Operations');
      expect(
        alerts.first.description,
        'No critical outliers or negative deviations were detected for this shift',
      );
      expect(
        alerts.first.suggestedAction,
        'Maintain standard monitoring protocols',
      );
    });

    test('handles alert with placeholder action by falling back safely', () {
      const rawAlerts =
          '- Sales | Warning | Revenue Dip | Revenue fell 25% below the 7-day average. | Action';

      final alerts = AIInsightsService.parseAlertLinesForTesting(rawAlerts);

      expect(alerts.length, 1);
      expect(alerts.first.title, 'Revenue Dip');
      expect(alerts.first.suggestedAction, 'Monitor closely');
    });

    test('returns empty list when Alerts section contains only None', () {
      final alerts = AIInsightsService.parseAlertLinesForTesting('None');
      expect(alerts, isEmpty);
    });
  });
}
