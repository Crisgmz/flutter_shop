import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:printing/printing.dart';

import '../../features/printing/data/printing.dart';
import '../../features/settings/presentation/app_settings_providers.dart';
import '../formatters/formatters.dart';
import 'app_snackbar.dart';

class PrintReceiptDialog extends StatelessWidget {
  const PrintReceiptDialog({super.key, required this.printData});

  final PreparedPrintJobData printData;

  /// Con "Impresión directa" (Configuración → Ventas y recibo) el documento
  /// se manda a imprimir sin pasar por la vista previa. Si la ventana de
  /// impresión no llega a abrir, se muestra el cuadro de siempre para que
  /// quede su botón Imprimir.
  static Future<void> show(
    BuildContext context,
    PreparedPrintJobData data,
  ) async {
    final directPrint = ProviderScope.containerOf(context, listen: false)
            .read(appSettingsProvider)
            .valueOrNull
            ?.receiptDirectPrint ??
        false;
    if (directPrint) {
      final printed = await printReceiptDocument(
        context,
        data.document,
        data.paperSize,
        quiet: true,
      );
      if (printed || !context.mounted) return;
    }
    return showDialog(
      context: context,
      builder: (_) => PrintReceiptDialog(printData: data),
    );
  }

  @override
  Widget build(BuildContext context) =>
      ReceiptPreviewDialogBody(printData: printData);
}

/// Cuerpo del cuadro de vista previa: selector Ticket/A4, el papel dibujado y
/// los botones Cerrar/Imprimir.
///
/// Vive aparte de [PrintReceiptDialog] porque el POS lo monta como segunda
/// fase del mismo cuadro de cobro (cobrar e imprimir sin abrir y cerrar dos
/// diálogos), en vez de abrir un diálogo nuevo encima.
/// Manda [document] a imprimir (ventana de impresión del navegador o del
/// sistema) en el tamaño [paperSize]. Devuelve true si se abrió y completó.
///
/// Con [quiet] no avisa cuando la ventana no se abrió: lo usa el cobro, que
/// en ese caso muestra la vista previa con su botón Imprimir.
Future<bool> printReceiptDocument(
  BuildContext context,
  PrintDocumentData document,
  PrintPaperSize paperSize, {
  bool quiet = false,
}) async {
  final useThermal = paperSize == PrintPaperSize.thermal80mm;
  try {
    final ok = await Printing.layoutPdf(
      name: document.documentNumber,
      onLayout: (format) => useThermal
          ? const PdfReceiptBuilder().buildThermalBytes(document)
          : const PdfReceiptBuilder().buildBytes(document, pageFormat: format),
    );
    if (!ok && !quiet && context.mounted) {
      AppSnackBar.info(
        context,
        'No se abrió la ventana de impresión. Si tu navegador la bloqueó, '
        'permite las ventanas emergentes para este sitio.',
      );
    }
    return ok;
  } catch (error) {
    if (context.mounted) {
      AppSnackBar.error(context, 'No se pudo imprimir', error);
    }
    return false;
  }
}

/// Vista previa (ticket o A4) de un documento, sin el marco del diálogo. La
/// usa el cobro para mostrar la factura al lado de los pagos.
class ReceiptDocumentPreview extends StatelessWidget {
  const ReceiptDocumentPreview({
    super.key,
    required this.document,
    required this.paperSize,
  });

  final PrintDocumentData document;
  final PrintPaperSize paperSize;

  @override
  Widget build(BuildContext context) {
    return ClipRect(
      child: paperSize == PrintPaperSize.thermal80mm
          ? _ThermalPreview(document: document)
          : _A4Preview(document: document),
    );
  }
}

class ReceiptPreviewDialogBody extends StatefulWidget {
  const ReceiptPreviewDialogBody({
    super.key,
    required this.printData,
    this.initialPaperSize,
  });

  final PreparedPrintJobData printData;

  /// Tamaño con el que abre (default: el del trabajo de impresión).
  final PrintPaperSize? initialPaperSize;

  @override
  State<ReceiptPreviewDialogBody> createState() =>
      _ReceiptPreviewDialogBodyState();
}

class _ReceiptPreviewDialogBodyState extends State<ReceiptPreviewDialogBody> {
  late PrintPaperSize _selectedSize;

  @override
  void initState() {
    super.initState();
    _selectedSize = widget.initialPaperSize ?? widget.printData.paperSize;
  }

  String get _docTitle => switch (widget.printData.document.documentType) {
        PrintDocumentType.quote => 'Cotización',
        PrintDocumentType.fiscalInvoice => 'Factura Fiscal',
        PrintDocumentType.purchaseOrder => 'Orden de compra',
        PrintDocumentType.paymentReceipt => 'Recibo de abono',
        PrintDocumentType.expenseVoucher => 'Comprobante de gasto',
        PrintDocumentType.creditNote =>
          widget.printData.document.refundMethod == 'void'
              ? 'Nota de crédito'
              : 'Devolución',
        _ => 'Recibo de venta',
      };

