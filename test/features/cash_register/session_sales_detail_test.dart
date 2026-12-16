import 'dart:io';

import 'package:flutter_app/features/cash_register/data/cash_closure_pdf_builder.dart';
import 'package:flutter_app/features/cash_register/data/cash_register_repository.dart';
import 'package:flutter_test/flutter_test.dart';

/// Texto de los content streams del PDF (descomprimidos): cada palabra sale
/// como `(palabra)`.
String _pdfText(List<int> bytes) {
  final raw = String.fromCharCodes(bytes);
  final out = StringBuffer();
  for (final m in RegExp(r'stream\r?\n').allMatches(raw)) {
    final end = raw.indexOf('endstream', m.end);
    if (end < 0) continue;
    try {
      out.write(String.fromCharCodes(zlib.decode(bytes.sublist(m.end, end))));
    } on FormatException {
      // Imágenes y fuentes: no son texto.
    }
  }
  return out.toString();
}

/// "Detalle de ventas" del cierre: cada venta del turno con su forma de pago.
void main() {
  Map<String, Object> sale(String id, String number, num total, int minute) =>
      {
        'id': id,
        'sale_number': number,
        'total_amount': total,
        // 18:mm en RD (UTC-4).
        'created_at': '2026-12-10T22:${minute.toString().padLeft(2, '0')}:00Z',
      };
  final sales = [
    sale('s1', 'FA-000101', 800, 0),
    sale('s2', 'FA-000102', 500, 5),
    sale('s3', 'FA-000103', 1200, 10),
    sale('s4', 'FA-000104', 950, 12),
    sale('s5', 'FA-000105', 1000, 15),
    sale('s6', 'FA-000106', 1500, 20),
    sale('s7', 'FA-000107', 600, 23),
  ];
  final payments = [
    // s1: 800 pagada con 1,000 en efectivo (el sobrepago no es crédito).
    {'sale_id': 's1', 'amount': 1000, 'payment_method': 'cash'},
    {'sale_id': 's2', 'amount': 500, 'payment_method': 'transfer'},
    // s3: mixta.
    {'sale_id': 's3', 'amount': 700, 'payment_method': 'cash'},
    {'sale_id': 's3', 'amount': 500, 'payment_method': 'card'},
    // s4: sin pagos → a crédito.
    // s5: abono de 400 y el resto a crédito.
    {'sale_id': 's5', 'amount': 400, 'payment_method': 'cash'},
    // s6: efectivo + transferencia.
    {'sale_id': 's6', 'amount': 1000, 'payment_method': 'cash'},
    {'sale_id': 's6', 'amount': 500, 'payment_method': 'transfer'},
    // s7: 600 con 500 en tarjeta y 200 en efectivo (100 de vuelto).
    {'sale_id': 's7', 'amount': 500, 'payment_method': 'card'},
    {'sale_id': 's7', 'amount': 200, 'payment_method': 'cash'},
    // Abono a una venta de otro turno: no es una venta de esta sesión.
    {'sale_id': 'vieja', 'amount': 300, 'payment_method': 'cash'},
  ];

  test('una fila por venta, en orden, con hora y forma de pago', () {
    final detail = sessionSalesFor(sales: sales, payments: payments);

    expect(detail.map((s) => s.saleNumber), [
      'FA-000101',
      'FA-000102',
      'FA-000103',
      'FA-000104',
      'FA-000105',
      'FA-000106',
      'FA-000107',
    ]);
    // Un solo método va completo; los mixtos, abreviados.
    expect(detail.map((s) => s.methodLabel), [
      'Efectivo',
      'Transferencia',
      'Efec + Tar',
      'Crédito',
      'Efec + Créd',
      'Efec + Trans',
      'Tar + Efec',
    ]);
    // El monto es el total de la venta, no lo que entregó el cliente.
    expect(detail.map((s) => s.total), [800, 500, 1200, 950, 1000, 1500, 600]);
    expect(detail.first.soldAt, DateTime.utc(2026, 12, 10, 22));
  });

  test('montos por método: sin el vuelto y con el pendiente como crédito', () {
    final detail = sessionSalesFor(sales: sales, payments: payments);

    expect(detail[0].amounts, {'cash': 800}); // pagó 1,000: 200 de vuelto
    expect(detail[2].amounts, {'cash': 700, 'card': 500});
    expect(detail[4].amounts, {'cash': 400, 'credit': 600});
    expect(detail[6].amounts, {'card': 500, 'cash': 100});
    for (final sale in detail) {
      expect(
        sale.amounts.values.fold<double>(0, (s, v) => s + v),
        sale.total,
        reason: sale.saleNumber,
      );
    }
  });

  test('el resumen por método suma lo mismo que las ventas', () {
    final detail = sessionSalesFor(sales: sales, payments: payments);
    final summary = salesTotalsByMethod(detail);

    expect(summary.keys, ['cash', 'card', 'transfer', 'credit']);
    expect(summary, {
      'cash': 800 + 700 + 400 + 1000 + 100,
      'card': 500 + 500,
      'transfer': 500 + 500,
      'credit': 950 + 600,
    });
    expect(
      summary.values.fold<double>(0, (s, v) => s + v),
      detail.fold<double>(0, (s, v) => s + v.total),
    );
  });

  test('con 1,000 en tarjeta por una de 800, el vuelto sale de la tarjeta', () {
    final detail = sessionSalesFor(
      sales: [sale('x', 'FA-1', 800, 0)],
      payments: [
        {'sale_id': 'x', 'amount': 1000, 'payment_method': 'card'},
      ],
    );
    expect(detail.single.amounts, {'card': 800});
  });

  test('el ticket del cierre se genera con el detalle (58 y 80mm)', () async {
    final metrics = CashSessionMetrics(
      totalPayments: 3100,
      cashPayments: 2100,
      totalExpenses: 0,
      cashExpenses: 0,
      salesTotal: 6550,
      sales: sessionSalesFor(sales: sales, payments: payments),
    );
    final session = CashSessionEntity(
      id: 'abcdef1234',
      status: 'closed',
      openedAt: DateTime(2026, 12, 10, 8),
      openingAmount: 1000,
      expectedAmount: 2800,
      closingAmount: 2800,
      differenceAmount: 0,
      notes: null,
      closedAt: DateTime(2026, 12, 10, 18),
      openedBy: 'c1',
      closedBy: 'c1',
    );
    final report = CashClosureReport(
      metrics: metrics,
      movements: const [],
      staffNames: const {'c1': 'María Rodríguez'},
      registerName: 'Caja 1',
    );

    for (final width in [58.0, 80.0]) {
      final bytes = await const CashClosurePdfBuilder().build(
        session: session,
        report: report,
        widthMm: width,
        branchName: 'Sucursal Principal',
      );
      expect(bytes.length, greaterThan(1000));
      final withDetail = _pdfText(bytes);
      expect(withDetail, contains('(DETALLE)'));
      expect(withDetail, contains('(FA-000101)'));
      expect(withDetail, contains('(RESUMEN)'));

      // "Imprimir sin detalle de ventas": sin la lista, con el resumen.
      final withoutDetail = _pdfText(
        await const CashClosurePdfBuilder().build(
          session: session,
          report: report,
          widthMm: width,
          branchName: 'Sucursal Principal',
          includeSalesDetail: false,
        ),
      );
      expect(withoutDetail, isNot(contains('(DETALLE)')));
      expect(withoutDetail, isNot(contains('(FA-000101)')));
      expect(withoutDetail, contains('(RESUMEN)'));
      expect(withoutDetail, contains('(TOTAL)'));

      // Para revisarlo a ojo: CIERRE_PDF_OUT=/ruta/cierre flutter test …
      final out = Platform.environment['CIERRE_PDF_OUT'];
      if (out != null && out.isNotEmpty) {
        File('$out-${width.toInt()}mm.pdf').writeAsBytesSync(bytes);
      }
    }
  });
}
