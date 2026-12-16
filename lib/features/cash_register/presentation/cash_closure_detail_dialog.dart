import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:printing/printing.dart';

import '../../../core/theme/tokens.dart';
import '../../../shared/formatters/formatters.dart';
import '../../../shared/widgets/role_gate.dart';
import '../../settings/presentation/app_settings_providers.dart';
import '../../shell/presentation/shell_providers.dart';
import '../data/cash_closure_pdf_builder.dart';
import '../data/cash_register_repository.dart';
import 'cash_closure_email.dart';
import 'cash_register_providers.dart';
import 'closure_print_dialog.dart';

class CashClosureDetailDialog extends ConsumerStatefulWidget {
  const CashClosureDetailDialog({super.key, required this.session});

  final CashSessionEntity session;

  @override
  ConsumerState<CashClosureDetailDialog> createState() =>
      _CashClosureDetailDialogState();
}

class _CashClosureDetailDialogState
    extends ConsumerState<CashClosureDetailDialog> {
  late Future<CashClosureReport> _reportFuture;

  @override
  void initState() {
    super.initState();
    _reportFuture = ref
        .read(cashRegisterRepositoryProvider)
        .fetchClosureReport(widget.session);
  }

  /// Web: el `await build()` previo rompía el user gesture y la ventana
  /// de impresión quedaba bloqueada. Generamos el PDF dentro de
  /// `onLayout` para que `Printing.layoutPdf` se llame inmediatamente
  /// al click.
  Future<void> _askPrint(CashClosureReport report) => showDialog<void>(
        context: context,
        builder: (_) => ClosurePrintDialog(
          onPrint: (widthMm, withSalesDetail) =>
              _print(widthMm, report, withSalesDetail: withSalesDetail),
        ),
      );

  Future<void> _print(
    double widthMm,
    CashClosureReport report, {
    required bool withSalesDetail,
  }) async {
    final branchName = ref.read(shellCurrentBranchNameProvider).valueOrNull;
    final canSeeReconciliation = widget.session.showsReconciliation(
      canViewLive: ref.read(canViewCashReconciliationProvider),
    );

    await Printing.layoutPdf(
      name: 'cierre-caja-${widget.session.id.substring(0, 8)}',
      onLayout: (_) => const CashClosurePdfBuilder().build(
        session: widget.session,
        report: report,
        widthMm: widthMm,
        branchName: branchName,
        // Mismo criterio que la pantalla: con la caja abierta y sin permiso
        // el papel no lleva el cuadre; ya cerrada, sale completo.
        includeReconciliation: canSeeReconciliation,
        includeSalesDetail: withSalesDetail,
      ),
    );
  }

  bool _sendingEmail = false;

  /// Reenvía el cierre a los correos de Configuración (el mismo envío que se
  /// hace solo al cerrar la caja).
  Future<void> _email() async {
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _sendingEmail = true);
    try {
      final sentTo = await sendClosureByEmail(
        repository: ref.read(cashRegisterRepositoryProvider),
        session: widget.session,
        branchName: ref.read(shellCurrentBranchNameProvider).valueOrNull,
      );
      messenger.showSnackBar(
        SnackBar(content: Text('Cierre enviado por correo a ${sentTo.join(', ')}.')),
      );
    } catch (error) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            'No se pudo enviar por correo: ${closureEmailError(error)}',
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _sendingEmail = false);
    }
  }

  /// Reimprime el comprobante de EFECTIVO CONTADO de un cierre viejo, con el
  /// desglose por denominación que guardó el cajero (migración 85). Es el
  /// papel que él firma, no el cuadre: no lleva esperado ni diferencia, así
  /// que también sirve para quien cierra a ciegas.
  void _printCashCount() {
    final branchName = ref.read(shellCurrentBranchNameProvider).valueOrNull;

    Printing.layoutPdf(
      name: 'efectivo-contado-${widget.session.id.substring(0, 8)}',
      onLayout: (_) => const CashClosurePdfBuilder().buildCashCountBreakdown(
        denominations: widget.session.closingBreakdown,
        countedTotal: widget.session.closingAmount ?? 0,
        widthMm: 80,
        openedAt: widget.session.openedAt,
        closedAt: widget.session.closedAt,
        branchName: branchName,
        notes: widget.session.notes,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560, maxHeight: 720),
        child: FutureBuilder<CashClosureReport>(
          future: _reportFuture,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const SizedBox(
                height: 260,
                child: Center(child: CircularProgressIndicator()),
              );
            }
            if (snapshot.hasError) {
              return Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.error_outline,
                        size: 48, color: AppTokens.destructive),
                    const SizedBox(height: 12),
                    Text('No se pudo cargar el detalle: ${snapshot.error}'),
                    const SizedBox(height: 12),
                    TextButton(
                      onPressed: () => Navigator.of(context).pop(),
                      child: const Text('Cerrar'),
                    ),
                  ],
                ),
              );
            }
            final report = snapshot.data!;
            final closureEmails = ref
                    .watch(appSettingsProvider)
                    .valueOrNull
                    ?.cashClosureEmails ??
                const <String>[];
            return _DialogBody(
              session: widget.session,
              report: report,
              showReconciliation: widget.session.showsReconciliation(
                canViewLive: ref.watch(canViewCashReconciliationProvider),
              ),
              onPrintCashCount: widget.session.closingBreakdown.isEmpty
                  ? null
                  : _printCashCount,
              onPrint: () => _askPrint(report),
              // Solo cerradas y con correos en Configuración.
              onEmail: widget.session.isOpen || closureEmails.isEmpty
                  ? null
                  : _email,
              sendingEmail: _sendingEmail,
            );
          },
        ),
      ),
    );
  }
}