  /// Disparador del botón Imprimir.
  ///
  /// Importante para Flutter Web: NO hacemos Navigator.pop antes de llamar
  /// a `Printing.layoutPdf`. Antes lo hacíamos y en algunos navegadores
  /// (Chrome/Edge en Windows 10 con el bloqueador de pop-ups activo) el
  /// "user gesture" del click se consideraba consumido por el pop y la
  /// ventana de impresión nunca aparecía — sin error visible.
  ///
  /// Ahora:
  ///   1. Llamamos `layoutPdf` directamente en el callback del click.
  ///   2. Capturamos cualquier excepción y la mostramos con AppSnackBar
  ///      (antes una falla era completamente silenciosa).
  ///   3. Si retorna false (usuario canceló o el navegador bloqueó la
  ///      ventana), mostramos un hint sobre el bloqueador de pop-ups.
  ///   4. Solo cerramos el diálogo si la operación se completó OK.
  Future<void> _onPrintPressed(BuildContext context) async {
    final navigator = Navigator.of(context);
    final ok = await printReceiptDocument(
      context,
      widget.printData.document,
      _selectedSize,
    );
    if (ok && navigator.mounted) navigator.pop();
  }

  @override
  Widget build(BuildContext context) {
    final isThermal = _selectedSize == PrintPaperSize.thermal80mm;

    return AlertDialog(
      titlePadding: const EdgeInsets.fromLTRB(20, 16, 12, 0),
      contentPadding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
      title: Row(
        children: [
          Expanded(
            child: Text(
              'Vista previa · $_docTitle',
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
            ),
          ),
          SegmentedButton<PrintPaperSize>(
            style: SegmentedButton.styleFrom(
              visualDensity: VisualDensity.compact,
              textStyle: const TextStyle(fontSize: 12),
            ),
            segments: const [
              ButtonSegment(
                value: PrintPaperSize.thermal80mm,
                label: Text('Ticket'),
                icon: Icon(Icons.receipt_outlined, size: 14),
              ),
              ButtonSegment(
                value: PrintPaperSize.a4,
                label: Text('A4'),
                icon: Icon(Icons.article_outlined, size: 14),
              ),
            ],
            selected: {_selectedSize},
            onSelectionChanged: (set) =>
                setState(() => _selectedSize = set.first),
          ),
        ],
      ),
      content: SizedBox(
        width: isThermal ? 340 : 620,
        height: 480,
        child: ClipRect(
          child: isThermal
              ? _ThermalPreview(document: widget.printData.document)
              : _A4Preview(document: widget.printData.document),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cerrar'),
        ),
        FilledButton.icon(
          onPressed: () => _onPrintPressed(context),
          icon: const Icon(Icons.print_rounded, size: 18),
          label: const Text('Imprimir'),
        ),
      ],
    );
  }
}

// ── Thermal preview ─────────────────────────────────────────────────────────
//
// Refleja visualmente el PDF que produce `PdfReceiptBuilder.buildThermalBytes`:
// logo + empresa centrada → metadata derecha → "Factura a:" → tabla items →
// totales → código de barras. Lee directamente de `PrintDocumentData` para
// que el preview y el PDF se mantengan en sincronía.

class _ThermalPreview extends StatelessWidget {
  const _ThermalPreview({required this.document});

  final PrintDocumentData document;

  static const _mono = TextStyle(fontFamily: 'monospace', fontSize: 10.5);
  static const _monoBold = TextStyle(
    fontFamily: 'monospace',
    fontSize: 10.5,
    fontWeight: FontWeight.w800,
  );

  @override
  Widget build(BuildContext context) {
    final d = document;
    final customer = d.customer;
    // "Tamaño del texto del recibo": el mismo factor que el ticket impreso,
    // sobre toda la vista previa. Se multiplica por la escala de texto del
    // sistema (medida en el tamaño base de la vista previa) para no pisarla.
    final textScale = thermalTextScale(d.receiptTextSize);
    final systemScale = MediaQuery.textScalerOf(context).scale(10.5) / 10.5;
    return MediaQuery(
      data: MediaQuery.of(context).copyWith(
        textScaler: TextScaler.linear(systemScale * textScale),
      ),
      child: _paper(d, customer, textScale),
    );
  }

