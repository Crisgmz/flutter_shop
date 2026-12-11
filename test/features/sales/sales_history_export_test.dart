import 'dart:io';

import 'package:flutter_app/features/reports/export/report_export_service.dart';
import 'package:flutter_app/features/sales/data/sales_history_repository.dart';
import 'package:flutter_app/features/sales/presentation/sales_history_export.dart';
import 'package:flutter_test/flutter_test.dart';

SalesHistoryRow _row(
  String number, {
  String status = 'completed',
  double total = 100,
  double profit = 30,
  String kind = 'sale',
  String? method = 'cash',
  String receiptType = 'consumer',
  String? ncf,
}) =>
    SalesHistoryRow(
      id: number,
      branchId: 'b1',
      saleNumber: number,
      saleDate: DateTime(2026, 12, 10, 15, 30),
      status: status,
      receiptType: receiptType,
      totalAmount: total,
      paidAmount: total,
      balanceDue: 0,
      itemsCount: 1,
      entryKind: kind,
      paymentMethod: method,
      profit: profit,
      ncf: ncf,
      clientName: 'Juan Pérez',
      cashRegisterName: 'Caja 1',
    );

final _rows = [
  _row('FA-1', method: 'cash,transfer', ncf: 'B0200000001'),
  _row('FA-2', status: 'credit', total: 500, profit: 120, method: null),
  _row('FA-3', status: 'voided', total: 999, profit: 0),
  _row(
    'DV-1',
    kind: 'return',
    status: 'returned',
    total: -50,
    profit: -15,
    method: 'credit_balance',
  ),
];

void main() {
  test('totales: anuladas fuera, devoluciones restan', () {
    final report = salesHistoryReport(
      rows: _rows,
      filter: const SalesHistoryFilter(),
      includeProfit: true,
    );
    final totals = {
      for (final kv in report.sections.single.totals!) kv.label: kv.value,
    };

    expect(totals['Ventas'], '2');
    expect(totals['Devoluciones'], '1');
    expect(totals['Anuladas'], '1');
    expect(totals['Total'], contains('550.00'));
    expect(totals['Ganancia'], contains('135.00'));
  });

  test('filas: cobro y estado en palabras, montos sin RD\$', () {
    final table = salesHistoryReport(
      rows: _rows,
      filter: const SalesHistoryFilter(),
      includeProfit: true,
    ).sections.single.table!;

    expect(table.rows[0][6], 'Efectivo + Transferencia');
    expect(table.rows[1][4], 'Crédito');
    expect(table.rows[1][6], 'Crédito');
    expect(table.rows[2][4], 'Anulada');
    expect(table.rows[3][6], 'A la deuda');
    expect(table.rows[0][7], isNot(contains('RD')));
  });

  test('sin permiso de ganancia, ni columna ni total', () {
    final report = salesHistoryReport(
      rows: _rows,
      filter: const SalesHistoryFilter(),
      includeProfit: false,
    );
    final section = report.sections.single;

    expect(section.table!.columns, isNot(contains('Ganancia')));
    expect(section.table!.rows.first, hasLength(8));
    expect(section.totals!.map((kv) => kv.label), isNot(contains('Ganancia')));
  });

  test('el encabezado dice qué filtros se usaron y si se cortó', () {
    final report = salesHistoryReport(
      rows: _rows,
      filter: SalesHistoryFilter(
        from: DateTime(2026, 12, 1),
        to: DateTime(2026, 12, 10),
        statuses: const ['completed', 'credit'],
        search: 'FA',
      ),
      includeProfit: true,
      truncated: true,
      cashRegisterName: 'Caja 1',
    );

    expect(report.subtitle, 'Pagada, Crédito · Caja: Caja 1 · Búsqueda: "FA"');
    expect(report.dateFrom, DateTime(2026, 12, 1));
    expect(report.sections.single.note, contains('más recientes'));
  });

  // Para mirar el PDF: HISTORIAL_PDF_OUT=/ruta/historial.pdf flutter test ...
  final out = Platform.environment['HISTORIAL_PDF_OUT'];
  test('renderiza el PDF', () async {
    final bytes = await ReportExportService().renderBytes(
      data: salesHistoryReport(
        rows: [
          for (var i = 0; i < 60; i++) ..._rows,
        ],
        filter: SalesHistoryFilter(
          from: DateTime(2026, 12, 1),
          to: DateTime(2026, 12, 10),
        ),
        includeProfit: true,
        cashRegisterName: 'Caja 1',
      ),
      format: ReportExportFormat.pdf,
      branchName: 'Sucursal Principal',
    );
    await File(out!).writeAsBytes(bytes);
  }, skip: out == null);
}
