import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../../shared/formatters/formatters.dart';
import 'cash_register_repository.dart';
import '../../../core/config/env.dart';

/// Genera el PDF del cierre de caja en formato térmico (rollo continuo).
/// Soporta dos anchos: 58mm y 80mm.
class CashClosurePdfBuilder {
  const CashClosurePdfBuilder();

  Future<Uint8List> build({
    required CashSessionEntity session,
    required CashClosureReport report,
    required double widthMm,
    String? branchName,
    String? branchAddress,
    String? branchPhone,
    String? branchTaxId,
    bool includeReconciliation = true,
    bool includeSalesDetail = true,
  }) async {
    final doc = pw.Document(
      title: 'Cierre de caja ${session.id.substring(0, 8)}',
      author: branchName ?? Env.appName,
    );

    final format = PdfPageFormat(
      widthMm * PdfPageFormat.mm,
      double.infinity,
      marginAll: 6 * PdfPageFormat.mm,
    );

    final isNarrow = widthMm <= 60;

    doc.addPage(
      pw.Page(
        pageFormat: format,
        build: (context) => _content(
          session: session,
          report: report,
          isNarrow: isNarrow,
          branchName: branchName,
          branchAddress: branchAddress,
          branchPhone: branchPhone,
          branchTaxId: branchTaxId,
          includeReconciliation: includeReconciliation,
          includeSalesDetail: includeSalesDetail,
        ),
      ),
    );

    return doc.save();
  }