  Widget _paper(
    PrintDocumentData d,
    PrintParty? customer,
    double textScale,
  ) {
    return Container(
      color: _kPaperBg,
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(8),
        child: Center(
          child: Container(
            width: 300,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
            color: Colors.white,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Header centrado
                if (d.branch.logoBytes != null) ...[
                  Center(
                    child: Image.memory(
                      Uint8List.fromList(d.branch.logoBytes!),
                      width: 60,
                      height: 60,
                      fit: BoxFit.contain,
                    ),
                  ),
                  const SizedBox(height: 4),
                ],
                Text(
                  d.branch.name.toUpperCase(),
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 13,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                if (_hasText(d.branch.address))
                  Text(
                    d.branch.address!,
                    textAlign: TextAlign.center,
                    style: _mono,
                  ),
                if (_hasText(d.branch.phone))
                  Text(
                    d.branch.phone!,
                    textAlign: TextAlign.center,
                    style: _mono,
                  ),
                if (_hasText(d.branch.taxId))
                  Text(
                    'RNC ${d.branch.taxId}',
                    textAlign: TextAlign.center,
                    style: _mono,
                  ),
                const SizedBox(height: 10),

                // Título del documento: sin esto una cotización o una cuenta
                // guardada se leen como factura.
                const Divider(height: 12, color: _kInkMuted),
                Text(
                  printDocumentTitle(d),
                  textAlign: TextAlign.center,
                  style: _monoBold,
                ),
                const Divider(height: 12, color: _kInkMuted),

                // Fecha derecha
                Align(
                  alignment: Alignment.centerRight,
                  child: Text(formatDateTime(d.issuedAt), style: _mono),
                ),
                const SizedBox(height: 8),

                // Metadata derecha
                _metaRow('Serie y Número:', d.documentNumber),
                if (_hasText(d.cashRegisterName))
                  _metaRow('Caja registradora:', d.cashRegisterName!),
                if (_hasText(d.priceTierLabel))
                  _metaRow('Tipo de precio:', d.priceTierLabel!),
                if (_hasText(d.cashierName))
                  _metaRow('Empleado:', d.cashierName!),
                if (_hasText(d.ncf)) _metaRow('NCF:', d.ncf!),
                if (d.ncfValidUntil != null)
                  _metaRow('NCF válido hasta:', formatDate(d.ncfValidUntil!)),
                if (_hasText(d.receiptTypeLabel))
                  _metaRow(_receiptTypeRowLabel(d), d.receiptTypeLabel!),
                if (printPendingNcfNotice(d) != null)
                  Text(
                    printPendingNcfNotice(d)!,
                    textAlign: TextAlign.center,
                    style: _monoBold,
                  ),
                const SizedBox(height: 10),

                // Cliente
                if (customer != null) ...[
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(_customerBlockTitle(d), style: _monoBold),
                  ),
                  const SizedBox(height: 2),
                  Text('Cliente: ${customer.name}', style: _mono),
                  if (_hasText(customer.address))
                    Text('Dirección : ${customer.address}', style: _mono),
                  if (_hasText(customer.document))
                    Text('Doc: ${customer.document}', style: _mono),
                  if (_hasText(customer.phone))
                    Text('Teléfono : ${customer.phone}', style: _mono),
                  const SizedBox(height: 10),
                ],

                // Tabla items
                if (textScale > 1) _stackedItems(d) else _itemsTable(d),
                const SizedBox(height: 10),

                // Totales
                _totals(d, valueWidth: 90 * textScale),

                if (_hasText(d.notes)) ...[
                  const SizedBox(height: 8),
                  Text(
                    'Notas: ${d.notes}',
                    style: TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 9.5,
                      color: Colors.grey.shade700,
                    ),
                  ),
                ],
                // Observación de Configuración, igual que el ticket impreso.
                if (_hasText(d.observation)) ...[
                  const Divider(height: 16, color: _kInkMuted),
                  const Text('OBSERVACIÓN:', style: _monoBold),
                  const SizedBox(height: 2),
                  Text(d.observation!, style: _mono),
                ],
                if (_hasText(d.footerMessage)) ...[
                  const SizedBox(height: 12),
                  Text(
                    d.footerMessage!,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 10,
                      fontStyle: FontStyle.italic,
                      color: Colors.grey.shade700,
                    ),
                  ),
                ],
                if (d.showBarcode) ...[
                  const SizedBox(height: 14),
                  Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 8),
                      decoration: BoxDecoration(
                        border: Border.all(color: Colors.grey.shade300),
                      ),
                      child: Column(
                        children: [
                          // Representación visual sencilla del barcode
                          // (en el PDF real se usa Code128).
                          SizedBox(
                            width: 180,
                            height: 30,
                            child: Row(
                              children: [
                                for (var i = 0; i < d.documentNumber.length; i++)
                                  Expanded(
                                    child: Container(
                                      color: d.documentNumber.codeUnitAt(i)
                                                  .isOdd
                                          ? Colors.black
                                          : Colors.white,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(d.documentNumber, style: _mono),
                        ],
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _metaRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          Text(label, style: _monoBold),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              value,
              textAlign: TextAlign.right,
              style: _mono,
            ),
          ),
        ],
      ),
    );
  }

  /// Columnas de la tabla de artículos. Cada artículo es su propia tabla con
  /// estas medidas (alineadas de arriba abajo), y debajo van el código y los
  /// IMEIs a todo lo ancho, igual que en el ticket impreso.
  static const _itemColumns = <int, TableColumnWidth>{
    0: FlexColumnWidth(5),
    1: FixedColumnWidth(56),
    2: FixedColumnWidth(38),
    3: FixedColumnWidth(60),
  };

  Widget _itemsTable(PrintDocumentData d) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Table(
          columnWidths: _itemColumns,
          children: [
            TableRow(
              decoration: BoxDecoration(
                border: Border(
                  bottom: BorderSide(color: Colors.grey.shade400, width: 0.6),
                ),
              ),
              children: const [
                _Cell('Nombre', style: _monoBold),
                _Cell(
                  'Precio',
                  style: _monoBold,
                  align: Alignment.centerRight,
                  fit: true,
                ),
                _Cell(
                  'Cant.',
                  style: _monoBold,
                  align: Alignment.center,
                  fit: true,
                ),
                _Cell(
                  'Total',
                  style: _monoBold,
                  align: Alignment.centerRight,
                  fit: true,
                ),
              ],
            ),
          ],
        ),
        for (final item in d.items) ...[
          Table(
            columnWidths: _itemColumns,
            defaultVerticalAlignment: TableCellVerticalAlignment.top,
            children: [
              TableRow(
                children: [
                  _Cell(item.description, style: _mono),
                  _Cell(
                    moneyPlain(item.unitPrice),
                    style: _mono,
                    align: Alignment.centerRight,
                    fit: true,
                  ),
                  _Cell(
                    _qtyLabel(item.quantity),
                    style: _mono,
                    align: Alignment.center,
                    fit: true,
                  ),
                  _Cell(
                    moneyPlain(item.lineTotal),
                    style: _mono,
                    align: Alignment.centerRight,
                    fit: true,
                  ),
                ],
              ),
            ],
          ),
          if (_ThermalItemDetails.applies(item, showCode: d.showItemCode))
            _ThermalItemDetails(
              item: item,
              style: _mono,
              showCode: d.showItemCode,
            ),
        ],
      ],
    );
  }

  /// Artículos en dos renglones (letra normal y grande), como el ticket:
  ///
  ///     Nombre del artículo
  ///     Cód: 7501234567890
  ///       2 x 150.00                 300.00
  Widget _stackedItems(PrintDocumentData d) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.only(bottom: 2),
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(color: Colors.grey.shade400, width: 0.6),
            ),
          ),
          child: const Row(
            children: [
              Expanded(child: Text('Artículo', style: _monoBold)),
              Text('Total', style: _monoBold),
            ],
          ),
        ),
        for (final item in d.items)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(item.description, style: _mono),
                if (_ThermalItemDetails.applies(item, showCode: d.showItemCode))
                  _ThermalItemDetails(
                    item: item,
                    style: _mono,
                    showCode: d.showItemCode,
                    padding: EdgeInsets.zero,
                  ),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '  ${_qtyLabel(item.quantity)} x '
                        '${moneyPlain(item.unitPrice)}',
                        style: _mono,
                      ),
                    ),
                    Text(moneyPlain(item.lineTotal), style: _mono),
                  ],
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _totals(PrintDocumentData d, {double valueWidth = 90}) {
    Widget line(String label, String value, {bool bold = false}) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 1),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            Text(label, style: bold ? _monoBold : _mono),
            const SizedBox(width: 12),
            SizedBox(
              width: valueWidth,
              child: Text(
                value,
                textAlign: TextAlign.right,
                style: bold ? _monoBold : _mono,
              ),
            ),
          ],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        line('Subtotal', moneyPlain(d.totals.subtotal)),
        if (d.totals.cardSurcharge > 0)
          line('Recargo Tarjeta', moneyPlain(d.totals.cardSurcharge)),
        if (d.totals.discount > 0)
          line('Descuento', '-${moneyPlain(d.totals.discount)}'),
        if (d.totals.serviceCharge > 0)
          line('Servicio', moneyPlain(d.totals.serviceCharge)),
        if (d.totals.tax > 0) line('ITBIS', moneyPlain(d.totals.tax)),
        line('Total', moneyPlain(d.totals.total), bold: true),
        if (d.changeAmount != null && d.changeAmount! >= 0)
          line('Cambio', moneyPlain(d.changeAmount!)),
        if (d.totals.balance > 0)
          line('Pendiente', moneyPlain(d.totals.balance), bold: true),
        for (final payment in d.payments)
          line(payment.method, moneyPlain(payment.amount)),
      ],
    );
  }
}

