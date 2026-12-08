import 'package:flutter_app/features/printing/data/printing.dart';
import 'package:flutter_test/flutter_test.dart';

/// El recargo por tarjeta no se lista como artículo: va en la fila
/// "Recargo Tarjeta", debajo del subtotal, y los totales siguen cuadrando.
void main() {
  const adapter = SalePrintDocumentAdapter();

  SalePrintSource sale(List<SalePrintItemSource> items) => SalePrintSource(
    saleId: 's1',
    branchId: 'b1',
    saleNumber: 'FA-000020',
    status: 'completed',
    saleDate: DateTime(2026, 12, 8),
    receiptType: 'consumer_final',
    branchName: 'Principal',
    items: items,
    subtotal: items.fold(0, (s, i) => s + i.lineSubtotal),
    taxAmount: items.fold(0, (s, i) => s + i.lineTax),
    totalAmount: items.fold(0, (s, i) => s + i.lineTotal),
    paidAmount: items.fold(0, (s, i) => s + i.lineTotal),
  );

  // 1,000 con ITBIS incluido.
  const product = SalePrintItemSource(
    description: 'Celular',
    quantity: 1,
    unitPrice: 1000,
    lineSubtotal: 847.46,
    lineTax: 152.54,
    lineTotal: 1000,
  );

  test('5% de recargo con ITBIS incluido', () {
    final data = adapter.toDocumentData(
      sale([
        product,
        const SalePrintItemSource(
          description: 'Recargo por uso de tarjeta (5%)',
          quantity: 1,
          unitPrice: 50,
          lineSubtotal: 42.37,
          lineTax: 7.63,
          lineTotal: 50,
          isCardSurcharge: true,
        ),
      ]),
    );

    expect(data.items.map((i) => i.description), ['Celular']);
    expect(data.totals.subtotal, 847.46);
    expect(data.totals.cardSurcharge, 42.37);
    expect(data.totals.tax, closeTo(160.17, 0.001));
    expect(data.totals.total, 1050);
    expect(
      data.totals.subtotal + data.totals.cardSurcharge + data.totals.tax,
      closeTo(data.totals.total, 0.001),
    );
  });

  test('recargo exento: la fila trae el 5% completo', () {
    final data = adapter.toDocumentData(
      sale([
        product,
        const SalePrintItemSource(
          description: 'Recargo por uso de tarjeta (5%)',
          quantity: 1,
          unitPrice: 50,
          lineSubtotal: 50,
          lineTax: 0,
          lineTotal: 50,
          isCardSurcharge: true,
        ),
      ]),
    );

    expect(data.totals.cardSurcharge, 50);
    expect(data.totals.subtotal, 847.46);
    expect(data.totals.tax, 152.54);
  });

  test('sin recargo no cambia nada', () {
    final data = adapter.toDocumentData(sale([product]));

    expect(data.items, hasLength(1));
    expect(data.totals.cardSurcharge, 0);
    expect(data.totals.subtotal, 847.46);
  });
}
