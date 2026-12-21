import 'package:flutter_app/features/printing/data/printing.dart';
import 'package:flutter_app/features/sales/data/sales_repository.dart';
import 'package:flutter_test/flutter_test.dart';

/// Devolución de una venta con NCF serie B: la base le da un B04 (migración
/// 124). La app lo avisa al devolver y lo imprime en la nota de crédito.
void main() {
  ReturnProcessedResult result() => ReturnProcessedResult.fromMap({
        'return_id': 'r1',
        'return_number': 'NC-00012',
        'total_amount': 590,
        'items_count': 1,
        'credit_balance_adjusted': false,
      });

  test('con B04: lleva el NCF y no falta nada', () {
    final r = result().withCreditNote(
      ncf: 'B0400000001',
      modifiedNcf: 'B0100000050',
    );
    expect(r.creditNoteNcf, 'B0400000001');
    expect(r.modifiedNcf, 'B0100000050');
    expect(r.missingCreditNoteNcf, isFalse);
    // Lo demás no cambia.
    expect(r.returnNumber, 'NC-00012');
    expect(r.totalAmount, 590);
    expect(r.cashRefundAmount, 590);
  });

  test('venta con NCF sin secuencia B04: se avisa', () {
    final r = result().withCreditNote(ncf: null, modifiedNcf: 'B0100000050');
    expect(r.missingCreditNoteNcf, isTrue);
  });

  test('venta sin comprobante: ni B04 ni aviso', () {
    expect(result().missingCreditNoteNcf, isFalse);
    expect(result().withCreditNote().missingCreditNoteNcf, isFalse);
  });

  test('la nota de crédito se imprime con su B04 y el NCF modificado', () {
    final data = const SalePrintDocumentAdapter().toDocumentData(
      SalePrintSource(
        saleId: 'r1',
        branchId: 'b1',
        saleNumber: 'NC-00012',
        status: 'returned',
        isCreditNote: true,
        saleDate: DateTime(2026, 12, 20),
        receiptType: 'credit_note',
        ncf: 'B0400000001',
        notes: 'NCF modificado: B0100000050 (factura FA-000123)',
        branchName: 'Principal',
        items: const [
          SalePrintItemSource(
            description: 'Producto',
            quantity: 1,
            unitPrice: 500,
            lineSubtotal: 500,
            lineTax: 90,
            lineTotal: 590,
          ),
        ],
        subtotal: 500,
        taxAmount: 90,
        totalAmount: 590,
        paidAmount: 590,
      ),
    );

    expect(data.documentType, PrintDocumentType.creditNote);
    expect(printDocumentTitle(data), 'NOTA DE CRÉDITO');
    expect(data.ncf, 'B0400000001');
    expect(data.receiptTypeLabel, 'Nota de crédito');
    expect(data.notes, contains('NCF modificado: B0100000050'));
  });
}