class _Cell extends StatelessWidget {
  const _Cell(
    this.text, {
    required this.style,
    this.align = Alignment.centerLeft,
    this.fit = false,
  });

  final String text;
  final TextStyle style;
  final Alignment align;

  /// Un solo renglón, achicado si no cabe: un monto no se parte.
  final bool fit;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 4),
      child: Align(
        alignment: align,
        child: fit && text.trim().isNotEmpty
            ? FittedBox(
                fit: BoxFit.scaleDown,
                alignment: align,
                child: Text(text, style: style, maxLines: 1, softWrap: false),
              )
            : Text(text, style: style),
      ),
    );
  }
}

/// Bloque de IMEIs: la etiqueta a la izquierda y un código por renglón,
/// alineados debajo del primero. Espeja `PdfReceiptBuilder._imeiBlock`.
///
///     IMEI: 234327423942
///           234324324234
class _ImeiBlock extends StatelessWidget {
  const _ImeiBlock({required this.imeis, required this.style});

  final List<String> imeis;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text('IMEI: ', style: style),
        Flexible(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final imei in imeis) Text(imei, style: style),
            ],
          ),
        ),
      ],
    );
  }
}

/// Código ("Mostrar id del artículo") e IMEIs de un artículo, debajo de su
/// fila y a todo lo ancho: en la columna del nombre se partían a la mitad.
class _ThermalItemDetails extends StatelessWidget {
  const _ThermalItemDetails({
    required this.item,
    required this.style,
    required this.showCode,
    this.padding = const EdgeInsets.fromLTRB(4, 0, 4, 4),
  });

  final PrintDocumentItem item;
  final TextStyle style;
  final bool showCode;
  final EdgeInsets padding;

  static String? _code(PrintDocumentItem item, {required bool showCode}) {
    final sku = item.sku?.trim() ?? '';
    return showCode && sku.isNotEmpty ? sku : null;
  }

  static bool applies(PrintDocumentItem item, {required bool showCode}) =>
      item.imeis.isNotEmpty || _code(item, showCode: showCode) != null;

  @override
  Widget build(BuildContext context) {
    final code = _code(item, showCode: showCode);
    final detailStyle = style.copyWith(
      fontSize: (style.fontSize ?? 10.5) - 0.5,
    );
    return Padding(
      padding: padding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (code != null) Text('Cód: $code', style: detailStyle),
          if (item.imeis.isNotEmpty)
            _ImeiBlock(imeis: item.imeis, style: detailStyle),
        ],
      ),
    );
  }
}

