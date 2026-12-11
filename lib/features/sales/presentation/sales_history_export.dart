import '../../../shared/formatters/formatters.dart';
import '../../reports/export/report_export_models.dart';
import '../data/sales_history_repository.dart';

/// Estado de un documento del historial en palabras.
String salesHistoryStatusLabel(String status) => switch (status) {
      'completed' => 'Pagada',
      'credit' => 'Crédito',
      'pending' => 'Pendiente',
      'voided' => 'Anulada',
      'returned' => 'Devolución',
      _ => status,
    };

/// Cobro de una fila en palabras, un método por elemento ("cash,transfer" →
/// Efectivo, Transferencia). Sin pagos: "Crédito" si la venta quedó a
/// crédito, si no "—".
List<String> salesHistoryPaymentLabels(String? method, String status) {
  final raw = method?.trim() ?? '';
  if (raw.isEmpty) return [status == 'credit' ? 'Crédito' : '—'];
  return raw
      .split(',')
      .map((m) => m.trim())
      .where((m) => m.isNotEmpty)
      .map(paymentMethodLabel)
      .toList(growable: false);
}

/// Contenido del PDF del historial: las filas del filtro activo con sus
/// totales. Las anuladas salen en la lista pero no suman; las devoluciones
/// ya vienen en negativo, así que el total queda neto.
ReportExportData salesHistoryReport({
  required List<SalesHistoryRow> rows,
  required SalesHistoryFilter filter,
  required bool includeProfit,
  bool truncated = false,
  String? cashRegisterName,
}) {
  final counted = rows.where((r) => r.status != 'voided');
  final sales = counted.where((r) => !r.isReturn).length;
  final returns = counted.where((r) => r.isReturn).length;
  final voided = rows.length - counted.length;
  final search = filter.search.trim();

  final filters = [
    if (filter.statuses.isNotEmpty)
      filter.statuses.map(salesHistoryStatusLabel).join(', '),
    if (filter.proformaOnly) 'Solo proformas',
    if (cashRegisterName != null) 'Caja: $cashRegisterName',
    if (search.isNotEmpty) 'Búsqueda: "$search"',
  ];

  return ReportExportData(
    title: 'Historial de ventas',
    subtitle: filters.isEmpty ? null : filters.join(' · '),
    dateFrom: filter.from,
    dateTo: filter.to,
    sections: [
      ReportSection(
        table: ReportTable(
          columns: [
            'Fecha',
            'Número',
            'Cliente',
            'NCF',
            'Estado',
            'Caja',
            'Cobro',
            'Total',
            if (includeProfit) 'Ganancia',
          ],
          numericColumns: {7, if (includeProfit) 8},
          rows: [
            for (final row in rows)
              [
                formatDateTime(row.saleDate),
                row.saleNumber,
                row.clientName ?? 'Cliente General',
                row.ncf ?? row.proformaNumber ?? '—',
                [
                  salesHistoryStatusLabel(row.status),
                  if (row.isProforma) 'Proforma',
                ].join(' · '),
                row.cashRegisterName ?? '—',
                salesHistoryPaymentLabels(row.paymentMethod, row.status)
                    .join(' + '),
                moneyPlain(row.totalAmount),
                if (includeProfit) moneyPlain(row.profit),
              ],
          ],
        ),
        totals: [
          ReportKv('Ventas', qty(sales)),
          if (returns > 0) ReportKv('Devoluciones', qty(returns)),
          if (voided > 0) ReportKv('Anuladas', qty(voided)),
          ReportKv(
            'Total',
            money(counted.fold<double>(0, (s, r) => s + r.totalAmount)),
            highlight: true,
          ),
          if (includeProfit)
            ReportKv(
              'Ganancia',
              money(counted.fold<double>(0, (s, r) => s + r.profit)),
            ),
        ],
        note: [
          if (voided > 0) 'Las ventas anuladas no suman en los totales.',
          if (returns > 0) 'Las devoluciones restan del total.',
          if (truncated)
            'Solo salen los ${qty(rows.length)} documentos más recientes: '
                'acorta el rango de fechas para ver el resto.',
        ].join(' '),
      ),
    ],
  );
}
