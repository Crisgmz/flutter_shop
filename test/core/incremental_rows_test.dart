import 'dart:async';

import 'package:flutter_app/core/supabase/incremental_rows.dart';
import 'package:flutter_test/flutter_test.dart';

/// PROLICOR (28 dic 2026): cada venta volvía a bajar el catálogo entero en
/// todas las cajas y la base cortaba por tiempo hasta Cobros (57014). Ahora
/// la copia en memoria baja solo lo cambiado.
void main() {
  Map<String, dynamic> row(String id, String at, {bool active = true}) =>
      {'id': id, 'updated_at': at, 'is_active': active};

  late DateTime now;
  late List<String> calls;
  late List<Map<String, dynamic>> allRows;
  late List<Map<String, dynamic>> changedRows;
  DateTime? lastSince;

  IncrementalRows cache() => IncrementalRows('t_${calls.hashCode}', now: () => now);

  Future<List<String>> load(IncrementalRows c, {String scope = 'b1'}) async {
    final rows = await c.load(
      scope: scope,
      fetchAll: () async {
        calls.add('all');
        return allRows;
      },
      fetchChanged: (since) async {
        calls.add('changed');
        lastSince = since;
        return changedRows;
      },
      keep: (r) => r['is_active'] == true,
    );
    return [for (final r in rows) r['id'] as String];
  }

  setUp(() {
    now = DateTime.utc(2026, 12, 28, 20);
    calls = [];
    allRows = [
      row('a', '2026-12-28T10:00:00Z'),
      row('b', '2026-12-28T11:00:00Z'),
      row('x', '2026-12-28T09:00:00Z', active: false),
    ];
    changedRows = [];
    lastSince = null;
  });

  test('la primera carga baja todo; las siguientes solo lo cambiado',
      () async {
    final c = cache();
    expect(await load(c), ['a', 'b']);

    changedRows = [
      {...row('a', '2026-12-28T12:00:00Z'), 'stock': 4},
      row('c', '2026-12-28T12:01:00Z'),
    ];
    expect(await load(c), ['a', 'b', 'c']);
    expect(calls, ['all', 'changed']);
    // Desde la última hora vista menos el margen de 10 minutos.
    expect(lastSince, DateTime.utc(2026, 12, 28, 10, 50));
  });

  test('lo desactivado sale de la lista', () async {
    final c = cache();
    await load(c);
    changedRows = [row('b', '2026-12-28T12:00:00Z', active: false)];
    expect(await load(c), ['a']);
  });

  test('el cursor avanza con lo cambiado', () async {
    final c = cache();
    await load(c);
    changedRows = [row('a', '2026-12-28T15:00:00Z')];
    await load(c);
    changedRows = [];
    await load(c);
    expect(lastSince, DateTime.utc(2026, 12, 28, 14, 50));
  });

  test('otra sucursal, un borrado o 15 minutos: baja todo de nuevo', () async {
    final c = cache();
    await load(c);
    await load(c, scope: 'b2');
    expect(calls.last, 'all');

    IncrementalRows.markStale(c.table);
    await load(c, scope: 'b2');
    expect(calls.last, 'all');

    await load(c, scope: 'b2');
    expect(calls.last, 'changed');

    now = now.add(const Duration(minutes: 15));
    await load(c, scope: 'b2');
    expect(calls.last, 'all');
  });

  test('si la carga completa falla, no deja filas de otra sucursal', () async {
    final c = cache();
    await load(c);
    final failing = c.load(
      scope: 'b2',
      fetchAll: () async => throw StateError('57014'),
      fetchChanged: (_) async => const [],
      keep: (_) => true,
    );
    await expectLater(failing, throwsStateError);
    // La siguiente vuelve a intentar la completa de b2.
    await load(c, scope: 'b2');
    expect(calls.last, 'all');
  });

  test('una carga a la vez: la segunda espera a la primera', () async {
    final c = cache();
    final gate = Completer<void>();
    final first = c.load(
      scope: 'b1',
      fetchAll: () async {
        calls.add('all');
        await gate.future;
        return allRows;
      },
      fetchChanged: (_) async => const [],
      keep: (r) => r['is_active'] == true,
    );
    final second = load(c);
    await Future<void>.delayed(Duration.zero);
    expect(calls, ['all']);
    gate.complete();
    await first;
    expect(await second, ['a', 'b']);
    expect(calls, ['all', 'changed']);
  });

  test('orden del catálogo: Z→A como lo daba la base, sin acentos ni mayúsculas',
      () {
    final names = ['ángel', 'Zapato', 'arroz', 'Ñame', 'nabo', 'Beta']
      ..sort(compareNamesLikeCatalog);
    expect(names, ['Zapato', 'Ñame', 'nabo', 'Beta', 'arroz', 'ángel']);
  });

  test('una fila con fecha futura no adelanta el cursor', () async {
    final c = cache();
    allRows = [row('a', '2027-06-01T00:00:00Z')];
    await load(c);
    await load(c);
    expect(lastSince, DateTime.utc(2026, 12, 28, 19, 50));
  });
}