// ── A4 preview desde el PDF ──────────────────────────────────────────────────
//
// Dibuja la primera página del mismo PDF que se imprime. Así la vista previa
// nunca se separa del papel, sin mantener una copia del diseño en widgets.

class _PdfPagePreview extends StatefulWidget {
  const _PdfPagePreview({required this.document});

  final PrintDocumentData document;

  @override
  State<_PdfPagePreview> createState() => _PdfPagePreviewState();
}

class _PdfPagePreviewState extends State<_PdfPagePreview> {
  late Future<Uint8List?> _page = _render();

  @override
  void didUpdateWidget(covariant _PdfPagePreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.document, widget.document)) _page = _render();
  }

  Future<Uint8List?> _render() async {
    final bytes = await const PdfReceiptBuilder().buildBytes(widget.document);
    await for (final page in Printing.raster(bytes, pages: const [0], dpi: 120)) {
      return page.toPng();
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      color: _kPaperBg,
      child: FutureBuilder<Uint8List?>(
        future: _page,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          final png = snapshot.data;
          if (snapshot.hasError || png == null) {
            return const Center(
              child: Text('No se pudo mostrar la vista previa.'),
            );
          }
          return SingleChildScrollView(
            padding: const EdgeInsets.all(8),
            child: Image.memory(
              png,
              fit: BoxFit.fitWidth,
              semanticLabel: 'Vista previa de la factura',
            ),
          );
        },
      ),
    );
  }
}

// ── A4 preview ───────────────────────────────────────────────────────────────
//
// Replica en pantalla lo que imprime `PdfReceiptBuilder.buildBytes`: bloque
// fiscal (tipo de comprobante + NCF + vigencia) arriba a la derecha, banda de
// título, datos del cliente, tabla de 7 columnas y — al pie, a la izquierda de
// los totales — datos bancarios y nota legal. Lee de `PrintDocumentData` para
// no desincronizarse del PDF.

class _A4Preview extends StatelessWidget {
  const _A4Preview({required this.document});

  final PrintDocumentData document;

