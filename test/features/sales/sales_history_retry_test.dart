import 'dart:async';

import 'package:flutter_app/features/sales/presentation/sales_history_providers.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// PROLICOR (19 dic): el historial mostraba "canceling statement due to
/// statement timeout, code: 57014". Ahora reintenta solo y nunca enseña el
/// error técnico.
void main() {
  const noWait = [Duration.zero, Duration.zero, Duration.zero];
  const timeout = PostgrestException(
    message: 'canceling statement due to statement timeout',
    code: '57014',
  );

  test('el 57014 se reintenta hasta que carga', () async {
    var calls = 0;
    final value = await retryTransientLoad(() async {
      calls++;
      if (calls < 3) throw timeout;
      return 'ok';
    }, delays: noWait);
    expect(value, 'ok');
    expect(calls, 3);
  });

  test('se rinde después de 4 intentos', () async {
    var calls = 0;
    await expectLater(
      retryTransientLoad<String>(() async {
        calls++;
        throw timeout;
      }, delays: noWait),
      throwsA(isA<PostgrestException>()),
    );
    expect(calls, 4);
  });

  test('un error que no es pasajero no se reintenta', () async {
    var calls = 0;
    await expectLater(
      retryTransientLoad<String>(() async {
        calls++;
        throw const PostgrestException(
          message: 'No tienes acceso a esta sucursal.',
          code: '42501',
        );
      }, delays: noWait),
      throwsA(isA<PostgrestException>()),
    );
    expect(calls, 1);
  });

  test('si la pantalla pidió otra cosa, deja de reintentar', () async {
    var calls = 0;
    await expectLater(
      retryTransientLoad<String>(() async {
        calls++;
        throw timeout;
      }, delays: noWait, cancelled: () => calls >= 2),
      throwsA(isA<PostgrestException>()),
    );
    expect(calls, 2);
  });

  test('qué cuenta como pasajero', () {
    expect(isTransientLoadError(timeout), isTrue);
    expect(isTransientLoadError(TimeoutException('lento')), isTrue);
    expect(
      isTransientLoadError(Exception('ClientException: Failed to fetch')),
      isTrue,
    );
    expect(
      isTransientLoadError(
        const PostgrestException(message: 'x', code: '42501'),
      ),
      isFalse,
    );
    expect(isTransientLoadError(StateError('x')), isFalse);
    expect(
      isTransientLoadError(const PostgrestException(message: 'x', code: '503')),
      isTrue,
    );
  });
}
