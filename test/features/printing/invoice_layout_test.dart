import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_app/features/printing/data/printing.dart';
import 'package:flutter_app/shared/widgets/print_receipt_dialog.dart';
import 'package:flutter_test/flutter_test.dart';

/// Cubre el encabezado nuevo de la factura A4 (logo a un lado, empresa
/// centrada, número de documento y NCF junto al cliente), los montos sin
/// símbolo de moneda y la fila del producto en un solo renglón.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final logo = File('assets/shopplus_logo.png').readAsBytesSync();

  PrintDocumentData buildDocument({
    bool logoOnLeft = true,
    bool withDiscount = false,
    bool? isService,
    bool? secondIsService,
    bool withImei = false,
    String? cashierName,
  }) {
    return PrintDocumentData(
      logoOnLeft: logoOnLeft,
      cashierName: cashierName,
      documentType: PrintDocumentType.fiscalInvoice,
      documentNumber: 'FA-000005',
      issuedAt: DateTime(2026, 8, 19),
      receiptTypeLabel: 'Consumidor Final',
      ncf: 'B0200000003',
      paymentTermsLabel: 'CONTADO',
      observation: 'Garantía de 1 año en bomba, filtro y calentador.',
      branch: PrintBranchIdentity(
        logoBytes: logo,
        name: 'Maranatha De Todo Para Piscinas SRL',
        address: 'CARRETERA MELLA KM 8/2, LUCERNA, CALLE CENTRAL #58',
        email: 'Maranathadetodoparapiscina@gmail.com',
        phone: '829-876-5564',
        taxId: '132941519',
      ),
      customer: const PrintParty(
        name: 'jacuzzi continental',
        phone: '8295059592',
      ),
      items: [
        PrintDocumentItem(
          description: 'Bomba Iberia de jacuzzi 2 hp 110v',
          // Los IMEIs viajan como lista, no pegados al nombre: el comprobante
          // imprime uno por renglón.
          imeis: withImei
              ? const ['238120938129', '351234567890', '768779909012']
              : const [],
          quantity: 2,
          unitPrice: 7500,
          // 15,000 bruto con 1,500 de descuento = 10%.
          lineDiscount: withDiscount ? 1500 : 0,
          isService: isService,
          lineSubtotal: 12711.86,
          lineTax: 2288.14,
          lineTotal: 15000,
        ),
        // Nombre desmedido: debe caer al piso de tamaño de letra sin romper
        // la tabla ni recortar el texto.
        PrintDocumentItem(
          description:
              'Calentador eléctrico de titanio para jacuzzi y spa 11kw 220v '
              'con termostato digital incorporado',
          isService: secondIsService ?? isService,
          quantity: 1,
          unitPrice: 42000,
          lineSubtotal: 35593.22,
          lineTax: 6406.78,
          lineTotal: 42000,
        ),
      ],
      totals: const PrintTotals(subtotal: 27966.10, tax: 5033.90, total: 33000),
    );
  }

  group('PDF', () {
    test('A4 se genera con el logo a la izquierda y a la derecha', () async {
      for (final left in [true, false]) {
        final bytes =
            await const PdfReceiptBuilder().buildBytes(buildDocument(logoOnLeft: left));
        expect(bytes.length, greaterThan(1000));
      }
    });

    test('A4 se genera con el vendedor', () async {
      final bytes = await const PdfReceiptBuilder()
          .buildBytes(buildDocument(cashierName: 'Glenys Tejeda Torres'));
      expect(bytes.length, greaterThan(1000));

      // Para revisarlo a ojo: A4_PDF_OUT=/ruta/factura.pdf flutter test …
      final out = Platform.environment['A4_PDF_OUT'];
      if (out != null && out.isNotEmpty) File(out).writeAsBytesSync(bytes);
    });

    test('A4 se genera con los IMEIs de la línea', () async {
      final bytes = await const PdfReceiptBuilder()
          .buildBytes(buildDocument(withImei: true));
      expect(bytes.length, greaterThan(1000));
    });

    test('un nombre con renglones extra se separa del título', () {
      // Compatibilidad con comprobantes viejos, guardados cuando el IMEI
      // viajaba dentro de la descripción.
      const legacy = PrintDocumentItem(
        description: 'celular pop 7\nIMEI: 12345, 8975667',
        quantity: 1,
        unitPrice: 1,
        lineSubtotal: 1,
        lineTax: 0,
        lineTotal: 1,
      );

      expect(legacy.descriptionTitle, 'celular pop 7');
      expect(legacy.descriptionDetails, ['IMEI: 12345, 8975667']);
      expect(buildDocument().items.first.descriptionDetails, isEmpty);
    });

    test('A4 se genera con la columna %DESC', () async {
      final bytes = await const PdfReceiptBuilder()
          .buildBytes(buildDocument(withDiscount: true));
      expect(bytes.length, greaterThan(1000));
    });

    test('el ticket térmico se genera', () async {
      final bytes =
          await const PdfReceiptBuilder().buildThermalBytes(buildDocument());
      expect(bytes.length, greaterThan(500));
    });
  });

  group('vista previa en pantalla', () {
    Future<void> pumpPreview(
      WidgetTester tester,
      PrintDocumentData document, {
      PrintPaperSize paperSize = PrintPaperSize.a4,
    }) async {
      tester.view.physicalSize = const Size(1600, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PrintReceiptDialog(
              printData: PreparedPrintJobData(
                document: document,
                paperSize: paperSize,
                job: PrintJobDraft(
                  branchId: 'branch-1',
                  documentType: document.documentType,
                  paperSize: paperSize,
                  payload: const {},
                ),
                dispatchPayload: const {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }

    testWidgets('renderiza el A4 sin overflow y sin símbolo de moneda',
        (tester) async {
      await pumpPreview(tester, buildDocument());

      expect(find.text('33,000.00'), findsOneWidget);
      expect(find.textContaining(r'RD$'), findsNothing);
      // Número de documento y NCF salieron del encabezado, siguen impresos.
      expect(find.text('FA-000005'), findsOneWidget);
      expect(find.text('NCF: B0200000003'), findsOneWidget);
    });

    testWidgets('el A4 muestra los IMEIs, no solo el ticket', (tester) async {
      // Reportado: la misma factura sacaba los IMEIs en la térmica pero no en
      // la A4, porque la A4 dibujaba solo el primer renglón de la descripción.
      await pumpPreview(tester, buildDocument(withImei: true));

      expect(find.text('Bomba Iberia de jacuzzi 2 hp 110v'), findsOneWidget);
      expect(find.text('IMEI: '), findsOneWidget);
      // Cada equipo en su propio renglón: la etiqueta una sola vez y los
      // códigos completos, sin comas ni cortes a la mitad.
      for (final imei in const [
        '238120938129',
        '351234567890',
        '768779909012',
      ]) {
        expect(find.text(imei), findsOneWidget);
      }
      expect(find.textContaining('238120938129, '), findsNothing);
    });

    testWidgets('el ticket también lista un IMEI por renglón', (tester) async {
      await pumpPreview(
        tester,
        buildDocument(withImei: true),
        paperSize: PrintPaperSize.thermal80mm,
      );

      expect(find.text('IMEI: '), findsOneWidget);
      expect(find.text('351234567890'), findsOneWidget);
    });

    testWidgets('el ticket también imprime la observación', (tester) async {
      // Reportado: la observación de Configuración (garantía, devoluciones)
      // solo salía en la factura grande.
      await pumpPreview(
        tester,
        buildDocument(),
        paperSize: PrintPaperSize.thermal80mm,
      );

      expect(find.text('OBSERVACIÓN:'), findsOneWidget);
      expect(
        find.text('Garantía de 1 año en bomba, filtro y calentador.'),
        findsOneWidget,
      );
    });

    testWidgets('sin descuentos no imprime la columna %DESC', (tester) async {
      await pumpPreview(tester, buildDocument());

      expect(find.text('%DESC'), findsNothing);
    });

    testWidgets('rotula la primera columna según lo que se factura',
        (tester) async {
      await pumpPreview(tester, buildDocument(isService: false));
      expect(find.text('PRODUCTO'), findsOneWidget);

      await pumpPreview(tester, buildDocument(isService: true));
      expect(find.text('SERVICIO'), findsOneWidget);

      // Mixto → el rótulo de siempre.
      await pumpPreview(
        tester,
        buildDocument(isService: false, secondIsService: true),
      );
      expect(find.text('PRODUCTO/SERVICIO'), findsOneWidget);

      // Sin dato (gasto, recibo de abono) tampoco se inventa.
      await pumpPreview(tester, buildDocument());
      expect(find.text('PRODUCTO/SERVICIO'), findsOneWidget);
    });

    testWidgets('con descuento imprime %DESC en porcentaje', (tester) async {
      await pumpPreview(tester, buildDocument(withDiscount: true));

      expect(find.text('%DESC'), findsOneWidget);
      // 1,500 sobre 15,000 de bruto = 10%.
      expect(find.text('10%'), findsOneWidget);
      // La línea sin descuento queda con guion, no en blanco.
      expect(find.text('-'), findsOneWidget);
    });
  });
}