  @override
  Widget build(BuildContext context) {
    // La factura clásica no tiene réplica en widgets: se muestra el PDF real.
    if (usesClassicA4(document)) return _PdfPagePreview(document: document);
    final d = document;
    return Container(
      color: _kPaperBg,
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(8),
        child: Container(
          color: Colors.white,
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _header(d),
              const SizedBox(height: 14),
              _titleBand(d),
              const SizedBox(height: 12),
              _clientBlock(d),
              const SizedBox(height: 12),
              _itemsTable(d),
              const SizedBox(height: 14),
              _bankAndTotal(d),
              if (_hasText(d.notes)) ...[
                const SizedBox(height: 10),
                Text(
                  'Notas: ${d.notes}',
                  style: const TextStyle(fontSize: 10, color: _kInkMuted),
                ),
              ],
              const SizedBox(height: 14),
              _observationBlock(d),
              if (_hasText(d.footerMessage)) ...[
                const SizedBox(height: 10),
                Center(
                  child: Text(
                    d.footerMessage!,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 10,
                      fontStyle: FontStyle.italic,
                      color: _kInkMuted,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// Logo a un lado y los datos de la empresa centrados, igual que el PDF.
  /// `d.logoOnLeft` decide el lado; el costado opuesto reserva un hueco del
  /// mismo ancho para que la empresa quede centrada en la hoja, más un
  /// [_kCompanyNudge] que la separa del logo.
  Widget _header(PrintDocumentData d) {
    final logoSlot = SizedBox(
      width: _kLogoSlotWidth,
      child: d.branch.logoBytes == null
          ? null
          : Align(
              alignment:
                  d.logoOnLeft ? Alignment.topLeft : Alignment.topRight,
              child: Image.memory(
                Uint8List.fromList(d.branch.logoBytes!),
                // Mismo recorte proporcional que el PDF (62 → 54).
                height: 50,
                fit: BoxFit.contain,
              ),
            ),
    );
    final company = Expanded(child: _companyBlock(d));

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: d.logoOnLeft
          ? [
              logoSlot,
              const SizedBox(width: _kCompanyNudge),
              company,
              const SizedBox(width: _kLogoSlotWidth - _kCompanyNudge),
            ]
          : [
              const SizedBox(width: _kLogoSlotWidth - _kCompanyNudge),
              company,
              const SizedBox(width: _kCompanyNudge),
              logoSlot,
            ],
    );
  }

  Widget _companyBlock(PrintDocumentData d) {
    Widget line(
      String text, {
      double fontSize = 10,
      Color? color = _kInkMuted,
      bool bold = false,
    }) {
      return Text(
        text,
        textAlign: TextAlign.center,
        style: TextStyle(
          fontSize: fontSize,
          color: color,
          fontWeight: bold ? FontWeight.w700 : FontWeight.normal,
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Text(
          d.branch.name,
          textAlign: TextAlign.center,
          style: const TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w800,
            color: _kNavy,
          ),
        ),
        const SizedBox(height: 3),
        for (final l in _textLines(d.branch.address)) line(l),
        if (_hasText(d.branch.email)) line(d.branch.email!),
        if (_hasText(d.branch.phone)) line('Teléfono: ${d.branch.phone}'),
        if (_hasText(d.branch.taxId))
          line(
            'RNC: ${d.branch.taxId}',
            fontSize: 10,
            color: null,
            bold: true,
          ),
      ],
    );
  }

  /// Número de documento + tipo de comprobante + NCF, a la derecha del bloque
  /// del cliente.
  Widget _fiscalBlock(PrintDocumentData d) {
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 210),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Text(
            d.documentNumber,
            textAlign: TextAlign.right,
            style: const TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w800,
              color: _kNavy,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            printReceiptHeadline(d),
            textAlign: TextAlign.right,
            style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w700),
          ),
          if (_hasText(d.ncf))
            Text(
              'NCF: ${d.ncf}',
              textAlign: TextAlign.right,
              style: const TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w700,
              ),
            ),
          if (printPendingNcfNotice(d) != null)
            Text(
              printPendingNcfNotice(d)!,
              textAlign: TextAlign.right,
              style: const TextStyle(fontSize: 9, color: _kInkMuted),
            ),
          if (d.ncfValidUntil != null)
            Text(
              'NCF válido hasta ${formatDate(d.ncfValidUntil!)}',
              textAlign: TextAlign.right,
              style: const TextStyle(fontSize: 9, color: _kInkMuted),
            ),
        ],
      ),
    );
  }

  Widget _titleBand(PrintDocumentData d) {
    return Column(
      children: [
        const Divider(height: 1, thickness: 0.8, color: _kHairline),
        const SizedBox(height: 7),
        Text(
          printDocumentTitle(d),
          textAlign: TextAlign.center,
          style: const TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w800,
            color: _kNavy,
            letterSpacing: 0.5,
          ),
        ),
        const SizedBox(height: 7),
        const Divider(height: 1, thickness: 0.8, color: _kHairline),
      ],
    );
  }

  Widget _clientBlock(PrintDocumentData d) {
    final c = d.customer;
    Widget row(String label, String value) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 1.5),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 96,
              child: Text(
                label,
                style: const TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            Expanded(
              child: Text(value, style: const TextStyle(fontSize: 10)),
            ),
          ],
        ),
      );
    }

    // Misma etiqueta que el PDF: RNC salvo que el documento diga cédula/pasaporte.
    final docRaw = (c?.document ?? '').toLowerCase();
    final docLabel = docRaw.contains('céd') || docRaw.contains('ced')
        ? 'Cédula:'
        : docRaw.contains('pasa')
            ? 'Pasaporte:'
            : 'RNC:';

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              row('Cliente:', c?.name ?? 'Consumidor Final'),
              row(docLabel, _docNumberOnly(c?.document) ?? 'N/A'),
              if (_hasText(c?.address)) row('Dirección:', c!.address!),
              if (_hasText(c?.phone)) row('Teléfono:', c!.phone!),
              if (_hasText(c?.email)) row('Email:', c!.email!),
              row('Fecha:', formatDate(d.issuedAt)),
              if (_hasText(d.paymentTermsLabel))
                row('Forma de pago:', d.paymentTermsLabel!),
              if (_hasText(d.referenceNumber)) row('', d.referenceNumber!),
            ],
          ),
        ),
        const SizedBox(width: 12),
        _fiscalBlock(d),
      ],
    );
  }

  /// PRODUCTO/SERVICIO · PRECIO · CANTIDAD · [%DESC] · SUBTOTAL · [ITBIS] ·
  /// VALOR TOTAL, igual que el PDF. SUBTOTAL es la base imponible de la línea.
  Widget _itemsTable(PrintDocumentData d) {
    final showTax = d.showTax;
    // %DESC solo si alguna línea trae descuento, igual que el PDF.
    final showDiscount = d.items.any((it) => it.hasDiscount);

    Widget header(String text, {TextAlign align = TextAlign.left}) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 3),
        child: _oneLine(
          text,
          align: align,
          style: const TextStyle(
            fontSize: 8.5,
            fontWeight: FontWeight.w700,
            color: _kInkMuted,
          ),
        ),
      );
    }

    Widget cell(String text, {TextAlign align = TextAlign.left, bool bold = false}) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 3),
        child: _oneLine(
          text,
          align: align,
          style: TextStyle(
            fontSize: 9.5,
            fontWeight: bold ? FontWeight.w700 : FontWeight.normal,
          ),
        ),
      );
    }

    // La nota de la línea va dentro de la misma celda de la descripción. La
    // descripción no envuelve: se achica para que quede en la misma fila que
    // el precio y la cantidad, igual que el PDF.
    Widget descriptionCell(PrintDocumentItem it) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 3),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _oneLine(
              it.descriptionTitle,
              style: const TextStyle(fontSize: 9.5),
            ),
            if (d.showItemCode && _hasText(it.sku))
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: Text(
                  'Cód: ${it.sku!.trim()}',
                  style: const TextStyle(fontSize: 8),
                ),
              ),
            // Texto extra pegado al nombre: comprobantes viejos, de cuando
            // el IMEI viajaba dentro de la descripción.
            for (final detail in it.descriptionDetails)
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: Text(
                  detail,
                  style: const TextStyle(fontSize: 8, color: _kInkMuted),
                ),
              ),
            if (it.imeis.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: _ImeiBlock(
                  imeis: it.imeis,
                  style: const TextStyle(fontSize: 8, color: _kInkMuted),
                ),
              ),
            if (_hasText(it.notes))
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: _oneLine(
                  it.notes!,
                  style: const TextStyle(
                    fontSize: 8,
                    fontStyle: FontStyle.italic,
                    color: _kInkMuted,
                  ),
                ),
              ),
          ],
        ),
      );
    }

    // Mismas proporciones que el PDF: sin el símbolo de moneda las columnas
    // numéricas se estrecharon y PRODUCTO/SERVICIO se queda con el sobrante,
    // así que al ocultar %DESC o ITBIS la descripción gana ese espacio.
    final numericFlex = <double>[
      1.25, // PRECIO
      1, // CANTIDAD
      if (showDiscount) 1.05, // %DESC
      1.35, // SUBTOTAL
      if (showTax) 1.2, // ITBIS
      1.45, // VALOR TOTAL
    ];
    final columnWidths = <int, TableColumnWidth>{
      0: const FlexColumnWidth(4.2),
      for (var i = 0; i < numericFlex.length; i++)
        i + 1: FlexColumnWidth(numericFlex[i]),
    };

    return Table(
      columnWidths: columnWidths,
      defaultVerticalAlignment: TableCellVerticalAlignment.top,
      children: [
        TableRow(
          decoration: const BoxDecoration(
            border: Border(
              top: BorderSide(color: _kInkMuted, width: 0.8),
              bottom: BorderSide(color: _kInkMuted, width: 0.8),
            ),
          ),
          children: [
            header(printItemsColumnLabel(d.items)),
            header('PRECIO', align: TextAlign.right),
            header('CANTIDAD', align: TextAlign.center),
            if (showDiscount) header('%DESC', align: TextAlign.right),
            header('SUBTOTAL', align: TextAlign.right),
            if (showTax) header('ITBIS', align: TextAlign.right),
            header('VALOR TOTAL', align: TextAlign.right),
          ],
        ),
        for (final it in d.items)
          TableRow(
            decoration: const BoxDecoration(
              border: Border(
                bottom: BorderSide(color: _kHairline, width: 0.5),
              ),
            ),
            children: [
              descriptionCell(it),
              cell(moneyPlain(it.unitPrice), align: TextAlign.right),
              cell(_qtyLabel(it.quantity), align: TextAlign.center),
              if (showDiscount)
                cell(
                  it.hasDiscount ? _percentLabel(it.discountPercent) : '-',
                  align: TextAlign.right,
                ),
              cell(moneyPlain(it.lineSubtotal), align: TextAlign.right),
              if (showTax)
                cell(
                  it.lineTax > 0.0049 ? moneyPlain(it.lineTax) : '-',
                  align: TextAlign.right,
                ),
              cell(moneyPlain(it.lineTotal), align: TextAlign.right, bold: true),
            ],
          ),
      ],
    );
  }

  /// Banco + nota legal (izquierda) y totales con "TOTAL A PAGAR" (derecha).
  Widget _bankAndTotal(PrintDocumentData d) {
    final bankLines = _textLines(d.branch.bankInfo);
    final legalLines = _textLines(d.legalFooterText).take(8).toList();
    final legalTitle = d.documentType == PrintDocumentType.quote
        ? 'Términos y condiciones:'
        : 'Nota:';
    final showBreakdown = (d.showTax && d.totals.tax > 0.0049) ||
        d.totals.discount > 0.0049 ||
        d.totals.serviceCharge > 0.0049 ||
        d.totals.cardSurcharge > 0.0049;

    Widget miniTotal(String label, String value) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 1),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '$label:',
              style: const TextStyle(fontSize: 10, color: _kInkMuted),
            ),
            const SizedBox(width: 8),
            Text(value, style: const TextStyle(fontSize: 10)),
          ],
        ),
      );
    }

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final line in bankLines)
                Text(
                  line,
                  style: const TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    color: _kInkMuted,
                  ),
                ),
              if (legalLines.isNotEmpty) ...[
                SizedBox(height: bankLines.isEmpty ? 0 : 8),
                Text(
                  legalTitle,
                  style: const TextStyle(
                    fontSize: 9,
                    fontWeight: FontWeight.w700,
                    color: _kInkMuted,
                  ),
                ),
                for (final line in legalLines)
                  Text(
                    line,
                    style: const TextStyle(fontSize: 9, color: _kInkMuted),
                  ),
              ],
            ],
          ),
        ),
        const SizedBox(width: 16),
        Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            if (showBreakdown) ...[
              miniTotal('Subtotal', moneyPlain(d.totals.subtotal)),
              if (d.totals.cardSurcharge > 0.0049)
                miniTotal(
                  'Recargo Tarjeta',
                  moneyPlain(d.totals.cardSurcharge),
                ),
              if (d.totals.discount > 0.0049)
                miniTotal('Descuento', '-${moneyPlain(d.totals.discount)}'),
              if (d.totals.serviceCharge > 0.0049)
                miniTotal('Ley / Servicio', moneyPlain(d.totals.serviceCharge)),
              if (d.showTax && d.totals.tax > 0.0049)
                miniTotal('ITBIS', moneyPlain(d.totals.tax)),
              const SizedBox(height: 3),
            ],
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'TOTAL A\nPAGAR',
                  textAlign: TextAlign.right,
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    color: _kInkMuted,
                  ),
                ),
                const SizedBox(width: 12),
                Text(
                  moneyPlain(d.totals.total),
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w800,
                    color: _kRed,
                  ),
                ),
              ],
            ),
            if (d.totals.balance > 0.0049)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: miniTotal('Balance pendiente', moneyPlain(d.totals.balance)),
              ),
          ],
        ),
      ],
    );
  }

  Widget _observationBlock(PrintDocumentData d) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_hasText(d.branch.signatoryName)) ...[
          Center(
            child: Column(
              children: [
                Container(
                  width: 220,
                  decoration: const BoxDecoration(
                    border: Border(
                      top: BorderSide(color: _kHairline, width: 0.8),
                    ),
                  ),
                  padding: const EdgeInsets.only(top: 3),
                  child: Text(
                    d.branch.signatoryName!,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 10,
                      fontStyle: FontStyle.italic,
                    ),
                  ),
                ),
                if (_hasText(d.branch.signatoryTitle))
                  Text(
                    d.branch.signatoryTitle!,
                    style: const TextStyle(fontSize: 9, color: _kInkMuted),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 12),
        ],
        const Text(
          'OBSERVACIÓN:',
          style: TextStyle(fontSize: 9, fontWeight: FontWeight.w700),
        ),
        if (_hasText(d.observation))
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              d.observation!,
              style: const TextStyle(fontSize: 9, color: _kInkMuted),
            ),
          ),
      ],
    );
  }
}