class _DialogBody extends StatelessWidget {
  const _DialogBody({
    required this.session,
    required this.report,
    required this.showReconciliation,
    required this.onPrintCashCount,
    required this.onPrint,
    required this.onEmail,
    required this.sendingEmail,
  });

  /// Si es false se oculta el cuadre (esperado, diferencia, totales por
  /// método y movimientos) y solo queda apertura, conteo y notas.
  final bool showReconciliation;

  final CashSessionEntity session;
  final CashClosureReport report;
  /// Reimprime el desglose por denominación. Null en cierres viejos, que se
  /// guardaron antes de que el conteo se persistiera.
  final VoidCallback? onPrintCashCount;

  final VoidCallback onPrint;

  /// Manda el cierre por correo. Null con la caja abierta o sin correos
  /// configurados.
  final VoidCallback? onEmail;
  final bool sendingEmail;

  @override
  Widget build(BuildContext context) {
    final metrics = report.metrics;
    final expectedCash =
        metrics.expectedCashFromOpening(session.openingAmount);
    final diff = session.differenceAmount;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 20, 16, 12),
          child: Row(
            children: [
              const Icon(Icons.point_of_sale_outlined,
                  color: AppTokens.primary),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Detalle de cierre de caja',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      [
                        ?report.registerName,
                        'Sesión ${session.id.substring(0, 8).toUpperCase()}',
                        session.isOpen ? 'Abierta' : 'Cerrada',
                      ].join(' · '),
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppTokens.mutedForeground,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                onPressed: () => Navigator.of(context).pop(),
                icon: const Icon(Icons.close),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Flexible(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 16, 24, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _section('Sesión'),
                _kv('Apertura', formatDateTime(session.openedAt)),
                _kv('Abrió', report.nameOf(session.openedBy)),
                if (session.closedAt != null) ...[
                  _kv('Cierre', formatDateTime(session.closedAt!)),
                  _kv('Cerró', report.nameOf(session.closedBy)),
                ],
                if (session.notes != null && session.notes!.trim().isNotEmpty)
                  _kv('Notas', session.notes!.trim()),
                const SizedBox(height: 16),
                _section('Montos'),
                // Orden acordado con el dueño: apertura → venta → desglose de
                // cobro → gastos → salidas de efectivo → esperado.
                _kv('Apertura', money(session.openingAmount)),
                if (showReconciliation) ...[
                  _kv('Total de venta', money(metrics.salesTotal)),
                  _kv('Ingreso efectivo', money(metrics.cashIncome)),
                  _kv('Transferencia', money(metrics.transferPayments)),
                  _kv('Tarjeta', money(metrics.cardPayments)),
                  _kv('Crédito', money(metrics.creditGenerated)),
                  _kv('Otro', money(metrics.otherPayments)),
                  if (metrics.creditNotePayments > 0)
                    _kv('Nota de crédito', money(metrics.creditNotePayments)),
                  _kv('Gastos', money(metrics.totalExpenses)),
                  _kv('  En efectivo', money(metrics.cashExpenses)),
                  const SizedBox(height: 12),
                  // Salidas de efectivo, para poder seguir el cuadre a mano.
                  _kv('Efectivo sacado de caja',
                      money(metrics.cashWithdrawnForChange)),
                  _kv('Devoluciones', money(metrics.cashRefunds)),
                  // Movimientos manuales: entran al esperado (los depósitos
                  // suman, las sangrías restan). Se listan aquí para poder
                  // seguir el cuadre a mano.
                  _kv('Efectivo agregado', money(metrics.cashDeposits)),
                  _kv('Sangrías', money(metrics.cashWithdrawals)),
                  if (metrics.cashAdjustments != 0)
                    _kv('Ajustes de caja', money(metrics.cashAdjustments)),
                  _kv('Esperado en caja', money(expectedCash), bold: true),
                ],
                if (session.closingAmount != null)
                  _kv('Conteo cierre', money(session.closingAmount!),
                      bold: true),
                if (showReconciliation && diff != null)
                  _kv(
                    'Diferencia',
                    money(diff),
                    bold: true,
                    valueColor:
                        diff < 0 ? AppTokens.destructive : const Color(0xFF16A34A),
                  ),
                if (showReconciliation && metrics.byCashier.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  _section('Por cajero'),
                  for (final c in metrics.byCashier) ...[
                    _kv(
                      '${report.nameOf(c.userId)} · ${c.salesCount} '
                      '${c.salesCount == 1 ? "venta" : "ventas"}',
                      money(c.salesTotal),
                      bold: true,
                    ),
                    _kv('  Ingreso efectivo', money(c.cashIncome)),
                  ],
                ],
                // Mismo detalle que el papel: cada venta con su hora y forma
                // de pago, el resumen por método y el total.
                if (showReconciliation && metrics.sales.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  _section(
                    'Detalle de ventas (${metrics.sales.length})',
                  ),
                  for (final sale in metrics.sales)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SizedBox(
                            width: 72,
                            child: Text(
                              sale.soldAt == null
                                  ? ''
                                  : formatTime(sale.soldAt),
                              style: const TextStyle(
                                fontSize: 13,
                                color: AppTokens.mutedForeground,
                              ),
                            ),
                          ),
                          SizedBox(
                            width: 110,
                            child: Text(
                              sale.saleNumber,
                              style: const TextStyle(fontSize: 13),
                            ),
                          ),
                          Expanded(
                            child: Text(
                              sale.methodLabel,
                              style: const TextStyle(
                                fontSize: 13,
                                color: AppTokens.mutedForeground,
                              ),
                            ),
                          ),
                          Text(
                            money(sale.total),
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    ),
                  const SizedBox(height: 12),
                  _section('Resumen por método de pago'),
                  for (final entry
                      in salesTotalsByMethod(metrics.sales).entries)
                    _kv(paymentMethodLabel(entry.key), money(entry.value)),
                  const Divider(height: 16),
                  _kv(
                    'Total del día',
                    money(
                      metrics.sales.fold<double>(0, (s, v) => s + v.total),
                    ),
                    bold: true,
                  ),
                ],
                if (showReconciliation && report.movements.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  _section('Movimientos manuales'),
                  for (final mv in report.movements)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  mv.typeLabel,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                if (mv.reason != null &&
                                    mv.reason!.trim().isNotEmpty)
                                  Text(
                                    mv.reason!.trim(),
                                    style: const TextStyle(
                                      fontSize: 12,
                                      color: AppTokens.mutedForeground,
                                    ),
                                  ),
                                Text(
                                  formatDateTime(mv.occurredAt),
                                  style: const TextStyle(
                                    fontSize: 11,
                                    color: AppTokens.mutedForeground,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Text(
                            money(mv.signedAmount),
                            style: TextStyle(
                              fontWeight: FontWeight.w700,
                              color: mv.signedAmount < 0
                                  ? AppTokens.destructive
                                  : null,
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ],
            ),
          ),
        ),
        const Divider(height: 1),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              if (onPrintCashCount != null) ...[
                OutlinedButton.icon(
                  onPressed: onPrintCashCount,
                  icon: const Icon(Icons.calculate_outlined, size: 18),
                  label: const Text('Desglose de efectivo'),
                ),
                const Spacer(),
              ],
              if (onEmail != null) ...[
                IconButton.outlined(
                  tooltip: 'Enviar por correo',
                  onPressed: sendingEmail ? null : onEmail,
                  icon: sendingEmail
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.email_outlined, size: 18),
                ),
                const SizedBox(width: 8),
              ],
              FilledButton.icon(
                onPressed: onPrint,
                icon: const Icon(Icons.print_outlined, size: 18),
                label: const Text('Imprimir'),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _section(String label) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Text(
          label.toUpperCase(),
          style: const TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w800,
            letterSpacing: 1,
            color: Color(0xFF64748B),
          ),
        ),
      );

  Widget _kv(
    String left,
    String right, {
    bool bold = false,
    Color? valueColor,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Text(
              left,
              style: TextStyle(
                fontSize: 13,
                fontWeight: bold ? FontWeight.w700 : FontWeight.w400,
                color: AppTokens.mutedForeground,
              ),
            ),
          ),
          Text(
            right,
            style: TextStyle(
              fontSize: 13,
              fontWeight: bold ? FontWeight.w700 : FontWeight.w500,
              color: valueColor,
            ),
          ),
        ],
      ),
    );
  }
}
