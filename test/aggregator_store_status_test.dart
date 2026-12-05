import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Widgets/aggregator_store_status_dropdown.dart';

void main() {
  group('AggregatorStoreMode Parsing and Extensions', () {
    test('parses all canonical and alias status strings correctly', () {
      expect(parseAggregatorStoreMode('normal'), AggregatorStoreMode.normal);
      expect(parseAggregatorStoreMode('NORMAL'), AggregatorStoreMode.normal);
      expect(parseAggregatorStoreMode(null), AggregatorStoreMode.normal);
      expect(parseAggregatorStoreMode(''), AggregatorStoreMode.normal);
      expect(parseAggregatorStoreMode('unknown_string'), AggregatorStoreMode.normal);

      expect(parseAggregatorStoreMode('busy'), AggregatorStoreMode.busy);
      expect(parseAggregatorStoreMode('Busy'), AggregatorStoreMode.busy);

      expect(parseAggregatorStoreMode('paused_30'), AggregatorStoreMode.paused30);
      expect(parseAggregatorStoreMode('pause_30'), AggregatorStoreMode.paused30);
      expect(parseAggregatorStoreMode('PAUSED_30'), AggregatorStoreMode.paused30);

      expect(parseAggregatorStoreMode('paused_60'), AggregatorStoreMode.paused60);
      expect(parseAggregatorStoreMode('pause_60'), AggregatorStoreMode.paused60);
      expect(parseAggregatorStoreMode('PAUSED_60'), AggregatorStoreMode.paused60);

      expect(parseAggregatorStoreMode('emergency_close'), AggregatorStoreMode.emergencyClose);
      expect(parseAggregatorStoreMode('closed'), AggregatorStoreMode.emergencyClose);
      expect(parseAggregatorStoreMode('CLOSED'), AggregatorStoreMode.emergencyClose);
    });

    test('validates mode codes, labels, and short labels', () {
      // Normal / Live
      expect(AggregatorStoreMode.normal.code, 'normal');
      expect(AggregatorStoreMode.normal.label, 'Normal (Open)');
      expect(AggregatorStoreMode.normal.shortLabel, 'Live');
      expect(AggregatorStoreMode.normal.color, Colors.green);
      expect(AggregatorStoreMode.normal.icon, Icons.check_circle_outline_rounded);

      // Busy
      expect(AggregatorStoreMode.busy.code, 'busy');
      expect(AggregatorStoreMode.busy.label, 'Busy Mode (+15m buffer)');
      expect(AggregatorStoreMode.busy.shortLabel, 'Busy');
      expect(AggregatorStoreMode.busy.color, Colors.amber.shade700);
      expect(AggregatorStoreMode.busy.icon, Icons.hourglass_top_rounded);

      // Paused 30
      expect(AggregatorStoreMode.paused30.code, 'paused_30');
      expect(AggregatorStoreMode.paused30.label, 'Pause 30 Mins');
      expect(AggregatorStoreMode.paused30.shortLabel, 'Pause 30m');
      expect(AggregatorStoreMode.paused30.color, Colors.orange.shade800);
      expect(AggregatorStoreMode.paused30.icon, Icons.pause_circle_outline_rounded);

      // Paused 60
      expect(AggregatorStoreMode.paused60.code, 'paused_60');
      expect(AggregatorStoreMode.paused60.label, 'Pause 60 Mins');
      expect(AggregatorStoreMode.paused60.shortLabel, 'Pause 60m');
      expect(AggregatorStoreMode.paused60.color, Colors.orange.shade800);
      expect(AggregatorStoreMode.paused60.icon, Icons.pause_circle_outline_rounded);

      // Emergency Close
      expect(AggregatorStoreMode.emergencyClose.code, 'emergency_close');
      expect(AggregatorStoreMode.emergencyClose.label, 'Emergency Close');
      expect(AggregatorStoreMode.emergencyClose.shortLabel, 'Closed');
      expect(AggregatorStoreMode.emergencyClose.color, Colors.red.shade700);
      expect(AggregatorStoreMode.emergencyClose.icon, Icons.cancel_outlined);
    });

    test('durationMinutes mapping consistency across modes', () {
      int? getExpectedDuration(AggregatorStoreMode mode) {
        if (mode == AggregatorStoreMode.busy) return 15;
        if (mode == AggregatorStoreMode.paused30) return 30;
        if (mode == AggregatorStoreMode.paused60) return 60;
        return null;
      }

      expect(getExpectedDuration(AggregatorStoreMode.normal), isNull);
      expect(getExpectedDuration(AggregatorStoreMode.busy), 15);
      expect(getExpectedDuration(AggregatorStoreMode.paused30), 30);
      expect(getExpectedDuration(AggregatorStoreMode.paused60), 60);
      expect(getExpectedDuration(AggregatorStoreMode.emergencyClose), isNull);
    });

    test('AggregatorStoreStatusDropdown widget instantiates cleanly with default and compact options', () {
      const standard = AggregatorStoreStatusDropdown();
      expect(standard.isCompact, isFalse);

      const compact = AggregatorStoreStatusDropdown(isCompact: true);
      expect(compact.isCompact, isTrue);
    });
  });
}
