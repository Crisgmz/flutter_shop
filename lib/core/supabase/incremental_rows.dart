import 'dart:async';

import 'package:supabase_flutter/supabase_flutter.dart';

typedef RowQuery = PostgrestFilterBuilder<List<Map<String, dynamic>>>;

/// Copia en memoria de las filas de una tabla grande (el catálogo de
/// productos) que se pone al día bajando solo lo que cambió.
///
/// Antes cada venta, y cada aviso del realtime, volvía a bajar el catálogo
/// completo en cada terminal abierta. Era lo que más cargaba la base: medio
/// millón de cargas de ~1 s. En horas pico la base cortaba por tiempo hasta
/// las consultas cortas (57014 en Cobros, PROLICOR, 28 dic 2026).
///
/// Ahora la primera carga baja todo y las siguientes piden solo las filas con
/// `updated_at` reciente. Lo pone el disparador `set_updated_at` en cada
/// cambio, incluido el de stock al vender. Un borrado no deja fila que pedir:
/// por eso [markStale] y la recarga completa cada [fullReloadEvery].
class IncrementalRows {
  IncrementalRows(
    this.table, {
    this.fullReloadEvery = const Duration(minutes: 15),
    this.overlap = const Duration(minutes: 10),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final String table;
  final Duration fullReloadEvery;

  /// Margen hacia atrás al pedir cambios: `updated_at` es la hora en que
  /// EMPEZÓ la transacción, así que una que confirmó tarde puede traer una
  /// hora anterior a la última vista.
  final Duration overlap;
  final DateTime Function() _now;

  String? _scope;
  int _epoch = -1;
  DateTime? _loadedAt;
  DateTime? _cursor;
  final Map<String, Map<String, dynamic>> _rows = {};
  Future<void> _tail = Future<void>.value();

  static final Map<String, int> _epochs = {};

  /// La próxima carga de [table] en todas las copias baja todo de nuevo.
  static void markStale(String table) {
    _epochs[table] = (_epochs[table] ?? 0) + 1;
  }

  /// Filas vigentes de [scope] (la sucursal). [fetchAll] baja todas las
  /// filas que se listan; [fetchChanged] las cambiadas desde `since`, también
  /// las que ya no se listan, para sacarlas: [keep] dice cuáles se quedan.
  /// Una carga a la vez: la siguiente espera y luego pide sus cambios.
  Future<List<Map<String, dynamic>>> load({
    required String scope,
    required Future<List<Map<String, dynamic>>> Function() fetchAll,
    required Future<List<Map<String, dynamic>>> Function(DateTime since)
        fetchChanged,
    required bool Function(Map<String, dynamic> row) keep,
  }) {
    final run = _tail.then(
      (_) => _load(
        scope: scope,
        fetchAll: fetchAll,
        fetchChanged: fetchChanged,
        keep: keep,
      ),
    );
    _tail = run.then<void>((_) {}, onError: (Object _) {});
    return run;
  }

  Future<List<Map<String, dynamic>>> _load({
    required String scope,
    required Future<List<Map<String, dynamic>>> Function() fetchAll,
    required Future<List<Map<String, dynamic>>> Function(DateTime since)
        fetchChanged,
    required bool Function(Map<String, dynamic> row) keep,
  }) async {
    final epoch = _epochs[table] ?? 0;
    final now = _now();
    final loadedAt = _loadedAt;
    final cursor = _cursor;
    final full = _scope != scope ||
        _epoch != epoch ||
        loadedAt == null ||
        cursor == null ||
        now.difference(loadedAt) >= fullReloadEvery;

    if (full) {
      final rows = await fetchAll();
      _rows.clear();
      for (final row in rows) {
        final id = row['id']?.toString();
        if (id != null && keep(row)) _rows[id] = row;
      }
      _scope = scope;
      _epoch = epoch;
      _loadedAt = now;
      _cursor = _notAfterNow(_latest(rows, null), now);
    } else {
      final rows = await fetchChanged(cursor.subtract(overlap));
      for (final row in rows) {
        final id = row['id']?.toString();
        if (id == null) continue;
        if (keep(row)) {
          _rows[id] = row;
        } else {
          _rows.remove(id);
        }
      }
      _cursor = _notAfterNow(_latest(rows, cursor), now);
    }
    return _rows.values.toList(growable: false);
  }

  /// Una fila con `updated_at` en el futuro dejaría el cursor adelantado y
  /// los cambios siguientes no llegarían. Con el reloj de la caja atrasado
  /// solo se piden más filas de la cuenta, nunca menos.
  static DateTime? _notAfterNow(DateTime? cursor, DateTime now) {
    final nowUtc = now.toUtc();
    if (cursor == null || !cursor.isAfter(nowUtc)) return cursor;
    return nowUtc;
  }

  static DateTime? _latest(List<Map<String, dynamic>> rows, DateTime? from) {
    var latest = from;
    for (final row in rows) {
      final at = DateTime.tryParse(row['updated_at']?.toString() ?? '');
      if (at != null && (latest == null || at.isAfter(latest))) latest = at;
    }
    return latest;
  }
}

/// Todas las filas de [query], de 1000 en 1000 por `id`. Por id cada página
/// sigue el índice: con `offset` cada página volvía a ordenar el catálogo
/// entero, y con un `order` por nombre repetido podía saltarse filas.
Future<List<Map<String, dynamic>>> fetchAllById(
  RowQuery Function() query, {
  int pageSize = 1000,
}) async {
  final rows = <Map<String, dynamic>>[];
  String? lastId;
  while (true) {
    var page = query();
    if (lastId != null) page = page.gt('id', lastId);
    // `order` de postgrest-dart es descendente si no se dice.
    final result = await page.order('id', ascending: true).limit(pageSize);
    rows.addAll(result.map(Map<String, dynamic>.from));
    if (result.length < pageSize) break;
    lastId = result.last['id'].toString();
  }
  return rows;
}

/// Orden por nombre como lo daba la base (`order('name')` de postgrest-dart,
/// que es DESCENDENTE: Z→A) con su intercalación en_US: sin mayúsculas ni
/// acentos. La copia en memoria ya no llega ordenada desde la base.
int compareNamesLikeCatalog(String a, String b) {
  final byFolded = _fold(b).compareTo(_fold(a));
  return byFolded != 0 ? byFolded : b.compareTo(a);
}

String _fold(String value) {
  const from = 'áàäâãéèëêíìïîóòöôõúùüûñç';
  const to = 'aaaaaeeeeiiiiooooouuuunc';
  final lower = value.toLowerCase();
  final out = StringBuffer();
  for (final rune in lower.runes) {
    final char = String.fromCharCode(rune);
    final i = from.indexOf(char);
    out.write(i < 0 ? char : to[i]);
  }
  return out.toString();
}