// ── Helpers compartidos por las dos vistas previas ───────────────────────────
//
// Tintas del papel: son las mismas que usa `PdfReceiptBuilder` al imprimir, no
// colores de tema — la hoja se ve igual en claro y en oscuro.
const Color _kPaperBg = Color(0xFFF8FAFC);
const Color _kNavy = Color(0xFF1B3A6B);
const Color _kRed = Color(0xFFC0202A);
const Color _kInkMuted = Color(0xFF64748B);
const Color _kHairline = Color(0xFFCBD5E1);

/// Ancho del hueco que reservan los dos costados del encabezado: el logo ocupa
/// uno y el otro queda vacío, de modo que los datos de la empresa queden
/// centrados en la hoja sin importar de qué lado esté el logo.
const double _kLogoSlotWidth = 96;

/// Empujón del bloque de la empresa hacia el lado contrario al logo (mismo
/// valor que el PDF, para que la vista previa y lo impreso coincidan).
const double _kCompanyNudge = 20;

/// Porcentaje de descuento como se imprime en la columna %DESC: sin decimales
/// cuando es redondo (`10%`) y con hasta dos cuando no (`12.5%`).
String _percentLabel(double value) {
  final rounded = (value * 100).roundToDouble() / 100;
  if (rounded == rounded.roundToDouble()) {
    return '${rounded.toStringAsFixed(0)}%';
  }
  final text = rounded.toStringAsFixed(2);
  return '${text.endsWith('0') ? text.substring(0, text.length - 1) : text}%';
}