  pw.Widget _content({
    required CashSessionEntity session,
    required CashClosureReport report,
    required bool isNarrow,
    String? branchName,
    String? branchAddress,
    String? branchPhone,
    String? branchTaxId,
    bool includeReconciliation = true,
    bool includeSalesDetail = true,
  }) {
    final metrics = report.metrics;
    final movements = report.movements;
    final baseFont = isNarrow ? 8.0 : 9.0;
    final titleFont = isNarrow ? 10.0 : 12.0;
    final emphasizedFont = isNarrow ? 9.5 : 11.0;
    final detailFont = isNarrow ? baseFont - 1 : baseFont;

    final expectedCash =
        metrics.expectedCashFromOpening(session.openingAmount);
    final diff = session.differenceAmount;

    return pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.stretch,
      children: [
        if (branchName != null && branchName.trim().isNotEmpty)
          pw.Center(
            child: pw.Text(
              branchName.trim(),
              style: pw.TextStyle(
                fontSize: titleFont,
                fontWeight: pw.FontWeight.bold,
              ),
            ),
          ),
        if (branchAddress != null && branchAddress.trim().isNotEmpty)
          pw.Center(
            child: pw.Text(
              branchAddress.trim(),
              style: pw.TextStyle(fontSize: baseFont),
              textAlign: pw.TextAlign.center,
            ),
          ),
        if (branchPhone != null && branchPhone.trim().isNotEmpty)
          pw.Center(
            child: pw.Text(
              'Tel: ${branchPhone.trim()}',
              style: pw.TextStyle(fontSize: baseFont),
            ),
          ),
        if (branchTaxId != null && branchTaxId.trim().isNotEmpty)
          pw.Center(
            child: pw.Text(
              'RNC: ${branchTaxId.trim()}',
              style: pw.TextStyle(fontSize: baseFont),
            ),
          ),
        pw.SizedBox(height: 4),
        _divider(),
        pw.Center(
          child: pw.Text(
            'CIERRE DE CAJA',
            style: pw.TextStyle(
              fontSize: titleFont,
              fontWeight: pw.FontWeight.bold,
            ),
          ),
        ),
        _divider(),
        if (report.registerName case final caja?
            when caja.trim().isNotEmpty)
          _kv('Caja:', caja.trim(), baseFont: baseFont),
        _kv('Sesion:', session.id.substring(0, 8).toUpperCase(),
            baseFont: baseFont),
        _kv('Estado:', session.isOpen ? 'Abierta' : 'Cerrada',
            baseFont: baseFont),
        // Quien trabajo el turno, no quien imprime: en una caja compartida
        // la sesion la abre uno y la puede cerrar otro.
        _kv('Apertura:', formatDateTime(session.openedAt), baseFont: baseFont),
        _kv('Abrio:', report.nameOf(session.openedBy), baseFont: baseFont),
        if (session.closedAt != null) ...[
          _kv('Cierre:', formatDateTime(session.closedAt!),
              baseFont: baseFont),
          _kv('Cerro:', report.nameOf(session.closedBy), baseFont: baseFont),
        ],
        _divider(),
        // Mismo orden y mismas lineas que el modal de detalle. Las etiquetas
        // van SIN tildes: el documento usa la Helvetica por defecto de `pdf`.
        //
        // Sin `includeReconciliation` queda solo lo que el cajero declaro y
        // con lo que abrio: el cuadre (esperado, diferencia y desglose por
        // metodo) es justamente lo que el cierre a ciegas le oculta.
        _kv('Apertura', money(session.openingAmount), baseFont: baseFont),
        if (includeReconciliation) ...[
          _kv('Total de venta', money(metrics.salesTotal), baseFont: baseFont),
          _kv('Ingreso efectivo', money(metrics.cashIncome),
              baseFont: baseFont),
          _kv('Transferencia', money(metrics.transferPayments),
              baseFont: baseFont),
          _kv('Tarjeta', money(metrics.cardPayments), baseFont: baseFont),
          _kv('Credito', money(metrics.creditGenerated), baseFont: baseFont),
          _kv('Otro', money(metrics.otherPayments), baseFont: baseFont),
          if (metrics.creditNotePayments > 0)
            _kv('Nota de credito', money(metrics.creditNotePayments),
                baseFont: baseFont),
          _kv('Gastos', money(metrics.totalExpenses), baseFont: baseFont),
          _kv('  En efectivo', money(metrics.cashExpenses),
              baseFont: baseFont),
          _divider(),
          _kv('Efectivo sacado de caja', money(metrics.cashWithdrawnForChange),
              baseFont: baseFont),
          _kv('Devoluciones', money(metrics.cashRefunds), baseFont: baseFont),
          // Movimientos manuales del turno: suman/restan al esperado.
          _kv('Efectivo agregado', money(metrics.cashDeposits),
              baseFont: baseFont),
          _kv('Sangrias', money(metrics.cashWithdrawals), baseFont: baseFont),
          if (metrics.cashAdjustments != 0)
            _kv('Ajustes de caja', money(metrics.cashAdjustments),
                baseFont: baseFont),
          _kv('Esperado en caja', money(expectedCash),
              baseFont: emphasizedFont, bold: true),
        ],
        if (session.closingAmount != null)
          _kv('Conteo cierre', money(session.closingAmount!),
              baseFont: emphasizedFont, bold: true),
        if (includeReconciliation && diff != null)
          _kv(
            'Diferencia',
            money(diff),
            baseFont: emphasizedFont,
            bold: true,
            rightColor: diff < 0 ? PdfColors.red700 : PdfColors.green700,
          ),
        if (includeReconciliation && metrics.byCashier.isNotEmpty) ...[
          pw.SizedBox(height: 4),
          _divider(),
          pw.Text(
            'POR CAJERO',
            style: pw.TextStyle(
              fontSize: baseFont,
              fontWeight: pw.FontWeight.bold,
            ),
          ),
          pw.SizedBox(height: 2),
          for (final c in metrics.byCashier) ...[
            _kv(
              '${report.nameOf(c.userId)} (${c.salesCount})',
              money(c.salesTotal),
              baseFont: baseFont,
              bold: true,
            ),
            _kv('  Ingreso efectivo', money(c.cashIncome), baseFont: baseFont),
          ],
        ],
        // Cada venta del turno con su hora y forma de pago, el resumen por
        // método y el total (= "Total de venta"), como el modelo que mandó el
        // cliente. Va con el cuadre: con la lista se saca el esperado.
        // Sin [includeSalesDetail] (se elige al imprimir) sale el resumen por
        // método y el total, sin la lista venta por venta.
        if (includeReconciliation && metrics.sales.isNotEmpty) ...[
          pw.SizedBox(height: 4),
          _divider(),
          if (includeSalesDetail) ...[
            pw.Center(
              child: pw.Text(
                'DETALLE DE VENTAS DEL DIA',
                style: pw.TextStyle(
                  fontSize: baseFont,
                  fontWeight: pw.FontWeight.bold,
                ),
              ),
            ),
            pw.SizedBox(height: 2),
            _salesDetail(
              metrics.sales,
              baseFont: detailFont,
              isNarrow: isNarrow,
            ),
            _divider(),
          ],
          pw.Center(
            child: pw.Text(
              isNarrow ? 'RESUMEN POR METODO' : 'RESUMEN POR METODO DE PAGO',
              style: pw.TextStyle(
                fontSize: baseFont,
                fontWeight: pw.FontWeight.bold,
              ),
            ),
          ),
          for (final entry in salesTotalsByMethod(metrics.sales).entries)
            _kv(
              paymentMethodLabel(entry.key),
              moneyPlain(entry.value),
              baseFont: baseFont,
            ),
          _kv('Cantidad de ventas', qty(metrics.sales.length),
              baseFont: baseFont),
          _divider(),
          _kv(
            'TOTAL DEL DIA',
            moneyPlain(metrics.sales.fold<double>(0, (s, v) => s + v.total)),
            baseFont: emphasizedFont,
            bold: true,
          ),
        ],
        if (includeReconciliation && movements.isNotEmpty) ...[
          pw.SizedBox(height: 4),
          _divider(),
          pw.Text(
            'MOVIMIENTOS',
            style: pw.TextStyle(
              fontSize: baseFont,
              fontWeight: pw.FontWeight.bold,
            ),
          ),
          pw.SizedBox(height: 2),
          for (final mv in movements)
            pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.stretch,
              children: [
                _kv(
                  mv.typeLabel,
                  money(mv.signedAmount),
                  baseFont: baseFont,
                  rightColor:
                      mv.signedAmount < 0 ? PdfColors.red700 : null,
                ),
                if (mv.reason != null && mv.reason!.trim().isNotEmpty)
                  pw.Text(
                    '  ${mv.reason!.trim()}',
                    style: pw.TextStyle(
                      fontSize: baseFont - 1,
                      color: PdfColors.grey700,
                    ),
                  ),
              ],
            ),
        ],
        if (session.notes != null && session.notes!.trim().isNotEmpty) ...[
          pw.SizedBox(height: 4),
          _divider(),
          pw.Text(
            'Notas',
            style: pw.TextStyle(
              fontSize: baseFont,
              fontWeight: pw.FontWeight.bold,
            ),
          ),
          pw.Text(
            session.notes!.trim(),
            style: pw.TextStyle(fontSize: baseFont),
          ),
        ],
        pw.SizedBox(height: 10),
        _divider(),
        pw.SizedBox(height: 16),
        pw.Center(
          child: pw.Text(
            '_____________________',
            style: pw.TextStyle(fontSize: baseFont),
          ),
        ),
        pw.Center(
          child: pw.Text(
            'Firma cajero',
            style: pw.TextStyle(fontSize: baseFont),
          ),
        ),
        pw.SizedBox(height: 6),
        pw.Center(
          child: pw.Text(
            'Generado: ${formatDateTime(DateTime.now())}',
            style: pw.TextStyle(
              fontSize: baseFont - 1,
              color: PdfColors.grey600,
            ),
          ),
        ),
      ],
    );
  }

  /// Ticket de EFECTIVO CONTADO: el desglose por denominación que declara el
  /// cajero al cerrar, con su total y las líneas de firma.
  ///
  /// Es lo único que puede imprimir un cajero sin permiso de cuadre — a
  /// propósito no lleva esperado, diferencia ni totales por método de pago: si
  /// los llevara, el cierre a ciegas dejaría de serlo.
  Future<Uint8List> buildCashCountBreakdown({
    required Map<int, int> denominations,
    required double countedTotal,
    required double widthMm,
    DateTime? openedAt,
    DateTime? closedAt,
    String? branchName,
    String? branchAddress,
    String? branchPhone,
    String? branchTaxId,
    String? cashierName,
    String? notes,
  }) async {
    final doc = pw.Document(
      title: 'Efectivo contado',
      author: branchName ?? Env.appName,
    );

    final isNarrow = widthMm <= 60;
    final baseFont = isNarrow ? 8.0 : 9.0;
    final titleFont = isNarrow ? 10.0 : 12.0;
    final emphasizedFont = isNarrow ? 9.5 : 11.0;

    // Denominaciones de mayor a menor, como el conteo en papel.
    final rows = denominations.entries.where((e) => e.value > 0).toList()
      ..sort((a, b) => b.key.compareTo(a.key));

    doc.addPage(
      pw.Page(
        pageFormat: PdfPageFormat(
          widthMm * PdfPageFormat.mm,
          double.infinity,
          marginAll: 6 * PdfPageFormat.mm,
        ),
        build: (context) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.stretch,
          children: [
            if (branchName != null && branchName.trim().isNotEmpty)
              pw.Center(
                child: pw.Text(
                  branchName.trim(),
                  style: pw.TextStyle(
                    fontSize: titleFont,
                    fontWeight: pw.FontWeight.bold,
                  ),
                ),
              ),
            if (branchAddress != null && branchAddress.trim().isNotEmpty)
              pw.Center(
                child: pw.Text(
                  branchAddress.trim(),
                  style: pw.TextStyle(fontSize: baseFont),
                  textAlign: pw.TextAlign.center,
                ),
              ),
            if (branchPhone != null && branchPhone.trim().isNotEmpty)
              pw.Center(
                child: pw.Text(
                  'Tel: ${branchPhone.trim()}',
                  style: pw.TextStyle(fontSize: baseFont),
                ),
              ),
            if (branchTaxId != null && branchTaxId.trim().isNotEmpty)
              pw.Center(
                child: pw.Text(
                  'RNC: ${branchTaxId.trim()}',
                  style: pw.TextStyle(fontSize: baseFont),
                ),
              ),
            pw.SizedBox(height: 4),
            _divider(),
            pw.Center(
              child: pw.Text(
                'EFECTIVO CONTADO',
                style: pw.TextStyle(
                  fontSize: titleFont,
                  fontWeight: pw.FontWeight.bold,
                ),
              ),
            ),
            _divider(),
            if (cashierName != null && cashierName.trim().isNotEmpty)
              _kv('Cajero:', cashierName.trim(), baseFont: baseFont),
            if (openedAt != null)
              _kv('Fecha Apertura:', formatDateTime(openedAt),
                  baseFont: baseFont),
            _kv('Fecha Cierre:', formatDateTime(closedAt ?? DateTime.now()),
                baseFont: baseFont),
            _divider(),
            _denomRow('Denom.', 'Cant.', 'Monto',
                baseFont: baseFont, bold: true),
            for (final row in rows)
              _denomRow(
                '${row.key} x',
                '${row.value}',
                money(row.key * row.value.toDouble()),
                baseFont: baseFont,
              ),
            _divider(),
            _kv('TOTAL', money(countedTotal),
                baseFont: emphasizedFont, bold: true),
            if (notes != null && notes.trim().isNotEmpty) ...[
              _divider(),
              pw.Text(
                'Nota: ${notes.trim()}',
                style: pw.TextStyle(fontSize: baseFont),
              ),
            ],
            pw.SizedBox(height: 18),
            pw.Text('Firma Cajero: _______________',
                style: pw.TextStyle(fontSize: baseFont)),
            pw.SizedBox(height: 12),
            pw.Text('Supervisor:   _______________',
                style: pw.TextStyle(fontSize: baseFont)),
            pw.SizedBox(height: 6),
            pw.Center(
              child: pw.Text(
                'Generado: ${formatDateTime(DateTime.now())}',
                style: pw.TextStyle(
                  fontSize: baseFont - 1,
                  color: PdfColors.grey600,
                ),
              ),
            ),
          ],
        ),
      ),
    );

    return doc.save();
  }

  pw.Widget _kv(
    String left,
    String right, {
    required double baseFont,
    bool bold = false,
    PdfColor? rightColor,
  }) {
    return pw.Padding(
      padding: const pw.EdgeInsets.symmetric(vertical: 0.5),
      child: pw.Row(
        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Expanded(
            child: pw.Text(
              left,
              style: pw.TextStyle(
                fontSize: baseFont,
                fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal,
              ),
            ),
          ),
          pw.Text(
            right,
            style: pw.TextStyle(
              fontSize: baseFont,
              fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal,
              color: rightColor,
            ),
          ),
        ],
      ),
    );
  }

  /// Fila de tres columnas (Denom. · Cant. · Monto) con anchos fijos: separar
  /// con espacios no alinea porque la fuente es proporcional.
  pw.Widget _denomRow(
    String denom,
    String qty,
    String amount, {
    required double baseFont,
    bool bold = false,
  }) {
    final style = pw.TextStyle(
      fontSize: baseFont,
      fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal,
    );
    return pw.Padding(
      padding: const pw.EdgeInsets.symmetric(vertical: 0.5),
      child: pw.Row(
        children: [
          pw.Expanded(flex: 3, child: pw.Text(denom, style: style)),
          pw.Expanded(
            flex: 2,
            child: pw.Text(qty, style: style, textAlign: pw.TextAlign.right),
          ),
          pw.Expanded(
            flex: 5,
            child:
                pw.Text(amount, style: style, textAlign: pw.TextAlign.right),
          ),
        ],
      ),
    );
  }

  /// Detalle de ventas: Hora · Factura · Metodo · Monto.
  ///
  /// En 80mm es una tabla: hora, factura y monto a su ancho y el metodo con
  /// el resto, asi las columnas quedan alineadas y nada se parte. En 58mm
  /// las cuatro columnas no caben ("06:00 / PM", "FA-00010 / 1"): cada venta
  /// va en dos renglones, factura y monto arriba, hora y metodo abajo.
  pw.Widget _salesDetail(
    List<CashSessionSale> sales, {
    required double baseFont,
    required bool isNarrow,
  }) {
    final style = pw.TextStyle(fontSize: baseFont);
    final bold = style.copyWith(fontWeight: pw.FontWeight.bold);
    String time(CashSessionSale sale) =>
        sale.soldAt == null ? '' : formatTime(sale.soldAt);

    if (isNarrow) {
      pw.Widget line(String left, String right, pw.TextStyle st) => pw.Row(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Expanded(child: pw.Text(left, style: st)),
              pw.Text(right, style: st),
            ],
          );
      return pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.stretch,
        children: [
          line('Factura', 'Monto', bold),
          pw.Text('Hora - Metodo', style: bold),
          for (final sale in sales)
            pw.Padding(
              padding: const pw.EdgeInsets.only(top: 2),
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.stretch,
                children: [
                  line(sale.saleNumber, moneyPlain(sale.total), style),
                  pw.Text(
                    [time(sale), sale.methodLabel]
                        .where((part) => part.isNotEmpty)
                        .join(' - '),
                    style: style,
                  ),
                ],
              ),
            ),
        ],
      );
    }

    pw.Widget cell(String text, pw.TextStyle st, {bool right = false}) =>
        pw.Padding(
          padding: pw.EdgeInsets.only(
            left: right ? 3 : 0,
            right: right ? 0 : 3,
            top: 0.5,
            bottom: 0.5,
          ),
          child: pw.Text(
            text,
            style: st,
            textAlign: right ? pw.TextAlign.right : pw.TextAlign.left,
          ),
        );
    return pw.Table(
      columnWidths: const {
        0: pw.IntrinsicColumnWidth(),
        1: pw.IntrinsicColumnWidth(),
        2: pw.FlexColumnWidth(),
        3: pw.IntrinsicColumnWidth(),
      },
      children: [
        pw.TableRow(
          children: [
            cell('Hora', bold),
            cell('Factura', bold),
            cell('Metodo', bold),
            cell('Monto', bold, right: true),
          ],
        ),
        for (final sale in sales)
          pw.TableRow(
            children: [
              cell(time(sale), style),
              cell(sale.saleNumber, style),
              cell(sale.methodLabel, style),
              cell(moneyPlain(sale.total), style, right: true),
            ],
          ),
      ],
    );
  }

  pw.Widget _divider() {
    return pw.Padding(
      padding: const pw.EdgeInsets.symmetric(vertical: 2),
      child: pw.Container(
        height: 0.5,
        color: PdfColors.grey400,
      ),
    );
  }
}
