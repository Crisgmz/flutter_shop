import 'package:supabase_flutter/supabase_flutter.dart';

/// Filas por página de las tablas paginadas (Cobros, Clientes, Inventario,
/// Cuentas por pagar).
const kTablePageSize = 25;

/// Una página pedida a la base: sus filas y si hay otra después.
class PagedRows<T> {
  const PagedRows(this.rows, {required this.hasMore});

  final List<T> rows;
  final bool hasMore;
}

/// Página [pageIndex] de [query] (ya filtrada y ordenada). Pide una fila de
/// más para saber si hay otra página sin contar toda la tabla.
Future<PagedRows<Map<String, dynamic>>> fetchPagedRows(
  PostgrestTransformBuilder<List<Map<String, dynamic>>> query, {
  required int pageIndex,
  int pageSize = kTablePageSize,
}) async {
  final from = pageIndex * pageSize;
  final rows = await query.range(from, from + pageSize);
  final hasMore = rows.length > pageSize;
  return PagedRows(
    rows
        .take(pageSize)
        .map(Map<String, dynamic>.from)
        .toList(growable: false),
    hasMore: hasMore,
  );
}