/// Texto que nunca envuelve: se dibuja en un solo renglón y, si no cabe, se
/// achica en vez de bajar a una segunda línea. Mantiene nombre, precio y
/// cantidad del producto en la misma fila, igual que el PDF.
///
/// El `Align` externo es necesario: dentro de una celda de `Table` las
/// restricciones traen el ancho fijo, y un `FittedBox` con ancho mínimo igual
/// al máximo estiraría la altura de la fila. `Align` las afloja.
Widget _oneLine(
  String text, {
  required TextStyle style,
  TextAlign align = TextAlign.left,
}) {
  final alignment = switch (align) {
    TextAlign.right || TextAlign.end => Alignment.centerRight,
    TextAlign.center => Alignment.center,
    _ => Alignment.centerLeft,
  };
  if (text.trim().isEmpty) {
    return Align(alignment: alignment, child: Text(text, style: style));
  }
  return Align(
    alignment: alignment,
    child: FittedBox(
      fit: BoxFit.scaleDown,
      alignment: alignment,
      child: Text(text, style: style, maxLines: 1, softWrap: false),
    ),
  );
}

bool _hasText(String? value) => value != null && value.trim().isNotEmpty;

/// Una cotización o una cuenta guardada no entregan el comprobante que rotula
/// esa fila: se emitirá después. Espeja el rótulo del ticket impreso.
String _receiptTypeRowLabel(PrintDocumentData d) =>
    d.documentType == PrintDocumentType.quote || d.isPendingAccount
        ? 'Se facturará como:'
        : 'Tipo comprobante:';

String _customerBlockTitle(PrintDocumentData d) =>
    d.documentType == PrintDocumentType.quote || d.isPendingAccount
        ? 'Datos del cliente:'
        : 'Factura a:';

List<String> _textLines(String? text) {
  if (text == null) return const [];
  return text
      .split('\n')
      .map((l) => l.trim())
      .where((l) => l.isNotEmpty)
      .toList(growable: false);
}

/// Quita el prefijo "RNC:"/"CÉDULA:" del documento del cliente.
String? _docNumberOnly(String? doc) {
  if (!_hasText(doc)) return null;
  final idx = doc!.indexOf(':');
  return idx >= 0 ? doc.substring(idx + 1).trim() : doc.trim();
}

String _qtyLabel(double value) {
  if (value == value.roundToDouble()) return value.toStringAsFixed(0);
  return value.toStringAsFixed(2);
}
