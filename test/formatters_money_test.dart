import 'package:flutter_test/flutter_test.dart';
import 'package:fiumicello_frontend/core/utils/formatters.dart';

void main() {
  group('money()', () {
    test('num 1500 returns \$1.500', () {
      expect(money(1500), equals('\$1.500'));
    });

    test('num 0 returns \$0', () {
      expect(money(0), equals('\$0'));
    });

    test('num 1234567.89 returns \$1.234.568 (rounds)', () {
      expect(money(1234567.89), equals('\$1.234.568'));
    });

    test('string \"20200.0000\" returns \$20.200', () {
      expect(money('20200.0000'), equals('\$20.200'));
    });

    test('string \"42\" returns \$42', () {
      expect(money('42'), equals('\$42'));
    });

    test('string invalid \"abc\" returns \$0', () {
      expect(money('abc'), equals('\$0'));
    });

    test('null returns \$0', () {
      expect(money(null), equals('\$0'));
    });

    test('double 9.5 returns \$10 (toStringAsFixed rounds)', () {
      expect(money(9.5), equals('\$10'));
    });
  });
}