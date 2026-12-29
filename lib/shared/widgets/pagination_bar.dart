import 'package:flutter/material.dart';

import '../../core/supabase/paged_rows.dart';
import '../../core/theme/tokens.dart';

export '../../core/supabase/paged_rows.dart' show kTablePageSize;

/// Pie de tabla "Mostrando 1 – 25 de N  ‹ ›".
///
/// [totalCount] es opcional: con paginación en servidor solo se sabe si hay
/// más ([hasMore]); con paginación en cliente se conoce el total.
class PaginationBar extends StatelessWidget {
  const PaginationBar({
    super.key,
    required this.pageIndex,
    required this.pageSize,
    required this.rowsInPage,
    required this.hasMore,
    required this.onPageChanged,
    this.totalCount,
  });

  /// Pie de una [ClientPage] (lista entera en memoria).
  factory PaginationBar.forPage(
    ClientPage<Object?> page, {
    required ValueChanged<int> onPageChanged,
  }) =>
      PaginationBar(
        pageIndex: page.pageIndex,
        pageSize: page.pageSize,
        rowsInPage: page.rows.length,
        hasMore: page.hasMore,
        totalCount: page.total,
        onPageChanged: onPageChanged,
      );

  final int pageIndex;
  final int pageSize;
  final int rowsInPage;
  final bool hasMore;
  final int? totalCount;
  final ValueChanged<int> onPageChanged;

  @override
  Widget build(BuildContext context) {
    final first = pageIndex * pageSize + 1;
    final last = first + rowsInPage - 1;
    final total = totalCount;
    final label = rowsInPage == 0
        ? 'Sin resultados'
        : total == null
            ? 'Mostrando $first – $last'
            : 'Mostrando $first – $last de $total';

    return Row(
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        Text(
          label,
          style: const TextStyle(
            fontSize: 12,
            color: AppTokens.mutedForeground,
          ),
        ),
        const SizedBox(width: AppTokens.s12),
        IconButton(
          tooltip: 'Página anterior',
          onPressed: pageIndex == 0 ? null : () => onPageChanged(pageIndex - 1),
          icon: const Icon(Icons.chevron_left, size: 20),
        ),
        IconButton(
          tooltip: 'Página siguiente',
          onPressed: hasMore ? () => onPageChanged(pageIndex + 1) : null,
          icon: const Icon(Icons.chevron_right, size: 20),
        ),
      ],
    );
  }
}

/// Página [pageIndex] de una lista que ya está entera en memoria (la
/// búsqueda y los totales siguen usando la lista completa). Si la lista se
/// achicó, por ejemplo al cobrar la última factura de la página, cae en la
/// última página que exista.
class ClientPage<T> {
  const ClientPage._(this.rows, this.pageIndex, this.total, this.pageSize);

  factory ClientPage.of(
    List<T> all,
    int pageIndex, {
    int pageSize = kTablePageSize,
  }) {
    final pageCount = (all.length / pageSize).ceil();
    final page = pageCount == 0 ? 0 : pageIndex.clamp(0, pageCount - 1);
    return ClientPage._(
      all.skip(page * pageSize).take(pageSize).toList(growable: false),
      page,
      all.length,
      pageSize,
    );
  }

  final List<T> rows;
  final int pageIndex;
  final int total;
  final int pageSize;

  bool get hasMore => (pageIndex + 1) * pageSize < total;
}
