import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/Widgets/notification.dart';

void main() {
  tearDown(() {
    OrderNotificationService.setCustomerKioskActive(false);
  });

  test('OrderNotificationService tracks Customer Kiosk active popup suppression flag', () {
    expect(OrderNotificationService.isCustomerKioskActive, isFalse);
    OrderNotificationService.setCustomerKioskActive(true);
    expect(OrderNotificationService.isCustomerKioskActive, isTrue);
    OrderNotificationService.setCustomerKioskActive(false);
    expect(OrderNotificationService.isCustomerKioskActive, isFalse);
  });
}
