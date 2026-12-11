import 'package:flutter/material.dart';
import 'package:flutter_app/features/printing/data/printing.dart';
import 'package:flutter_app/shared/widgets/print_receipt_dialog.dart';
import 'package:flutter_test/flutter_test.dart';

/// Vista previa del ticket: el código y los IMEIs van debajo del artículo, a
/// todo lo ancho, y los montos en un solo renglón — igual que el impreso.
void main() {
  const imei = '356789012345678';
  const longTotal = '1,590,000.00';

  PrintDocumentData documentWith({String textSize = 'small'}) => PrintDocumentData(
    documentType: PrintDocumentType.saleReceipt,
    documentNumber: 'FA-000001',
    issuedAt: DateTime(2026, 12, 10),
    branch: const PrintBranchIdentity(name: 'Tienda'),
    showItemCode: true,
    receiptTextSize: textSize,
    items: const [
      PrintDocumentItem(
        description: 'iPhone 15 Pro Max',
        quantity: 12,
        unitPrice: 132500,
        lineSubtotal: 1590000,
        lineTax: 0,
        lineTotal: 1590000,
        sku: '7501234567890',
        imeis: [imei, '356789012345679'],
      ),
    ],
    totals: const PrintTotals(
      subtotal: 1590000,
      tax: 0,
      total: 1590000,
      paid: 1590000,
    ),
  );

  Future<void> pumpPreview(
    WidgetTester tester, {
    String textSize = 'small',
  }) async {
    tester.view.physicalSize = const Size(420, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: SizedBox(
              width: 340,
              child: ReceiptDocumentPreview(
                document: documentWith(textSize: textSize),
                paperSize: PrintPaperSize.thermal80mm,
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Alto de un renglón del texto [text] con su propio estilo.
  double oneLineHeight(WidgetTester tester, String text) {
    final widget = tester.widget<Text>(find.text(text).first);
    final size = widget.style?.fontSize ?? 14;
    return size * 1.6;
  }

  testWidgets('el IMEI y el código salen enteros, en un renglón', (
    tester,
  ) async {
    await pumpPreview(tester);

    for (final text in [imei, 'Cód: 7501234567890']) {
      expect(find.text(text), findsOneWidget);
      expect(
        tester.getSize(find.text(text)).height,
        lessThan(oneLineHeight(tester, text)),
        reason: '"$text" se partió en varios renglones',
      );
    }
    // Debajo de la fila del artículo, no dentro de la columna del nombre.
    final name = tester.getSize(find.text('iPhone 15 Pro Max'));
    expect(
      tester.getTopLeft(find.text(imei)).dy,
      greaterThan(tester.getTopLeft(find.text('iPhone 15 Pro Max')).dy +
          name.height - 1),
    );
  });

  testWidgets('un monto largo no se parte', (tester) async {
    await pumpPreview(tester);

    final total = find.text(longTotal);
    expect(total, findsWidgets);
    expect(
      tester.getSize(total.first).height,
      lessThan(oneLineHeight(tester, longTotal)),
    );
  });

  testWidgets('grande: dos renglones por artículo y letra más grande', (
    tester,
  ) async {
    await pumpPreview(tester);
    final smallHeight = tester.getSize(find.text('Subtotal')).height;
    expect(find.text('Cant.'), findsOneWidget);

    await pumpPreview(tester, textSize: 'large');
    expect(find.text('Cant.'), findsNothing);
    expect(find.text('Artículo'), findsOneWidget);
    expect(find.text('  12 x 132,500.00'), findsOneWidget);
    expect(find.text(imei), findsOneWidget);
    expect(
      tester.getSize(find.text('Subtotal')).height,
      closeTo(smallHeight * 1.25, 0.5),
    );
  });

  testWidgets('normal: dos renglones, letra intermedia', (tester) async {
    await pumpPreview(tester, textSize: 'normal');
    expect(find.text('Cant.'), findsNothing);
    expect(find.text('  12 x 132,500.00'), findsOneWidget);
  });
}
