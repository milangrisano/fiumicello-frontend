import 'package:flutter_test/flutter_test.dart';
import 'package:fiumicello_frontend/views/pos_facturacion/pos_utils.dart';

void main() {
  group('precioDe', () {
    // (1) tamanios dinámicos con match 'Personal' (mayúscula distinta) → precio del tamanio
    test('dynamic sizes with "Personal" match returns price as string converted', () {
      final item = {
        'tamanios': [
          {'nombre': 'Personal', 'precio': '10.5'},
        ],
      };
      expect(precioDe(item, 'Personal'), equals(10.5));
    });

    // (2) tamaño en columnas fijas 'mediana' → precio_mediana
    test('fixed column "mediana" returns precio_mediana when > 0', () {
      final item = {
        'precio_mediana': 15.0,
      };
      expect(precioDe(item, 'mediana'), equals(15.0));
    });

    // (3) tamaño 'grande' sin precio_grande (0/null) → fallback precio
    test('large size without precio_grande falls back to item precio', () {
      final item = {
        'precio_grande': 0,
        'precio': 20.0,
      };
      expect(precioDe(item, 'grande'), equals(20.0));
    });

    // (4) tamaño no existente → fallback
    test('non-existent size falls back to item precio', () {
      final item = {
        'precio': 20.0,
      };
      expect(precioDe(item, 'extraordinario'), equals(20.0));
    });

    // (5) tamaño null → fallback
    test('null size falls back to item precio', () {
      final item = {
        'precio': 20.0,
      };
      expect(precioDe(item, null), equals(20.0));
    });

    // (6) tamaño '' → fallback
    test('empty string size falls back to item precio', () {
      final item = {
        'precio': 20.0,
      };
      expect(precioDe(item, ''), equals(20.0));
    });

    // (7) item sin 'precio' ni 'precio_personal' → 0.0
    test('item without precio or precio_personal returns 0.0', () {
      final item = {
        'tamanios': [],
      };
      expect(precioDe(item, 'personal'), equals(0.0));
    });

    // (8) precio en tamanios es string '10.5' → 10.5
    test('string price "10.5" in dynamic size converts to 10.5', () {
      final item = {
        'tamanios': [
          {'nombre': 'Mediana', 'precio': '10.5'},
        ],
      };
      expect(precioDe(item, 'mediana'), equals(10.5));
    });
  });
}