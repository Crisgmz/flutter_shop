import 'dart:io';

import 'package:flutter_app/features/printing/data/pdf_receipt_builder.dart';
import 'package:flutter_app/features/printing/data/printing_models.dart';
import 'package:flutter_test/flutter_test.dart';

/// Texto de los content streams del PDF (descomprimidos): cada palabra sale
/// como `[(palabra)]TJ`.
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

PrintDocumentData _sale({
  String textSize = 'small',
  bool showItemCode = false,
  bool classicA4 = false,
}) => PrintDocumentData(
  documentType: PrintDocumentType.saleReceipt,
  documentNumber: 'FA-000001',
  issuedAt: DateTime(2026, 12, 10),
  branch: const PrintBranchIdentity(name: 'Tienda'),
  receiptTextSize: textSize,
  showItemCode: showItemCode,
  classicA4: classicA4,
  items: const [
    PrintDocumentItem(
      description: 'Cable USB tipo C',
      quantity: 2,
      unitPrice: 150,
      lineSubtotal: 300,
      lineTax: 0,
      lineTotal: 300,
      sku: 'CBL777',
    ),
    // Sin código: no lleva renglón "Cód:".
    PrintDocumentItem(
      description: 'Servicio',
      quantity: 1,
      unitPrice: 100,
      lineSubtotal: 100,
      lineTax: 0,
      lineTotal: 100,
    ),
  ],
  totals: const PrintTotals(subtotal: 400, tax: 0, total: 400, paid: 400),
);

void main() {
  const builder = PdfReceiptBuilder();

  test('factor de letra por "Tamaño del texto del recibo"', () {
    expect(thermalTextScale('small'), 1.0);
    expect(thermalTextScale('normal'), 1.12);
    expect(thermalTextScale('large'), 1.25);
    // Valor desconocido o viejo: el de siempre.
    expect(thermalTextScale(''), 1.0);
  });

  group('código del artículo', () {
    test('apagado: no sale', () async {
      final text = _pdfText(await builder.buildThermalBytes(_sale()));
      expect(text, contains('(Cable)'));
      expect(text, isNot(contains('(CBL777)')));
    });

    test('ticket: sale una sola vez, solo en el artículo que lo tiene',
        () async {
      final text = _pdfText(
        await builder.buildThermalBytes(_sale(showItemCode: true)),
      );
      expect('(CBL777)'.allMatches(text), hasLength(1));
    });

    test('A4 estándar y clásica', () async {
      final standard = _pdfText(
        await builder.buildBytes(_sale(showItemCode: true)),
      );
      final classic = _pdfText(
        await builder.buildBytes(_sale(showItemCode: true, classicA4: true)),
      );
      expect(standard, contains('(CBL777)'));
      expect(classic, contains('CBL777'));
    });
  });

  group('tamaño del texto en el ticket', () {
    test('pequeño usa 8.5 pt; grande, 10.6 pt', () async {
      final small = _pdfText(await builder.buildThermalBytes(_sale()));
      final large = _pdfText(
        await builder.buildThermalBytes(_sale(textSize: 'large')),
      );
      expect(small, contains(' 8.5 Tf'));
      expect(large, isNot(contains(' 8.5 Tf')));
      expect(large, contains(' 10.625 Tf'));
    });

    test('grande: cada artículo en dos renglones, "cant x precio"', () async {
      final large = _pdfText(
        await builder.buildThermalBytes(
          _sale(textSize: 'large', showItemCode: true),
        ),
      );
      expect(large, contains('(Total)'));
      expect(large, contains('[(x)]TJ'));
      expect(large, contains('(CBL777)'));
      // Sin la tabla de columnas.
      expect(large, isNot(contains('(Cant.)')));
    });

    test('normal: también en dos renglones, letra intermedia', () async {
      final normal = _pdfText(
        await builder.buildThermalBytes(_sale(textSize: 'normal')),
      );
      expect(normal, contains('[(x)]TJ'));
      expect(normal, isNot(contains('(Cant.)')));
      expect(normal, contains(' 9.52 Tf'));
    });

    test('pequeño: un precio largo no se parte en dos renglones', () async {
      final data = _sale();
      final big = PrintDocumentData(
        documentType: data.documentType,
        documentNumber: data.documentNumber,
        issuedAt: data.issuedAt,
        branch: data.branch,
        items: const [
          PrintDocumentItem(
            description: 'iPhone 15 Pro Max',
            quantity: 1,
            unitPrice: 132500,
            lineSubtotal: 132500,
            lineTax: 0,
            lineTotal: 132500,
          ),
        ],
        totals: const PrintTotals(
          subtotal: 132500,
          tax: 0,
          total: 132500,
          paid: 132500,
        ),
      );
      final text = _pdfText(await builder.buildThermalBytes(big));
      // Una sola pieza, achicada si hace falta; antes salía "132,500.0" y
      // debajo "0".
      expect(text, contains('(132,500.00)'));
      expect(text, isNot(contains('(132,500.0)')));
    });

    test('pequeño: el IMEI va entero, a todo lo ancho', () async {
      final data = _sale();
      final withImei = PrintDocumentData(
        documentType: data.documentType,
        documentNumber: data.documentNumber,
        issuedAt: data.issuedAt,
        branch: data.branch,
        items: const [
          PrintDocumentItem(
            description: 'iPhone 13 128GB',
            quantity: 1,
            unitPrice: 32500,
            lineSubtotal: 32500,
            lineTax: 0,
            lineTotal: 32500,
            imeis: ['356789012345678', '356789012345679'],
          ),
        ],
        totals: const PrintTotals(
          subtotal: 32500,
          tax: 0,
          total: 32500,
          paid: 32500,
        ),
      );
      final text = _pdfText(await builder.buildThermalBytes(withImei));
      // Antes, en la columna del nombre, salía "35678901" y debajo "2345678".
      expect(text, contains('(356789012345678)'));
      expect(text, contains('(356789012345679)'));
    });

    test('pequeño: la tabla de columnas de siempre', () async {
      final small = _pdfText(await builder.buildThermalBytes(_sale()));
      expect(small, contains('(Cant.)'));
      expect(small, isNot(contains('[(x)]TJ')));
    });
  });
}
