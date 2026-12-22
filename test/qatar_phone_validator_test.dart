import 'package:flutter_test/flutter_test.dart';
import 'package:mdd/utils/qatar_phone_validator.dart';

void main() {
  group('QatarPhoneValidator', () {
    test('accepts valid 8-digit Qatar mobile numbers starting with 3, 5, 6, or 7', () {
      expect(QatarPhoneValidator.isValidQatarMobile('33123456'), isTrue);
      expect(QatarPhoneValidator.isValidQatarMobile('5512 3456'), isTrue);
      expect(QatarPhoneValidator.isValidQatarMobile('+974 6612 3456'), isTrue);
      expect(QatarPhoneValidator.isValidQatarMobile('0097477123456'), isTrue);
    });

    test('rejects invalid lengths and non-mobile Qatar prefixes', () {
      expect(QatarPhoneValidator.isValidQatarMobile(''), isFalse);
      expect(QatarPhoneValidator.isValidQatarMobile('5512345'), isFalse); // 7 digits
      expect(QatarPhoneValidator.isValidQatarMobile('551234567'), isFalse); // 9 digits
      expect(QatarPhoneValidator.isValidQatarMobile('44123456'), isFalse); // landline
      expect(QatarPhoneValidator.isValidQatarMobile('99123456'), isFalse);
      expect(QatarPhoneValidator.isValidQatarMobile('1234abcd'), isFalse);
    });

    test('formats local and international strings as 0000 0000 and +974 0000 0000', () {
      expect(QatarPhoneValidator.formatLocal('5512'), '5512');
      expect(QatarPhoneValidator.formatLocal('55123'), '5512 3');
      expect(QatarPhoneValidator.formatLocal('55123456'), '5512 3456');
      expect(QatarPhoneValidator.formatInternational('55123456'), '+974 5512 3456');
      expect(QatarPhoneValidator.formatInternational('+97455123456'), '+974 5512 3456');
      expect(QatarPhoneValidator.formatInternational(''), '');
    });
  });
}
