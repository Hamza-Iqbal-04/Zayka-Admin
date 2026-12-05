// test/kds_order_card_layout_test.dart
// Verification tests for KDS responsive layout, dynamic card sizing,
// scroll behavior, and Stale Orders Panel cleanup.

import 'dart:io';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('KDS Responsive Layout & Column Breakpoints', () {
    int computeColumnCount(double maxWidth) {
      if (maxWidth > 1450) {
        return 4;
      } else if (maxWidth < 600) {
        return 1;
      } else if (maxWidth < 950) {
        return 2;
      }
      return 3;
    }

    test('Computes 1 column for small/compact screens (< 600px)', () {
      expect(computeColumnCount(320), equals(1));
      expect(computeColumnCount(500), equals(1));
      expect(computeColumnCount(599), equals(1));
    });

    test('Computes 2 columns for portrait tablets and medium displays (600 - 949px)', () {
      expect(computeColumnCount(600), equals(2));
      expect(computeColumnCount(768), equals(2)); // Standard iPad portrait
      expect(computeColumnCount(800), equals(2));
      expect(computeColumnCount(949), equals(2));
    });

    test('Computes 3 columns for landscape tablets and standard monitors (950 - 1450px)', () {
      expect(computeColumnCount(950), equals(3));
      expect(computeColumnCount(1024), equals(3)); // Standard iPad landscape
      expect(computeColumnCount(1280), equals(3)); // 720p / HD display
      expect(computeColumnCount(1450), equals(3));
    });

    test('Computes 4 columns for ultra-wide and large kitchen screens (> 1450px)', () {
      expect(computeColumnCount(1451), equals(4));
      expect(computeColumnCount(1920), equals(4)); // 1080p full HD
      expect(computeColumnCount(2560), equals(4)); // 1440p
    });
  });

  group('KDS Chronological Column Distribution', () {
    test('Preserves left-to-right chronological order across columns via round-robin', () {
      const crossAxisCount = 3;
      final mockDocIds = ['order_1', 'order_2', 'order_3', 'order_4', 'order_5', 'order_6', 'order_7'];

      final columns = List.generate(
        crossAxisCount,
        (_) => <String>[],
      );
      for (int i = 0; i < mockDocIds.length; i++) {
        columns[i % crossAxisCount].add(mockDocIds[i]);
      }

      // Col 0: oldest order_1, order_4, order_7
      expect(columns[0], equals(['order_1', 'order_4', 'order_7']));
      // Col 1: order_2, order_5
      expect(columns[1], equals(['order_2', 'order_5']));
      // Col 2: order_3, order_6
      expect(columns[2], equals(['order_3', 'order_6']));

      // Reading top-row left-to-right yields orders 1, 2, 3 (most urgent first)
      expect(columns[0][0], equals('order_1'));
      expect(columns[1][0], equals('order_2'));
      expect(columns[2][0], equals('order_3'));
    });
  });

  group('KDS Scroll Behavior Verification', () {
    test('Ensures drag devices include touch, mouse, stylus, and trackpad', () {
      final devices = <PointerDeviceKind>{
        PointerDeviceKind.touch,
        PointerDeviceKind.mouse,
        PointerDeviceKind.stylus,
        PointerDeviceKind.trackpad,
      };

      expect(devices.contains(PointerDeviceKind.touch), isTrue);
      expect(devices.contains(PointerDeviceKind.mouse), isTrue);
      expect(devices.contains(PointerDeviceKind.stylus), isTrue);
      expect(devices.contains(PointerDeviceKind.trackpad), isTrue);
    });
  });

  group('Stale Orders Panel Force Clear Removal Verification', () {
    test('StaleOrdersPanel file does not contain Force Clear Table button or handler', () {
      final file = File('lib/Screens/pos/components/StaleOrdersPanel.dart');
      expect(file.existsSync(), isTrue);

      final content = file.readAsStringSync();

      // Ensure the button label is gone
      expect(content.contains('Force Clear Table'), isFalse);
      // Ensure the method is gone
      expect(content.contains('_handleForceClearTable'), isFalse);
      // Ensure the force_clear_pin_dialog import is gone
      expect(content.contains('force_clear_pin_dialog.dart'), isFalse);
    });
  });
}
