import 'package:flutter_test/flutter_test.dart';
import 'package:fiumicello_frontend/core/utils/formatters.dart';

void main() {
  group('fechaBogota', () {
    test('con Z resta 5 horas (UTC → Bogotá UTC-5)', () {
      // 2026-09-18T00:00:00Z → 2026-09-17 19:00:00 local
      final result = fechaBogota('2026-09-18T00:00:00Z');
      expect(result.year, 2026);
      expect(result.month, 9);
      expect(result.day, 17);
      expect(result.hour, 19);
      expect(result.minute, 0);
      expect(result.second, 0);
    });

    test('sin Z se interpreta como local y queda igual', () {
      // Sin Z no se aplica conversión de zona horaria
      final result = fechaBogota('2026-09-18T00:00:00');
      expect(result.year, 2026);
      expect(result.month, 9);
      expect(result.day, 18);
      expect(result.hour, 0);
      expect(result.minute, 0);
      expect(result.second, 0);
    });

    test('fecha con hora distinta a medianoche con Z', () {
      final result = fechaBogota('2026-09-18T12:30:00Z');
      expect(result.year, 2026);
      expect(result.month, 9);
      expect(result.day, 18);
      expect(result.hour, 7); // 12 - 5 = 7
      expect(result.minute, 30);
    });

    test('fin de mes con Z cruza al día anterior', () {
      // 2026-10-01T00:00:00Z → 2026-09-30 19:00:00
      final result = fechaBogota('2026-10-01T00:00:00Z');
      expect(result.year, 2026);
      expect(result.month, 9);
      expect(result.day, 30);
      expect(result.hour, 19);
    });

    test('fin de año con Z cruza al año anterior', () {
      // 2026-01-01T00:00:00Z → 2025-12-31 19:00:00
      final result = fechaBogota('2026-01-01T00:00:00Z');
      expect(result.year, 2025);
      expect(result.month, 12);
      expect(result.day, 31);
      expect(result.hour, 19);
    });
  });

  group('horaBogota', () {
    test('null devuelve string vacío', () {
      expect(horaBogota(null), '');
    });

    test('fecha con Z devuelve HH:MM en hora Bogotá', () {
      // 2026-09-18T00:00:00Z → 19:00
      expect(horaBogota('2026-09-18T00:00:00Z'), '19:00');
    });

    test('fecha sin Z devuelve HH:MM tal cual', () {
      expect(horaBogota('2026-09-18T14:30:00'), '14:30');
    });

    test('hora con minutos < 10 usa padLeft(2, "0")', () {
      // 2026-09-18T00:05:00Z → 19:05
      expect(horaBogota('2026-09-18T00:05:00Z'), '19:05');
    });

    test('hora 00:00 usa padLeft(2, "0")', () {
      expect(horaBogota('2026-09-18T05:00:00Z'), '00:00');
    });

    test('string inválido devuelve string vacío (catch)', () {
      expect(horaBogota('no-es-fecha'), '');
    });

    test('string vacío devuelve string vacío', () {
      expect(horaBogota(''), '');
    });
  });

  group('fechaCortaBogota', () {
    test('null devuelve string vacío', () {
      expect(fechaCortaBogota(null), '');
    });

    test('fecha con Z devuelve DD/MM en fecha Bogotá', () {
      // 2026-09-18T00:00:00Z → 17/09
      expect(fechaCortaBogota('2026-09-18T00:00:00Z'), '17/09');
    });

    test('fecha sin Z devuelve DD/MM tal cual', () {
      expect(fechaCortaBogota('2026-09-18T00:00:00'), '18/09');
    });

    test('día y mes < 10 usan padLeft(2, "0")', () {
      // 2026-01-01T05:00:00Z → 00:00 local del 1-ene → 01/01 (día y mes < 10)
      expect(fechaCortaBogota('2026-01-01T05:00:00Z'), '01/01');
    });

    test('string inválido devuelve string vacío (catch)', () {
      expect(fechaCortaBogota('no-es-fecha'), '');
    });

    test('string vacío devuelve string vacío', () {
      expect(fechaCortaBogota(''), '');
    });
  });

  group('fechaCompletaBogota', () {
    test('null devuelve string vacío', () {
      expect(fechaCompletaBogota(null), '');
    });

    test('fecha con Z devuelve DD/MM/AAAA en fecha Bogotá', () {
      // 2026-09-18T00:00:00Z → 17/09/2026
      expect(fechaCompletaBogota('2026-09-18T00:00:00Z'), '17/09/2026');
    });

    test('fecha sin Z devuelve DD/MM/AAAA tal cual', () {
      expect(fechaCompletaBogota('2026-09-18T00:00:00'), '18/09/2026');
    });

    test('año completo se muestra con 4 dígitos', () {
      expect(fechaCompletaBogota('2026-09-18T00:00:00Z'), '17/09/2026');
    });

    test('string inválido devuelve el string original (catch devuelve iso.toString())', () {
      expect(fechaCompletaBogota('no-fecha'), 'no-fecha');
    });

    test('string vacío devuelve string vacío', () {
      expect(fechaCompletaBogota(''), '');
    });

    test('número u otro tipo devuelve su toString() en catch', () {
      expect(fechaCompletaBogota(123), '123');
    });
  });
}