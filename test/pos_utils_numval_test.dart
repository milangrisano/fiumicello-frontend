import 'package:flutter_test/flutter_test.dart';
import 'package:fiumicello_frontend/views/pos_facturacion/pos_utils.dart';

void main() {
  group('numVal', () {
    test('numVal(1500) returns 1500.0', () {
      expect(numVal(1500), equals(1500.0));
    });

    test('numVal(3.5) returns 3.5', () {
      expect(numVal(3.5), equals(3.5));
    });

    test('numVal(\"20200.0000\") returns 20200.0', () {
      expect(numVal('20200.0000'), equals(20200.0));
    });

    test('numVal(\"  42  \") returns 42.0 after trim', () {
      expect(numVal('  42  '), equals(42.0));
    });

    test('numVal(\"abc\") returns 0.0', () {
      expect(numVal('abc'), equals(0.0));
    });

    test('numVal(\"\") returns 0.0', () {
      expect(numVal(''), equals(0.0));
    });

    test('numVal(null) returns 0.0', () {
      expect(numVal(null), equals(0.0));
    });

    test('numVal(true) returns 0.0', () {
      expect(numVal(true), equals(0.0));
    });
  });
}