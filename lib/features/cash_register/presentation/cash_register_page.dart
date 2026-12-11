import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:printing/printing.dart';

import '../../../core/theme/tokens.dart';
import '../../../shared/formatters/formatters.dart';
import '../../../shared/responsive/responsive_layout.dart';
import '../../../shared/widgets/empty_state.dart';
import '../../../shared/widgets/module_page.dart';
import '../../../shared/widgets/role_gate.dart';
import '../../../shared/widgets/ui_custom.dart';
import '../../settings/presentation/app_settings_providers.dart';
import '../../shell/presentation/shell_providers.dart';
import '../data/cash_closure_pdf_builder.dart';
import '../data/cash_register_repository.dart';
import 'cash_closure_detail_dialog.dart';
import 'cash_closure_email.dart';
import 'cash_register_providers.dart';

class CashRegisterPage extends ConsumerStatefulWidget {
  const CashRegisterPage({super.key});

  @override
  ConsumerState<CashRegisterPage> createState() => _CashRegisterPageState();
}

class _CashRegisterPageState extends ConsumerState<CashRegisterPage> {
  @override
  Widget build(BuildContext context) {
    final dataAsync = ref.watch(cashRegisterDataProvider);

    return ModulePage(
      title: 'Caja',
      description: 'Apertura, arqueo, diferencias y cierre diario.',
      actions: [
        OutlinedButton.icon(
          onPressed: () => ref.invalidate(cashRegisterDataProvider),
          icon: const Icon(Icons.refresh, size: 18),
          label: const Text('Actualizar'),
        ),
      ],
      child: dataAsync.when(
        data: (data) {
          final openSession = data.openSession;
          final metrics = data.openMetrics;
          final accessAsync = ref.watch(shellAccessProfileProvider);
          final role = accessAsync.valueOrNull?.roleCode;
          final canSeeAllCashiers = role == 'admin' || role == 'supervisor';
          // Mismo permiso que oculta los KPIs: la tabla de sesiones no puede
          // filtrar el esperado de la caja abierta por la puerta de atrás.
          // Las cerradas sí lo muestran (showsReconciliation).
          final canSeeReconciliation =
              ref.watch(canViewCashReconciliationProvider);

          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (openSession == null)
                _noSessionCard()
              else
                _openSessionCard(openSession, metrics),
              if (canSeeAllCashiers) ...[
                const SizedBox(height: AppTokens.s24),
                const _AllCashiersPanel(),
              ],
              const SizedBox(height: AppTokens.s24),
              DataTableShell(
                title: 'Sesiones recientes',
                // El cajero queda amarrado a su caja; el que supervisa puede
                // saltar a otra o ver todas.
                trailing: canSeeAllCashiers
                    ? const _RecentSessionsRegisterFilter()
                    : null,
                child: data.recentSessions.isEmpty
                    ? const Padding(
                        padding: EdgeInsets.all(AppTokens.s20),
                        child: Text(
                          'Aún no hay sesiones registradas.',
                          style: TextStyle(color: AppTokens.mutedForeground),
                        ),
                      )
                    : DataTable(
                        columns: [
                          const DataColumn(label: Text('Caja')),
                          // Para todos: con la caja compartida la lista del
                          // cajero también trae los turnos de sus compañeros.
                          const DataColumn(label: Text('Cajero')),
                          const DataColumn(label: Text('Apertura')),
                          const DataColumn(label: Text('Cierre')),
                          const DataColumn(label: Text('Estado')),
                          const DataColumn(
                              label: Text('Monto apertura'), numeric: true),
                          const DataColumn(
                              label: Text('Esperado'), numeric: true),
                          const DataColumn(
                              label: Text('Conteo cierre'), numeric: true),
                          const DataColumn(
                              label: Text('Diferencia'), numeric: true),
                          const DataColumn(label: Text('Acciones')),
                        ],
                        rows: data.recentSessions
                            .map(
                              (session) => DataRow(
                                cells: [
                                  // Las sesiones viejas sin caja: guion.
                                  DataCell(Text(
                                    data.registerNameBySessionId[session.id] ??
                                        '-',
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w600,
                                    ),
                                  )),
                                  DataCell(Text(
                                    data.cashierNameBySessionId[session.id] ??
                                        '-',
                                  )),
                                  DataCell(Text(formatDateTime(session.openedAt))),
                                  DataCell(Text(
                                    session.closedAt == null
                                        ? '-'
                                        : formatDateTime(session.closedAt!),
                                  )),
                                  DataCell(StatusBadge(
                                    label: session.isOpen ? 'Abierta' : 'Cerrada',
                                    status: session.isOpen ? 'open' : 'closed',
                                  )),
                                  DataCell(Text(money(session.openingAmount))),
                                  DataCell(
                                    session.showsReconciliation(
                                      canViewLive: canSeeReconciliation,
                                    )
                                        ? _expectedCell(
                                            session,
                                            data.expectedByOpenSessionId,
                                          )
                                        : const Text('—'),
                                  ),
                                  DataCell(Text(
                                    session.closingAmount == null
                                        ? '-'
                                        : money(session.closingAmount!),
                                  )),
                                  // La abierta no tiene diferencia todavía.
                                  DataCell(Text(
                                    session.differenceAmount == null
                                        ? '-'
                                        : money(session.differenceAmount!),
                                    style: TextStyle(
                                      fontWeight: FontWeight.w700,
                                      color:
                                          session.differenceAmount != null &&
                                                  session.differenceAmount! < 0
                                              ? AppTokens.destructive
                                              : null,
                                    ),
                                  )),
                                  DataCell(
                                    Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        IconButton(
                                          tooltip: 'Ver detalle',
                                          onPressed: () =>
                                              _onViewDetail(session),
                                          icon: const Icon(
                                            Icons.visibility_outlined,
                                            size: 18,
                                          ),
                                          visualDensity:
                                              VisualDensity.compact,
                                          padding: EdgeInsets.zero,
                                          constraints: const BoxConstraints(
                                            minWidth: 32,
                                            minHeight: 32,
                                          ),
                                        ),
                                        // El desglose firmado del cajero:
                                        // solo tiene sentido con la caja ya
                                        // cerrada y con conteo guardado
                                        // (migración 85). Vive acá y no solo
                                        // en el snackbar del cierre.
                                        if (!session.isOpen &&
                                            session.closingBreakdown
                                                .isNotEmpty) ...[
                                          const SizedBox(width: 4),
                                          IconButton(
                                            tooltip: 'Imprimir desglose',
                                            onPressed: () =>
                                                _printSessionCashCount(
                                              session,
                                            ),
                                            icon: const Icon(
                                              Icons.calculate_outlined,
                                              size: 18,
                                            ),
                                            visualDensity:
                                                VisualDensity.compact,
                                            padding: EdgeInsets.zero,
                                            constraints: const BoxConstraints(
                                              minWidth: 32,
                                              minHeight: 32,
                                            ),
                                          ),
                                        ],
                                        if (!session.isOpen) ...[
                                          const SizedBox(width: 4),
                                          PopupMenuButton<double>(
                                            tooltip:
                                                'Reimprimir cierre',
                                            onSelected: (widthMm) =>
                                                _onReprint(
                                              session,
                                              widthMm,
                                            ),
                                            itemBuilder: (_) => const [
                                              PopupMenuItem<double>(
                                                value: 58,
                                                child:
                                                    Text('Imprimir 58mm'),
                                              ),
                                              PopupMenuItem<double>(
                                                value: 80,
                                                child:
                                                    Text('Imprimir 80mm'),
                                              ),
                                            ],
                                            child: const Padding(
                                              padding: EdgeInsets.all(6),
                                              child: Icon(
                                                Icons.print_outlined,
                                                size: 18,
                                              ),
                                            ),
                                          ),
                                        ],
                                        if (!session.isOpen) ...[
                                          const SizedBox(width: 4),
                                          RoleGate(
                                            allowed: const {
                                              'admin',
                                              'supervisor'
                                            },
                                            child: OutlinedButton.icon(
                                              onPressed: () =>
                                                  _onSealZ(session.id),
                                              icon: const Icon(
                                                  Icons.lock_outline,
                                                  size: 14),
                                              label: const Text(
                                                'Sellar Z',
                                                style: TextStyle(fontSize: 12),
                                              ),
                                              style: OutlinedButton.styleFrom(
                                                minimumSize: const Size(0, 28),
                                                padding: const EdgeInsets
                                                    .symmetric(horizontal: 8),
                                                tapTargetSize:
                                                    MaterialTapTargetSize
                                                        .shrinkWrap,
                                                foregroundColor:
                                                    AppTokens.primary,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            )
                            .toList(growable: false),
                      ),
              ),
            ],
          );
        },
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, _) => ErrorCard(
          message: 'No se pudo cargar caja: $error',
          onRetry: () => ref.invalidate(cashRegisterDataProvider),
        ),
      ),
    );
  }

  /// Columna "Esperado" de la tabla de sesiones.
  ///
  /// En las sesiones CERRADAS el valor de la base es el bueno: `closeSession`
  /// lo graba con la fórmula completa. En las ABIERTAS no se puede usar
  /// `session.expectedAmount` porque el trigger SQL solo mantiene apertura +
  /// movimientos manuales (no ve ventas, gastos ni devoluciones) y quedaban dos
  /// "Esperado" distintos del mismo turno: el de la tarjeta y el de la fila.
  /// Se muestra el esperado real calculado con la misma fórmula de la tarjeta;
  /// si no se pudo calcular, un guión en vez de un número que engaña.
  Widget _expectedCell(
    CashSessionEntity session,
    Map<String, double> expectedByOpenSessionId,
  ) {
    if (!session.isOpen) return Text(money(session.expectedAmount));

    final expected = expectedByOpenSessionId[session.id];
    if (expected == null) {
      return const Tooltip(
        message: 'Se calcula al cerrar la caja.',
        child: Text('—', style: TextStyle(color: AppTokens.mutedForeground)),
      );
    }
    return Tooltip(
      message: 'Estimado del turno en curso; se confirma al cerrar la caja.',
      child: Text(money(expected)),
    );
  }

  Widget _noSessionCard() {
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: AppTokens.card,
        borderRadius: BorderRadius.circular(AppTokens.radius),
        border: Border.all(color: AppTokens.border),
      ),
      padding: const EdgeInsets.all(AppTokens.s20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'No hay caja abierta',
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w600,
              color: AppTokens.foreground,
            ),
          ),
          const SizedBox(height: AppTokens.s8),
          const Text(
            'Abre una caja para empezar a registrar movimientos del turno.',
            style: TextStyle(color: AppTokens.mutedForeground),
          ),
          const SizedBox(height: AppTokens.s16),
          FilledButton.icon(
            onPressed: _onOpenSession,
            icon: const Icon(Icons.lock_open_outlined, size: 18),
            label: const Text('Abrir caja'),
          ),
        ],
      ),
    );
  }

  Widget _openSessionCard(
    CashSessionEntity openSession,
    CashSessionMetrics? metrics,
  ) {
    // Sin métricas no hay esperado que mostrar. NO se cae a
    // `openSession.expectedAmount`: ese valor solo trae apertura + movimientos
    // manuales (el trigger no ve ventas, gastos ni devoluciones) y parecería
    // un total completo sin serlo.
    final expectedCash =
        metrics?.expectedCashFromOpening(openSession.openingAmount);

    // Cierre a ciegas: sin el permiso de cuadre, el cajero no ve ni el
    // esperado ni los totales por método. Solo cuenta su efectivo y lo
    // declara — que es exactamente el punto de que no sepa si sobra.
    final canSeeReconciliation =
        ref.watch(canViewCashReconciliationProvider);

    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: AppTokens.card,
        borderRadius: BorderRadius.circular(AppTokens.radius),
        border: Border.all(color: AppTokens.border),
      ),
      padding: const EdgeInsets.all(AppTokens.s20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  'Caja abierta',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    color: AppTokens.foreground,
                  ),
                ),
              ),
              OutlinedButton.icon(
                onPressed: () => _onCashMovement(openSession.id, 'deposit'),
                icon: const Icon(Icons.add_circle_outline,
                    size: 18, color: Color(0xFF22C55E)),
                label: const Text('Agregar efectivo'),
              ),
              const SizedBox(width: 8),
              OutlinedButton.icon(
                onPressed: () =>
                    _onCashMovement(openSession.id, 'withdrawal'),
                icon: const Icon(Icons.remove_circle_outline,
                    size: 18, color: Color(0xFFEF4444)),
                label: const Text('Sangría'),
              ),
              const SizedBox(width: 8),
              FilledButton.icon(
                onPressed: () => _onCloseSession(openSession.id),
                icon: const Icon(Icons.lock_outline, size: 18),
                label: const Text('Cerrar caja'),
              ),
            ],
          ),
          const SizedBox(height: AppTokens.s8),
          Text(
            'Abierta: ${formatDateTime(openSession.openedAt)}',
            style: const TextStyle(color: AppTokens.mutedForeground),
          ),
          const SizedBox(height: AppTokens.s16),
          if (!canSeeReconciliation)
            _BlindCloseNotice(openingAmount: openSession.openingAmount)
          else
          LayoutBuilder(
            builder: (context, constraints) {
              final cards = [
                KPICard(
                  label: 'Apertura',
                  value: money(openSession.openingAmount),
                  icon: Icons.lock_open_outlined,
                ),
                KPICard(
                  label: 'Total de venta',
                  value: money(metrics?.salesTotal ?? 0),
                  icon: Icons.point_of_sale_outlined,
                ),
                KPICard(
                  label: 'Ingreso efectivo',
                  value: money(metrics?.cashIncome ?? 0),
                  icon: Icons.payments_outlined,
                ),
                KPICard(
                  label: 'Transferencia',
                  value: money(metrics?.transferPayments ?? 0),
                  icon: Icons.account_balance_outlined,
                ),
                KPICard(
                  label: 'Tarjeta',
                  value: money(metrics?.cardPayments ?? 0),
                  icon: Icons.credit_card_outlined,
                ),
                KPICard(
                  // Crédito generado en el turno: saldo pendiente de las
                  // ventas de esta sesión. No es un método de cobro.
                  label: 'Crédito',
                  value: money(metrics?.creditGenerated ?? 0),
                  icon: Icons.schedule_outlined,
                ),
                KPICard(
                  label: 'Otro',
                  value: money(metrics?.otherPayments ?? 0),
                  icon: Icons.more_horiz_rounded,
                ),
                KPICard(
                  // Gastos registrados contra ESTA sesión de caja (tabla
                  // expenses con cash_session_id). El efectivo de estos gastos
                  // ya baja del esperado.
                  label: 'Gastos caja (hoy)',
                  value: money(metrics?.totalExpenses ?? 0),
                  icon: Icons.savings_outlined,
                ),
                KPICard(
                  // Efectivo que de verdad sale de la gaveta por cambio: solo
                  // cuando el exceso lo pagó el cliente por tarjeta o
                  // transferencia. Un sobrepago en efectivo no saca nada neto.
                  label: 'Efectivo sacado de caja',
                  value: money(metrics?.cashWithdrawnForChange ?? 0),
                  icon: Icons.currency_exchange_rounded,
                ),
                KPICard(
                  label: 'Devoluciones',
                  value: money(metrics?.cashRefunds ?? 0),
                  icon: Icons.assignment_return_outlined,
                ),
                KPICard(
                  // Efectivo metido a mano en la gaveta (depósitos y refuerzos
                  // de apertura). Suma al esperado.
                  label: 'Efectivo agregado',
                  value: money(metrics?.cashDeposits ?? 0),
                  icon: Icons.add_circle_outline,
                ),
                KPICard(
                  // Retiros de efectivo del turno. Restan del esperado.
                  label: 'Sangrías',
                  value: money(metrics?.cashWithdrawals ?? 0),
                  icon: Icons.remove_circle_outline,
                ),
                if ((metrics?.cashAdjustments ?? 0) != 0)
                  KPICard(
                    // Ajustes manuales de arqueo: el trigger SQL los suma, así
                    // que aquí también suman.
                    label: 'Ajustes de caja',
                    value: money(metrics?.cashAdjustments ?? 0),
                    icon: Icons.tune_outlined,
                  ),
                if (expectedCash == null)
                  const Tooltip(
                    message:
                        'No se pudieron cargar los movimientos del turno. '
                        'Actualiza para volver a calcularlo.',
                    child: KPICard(
                      label: 'Esperado en caja',
                      value: '—',
                      icon: Icons.account_balance_wallet_outlined,
                    ),
                  )
                else
                  KPICard(
                    label: 'Esperado en caja',
                    value: money(expectedCash),
                    icon: Icons.account_balance_wallet_outlined,
                  ),
              ];
              final width = constraints.maxWidth;
              final crossAxisCount = width >= 900 ? 3 : width >= 500 ? 2 : 1;
              final cardWidth = (width - (crossAxisCount - 1) * 12) / crossAxisCount;
              return Wrap(
                spacing: 12,
                runSpacing: 12,
                children: cards.map((c) => SizedBox(width: cardWidth, child: c)).toList(),
              );
            },
          ),
        ],
      ),
    );
  }

  Future<void> _onOpenSession() async {
    // Cargar las cajas a las que el usuario tiene acceso. Si hay cajas
    // configuradas en la sucursal, exigimos que elija una.
    final myCajas =
        await ref.read(myCashRegistersProvider.future).catchError((_) {
      return <CashRegisterEntity>[];
    });

    if (!mounted) return;

    final input = await showDialog<OpenCashInput>(
      context: context,
      builder: (_) => _OpenSessionDialog(availableCajas: myCajas),
    );

    if (input == null || !mounted) return;

    final repository = ref.read(cashRegisterRepositoryProvider);

    try {
      if (input.cashRegisterId != null && input.cashRegisterId!.isNotEmpty) {
        // Flujo nuevo: vía RPC que valida acceso a la caja.
        await repository.openSessionForRegister(input);
      } else {
        // Sin cajas configuradas → flujo legacy (sesión sin caja asignada).
        await repository.openSession(input);
      }
      if (!mounted) return;

      ref.invalidate(cashRegisterDataProvider);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Caja abierta correctamente.')),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('No se pudo abrir caja: $error')));
    }
  }

  Future<void> _onCloseSession(String sessionId) async {
    final input = await showDialog<CloseCashInput>(
      context: context,
      builder: (_) => const _CloseSessionDialog(),
    );

    if (input == null || !mounted) return;

    final repository = ref.read(cashRegisterRepositoryProvider);

    try {
      await repository.closeSession(input, cashSessionId: sessionId);
      if (!mounted) return;

      // Si la caja que se cerró era la activa, deseleccionarla para que el POS
      // pida elegir caja de nuevo en vez de quedar apuntando a una cerrada.
      if (ref.read(activeCashSessionIdProvider) == sessionId) {
        ref.read(activeCashSessionIdProvider.notifier).state = null;
      }
      ref.invalidate(cashRegisterDataProvider);
      ref.invalidate(myOpenCashSessionsProvider);

      // Paso 4: el cuadre completo a los correos de Configuración. Sin
      // esperar: el cajero sigue trabajando y el resultado sale en un aviso.
      final closureEmails =
          ref.read(appSettingsProvider).valueOrNull?.cashClosureEmails ??
              const <String>[];
      if (closureEmails.isNotEmpty) _emailClosedSession(sessionId);

      // Al cerrar se ofrece el cierre completo, con el detalle de ventas del
      // día, y el desglose del efectivo (el cajero se queda con su
      // comprobante de lo que entregó). Los dos se reimprimen desde la fila
      // de la sesión.
      CashSessionEntity? closed;
      try {
        closed = await repository.fetchSession(sessionId);
      } catch (_) {
        closed = null;
      }
      if (!mounted) return;
      if (closed == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Caja cerrada correctamente.')),
        );
        return;
      }
      final session = closed;
      await showDialog<void>(
        context: context,
        builder: (_) => _ClosedSessionDialog(
          onPrintClosure: (widthMm) => _onReprint(session, widthMm),
          onPrintCashCount: input.denominations.isEmpty
              ? null
              : () => _printCashCount(input),
        ),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('No se pudo cerrar caja: $error')));
    }
  }

  /// Manda por correo el cierre recién hecho. Todo lo que usa de `ref` se
  /// lee antes del primer await.
  Future<void> _emailClosedSession(String sessionId) async {
    final messenger = ScaffoldMessenger.of(context);
    final repository = ref.read(cashRegisterRepositoryProvider);
    final branchName = ref.read(shellCurrentBranchNameProvider).valueOrNull;
    try {
      final session = await repository.fetchSession(sessionId);
      if (session == null) return;
      final sentTo = await sendClosureByEmail(
        repository: repository,
        session: session,
        branchName: branchName,
      );
      messenger.showSnackBar(
        SnackBar(content: Text('Cierre enviado por correo a ${sentTo.join(', ')}.')),
      );
    } catch (error) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            'El cierre no se pudo enviar por correo: ${closureEmailError(error)}',
          ),
        ),
      );
    }
  }

  /// Imprime el comprobante de EFECTIVO CONTADO del cierre recién hecho:
  /// denominaciones, total y líneas de firma. Sin esperado ni diferencia, así
  /// que sirve igual para un cajero que cierra a ciegas.
  ///
  /// Como en `_onReprint`, `Printing.layoutPdf` se llama de una sin awaits
  /// previos para no perder el "user gesture" que exige el navegador.
  void _printCashCount(CloseCashInput input) {
    final branchName = ref.read(shellCurrentBranchNameProvider).valueOrNull;
    final userInfo = ref.read(shellUserInfoProvider).valueOrNull;

    Printing.layoutPdf(
      name: 'efectivo-contado',
      onLayout: (_) => const CashClosurePdfBuilder().buildCashCountBreakdown(
        denominations: input.denominations,
        countedTotal: input.closingAmount,
        widthMm: 80,
        closedAt: DateTime.now(),
        branchName: branchName,
        cashierName: userInfo?.displayName,
        notes: input.notes,
      ),
    );
  }

  /// Reimprime el comprobante de EFECTIVO CONTADO de una sesión ya cerrada,
  /// usando el desglose por denominación que quedó guardado en el cierre.
  ///
  /// Es el mismo papel que ofrece el snackbar al cerrar, pero sin depender de
  /// que el cajero lo alcance en esos segundos: si se le fue, lo saca de la
  /// tabla. No lleva esperado ni diferencia, así que respeta el cierre ciego.
  ///
  /// No se pasa `cashierName`: la tabla lista sesiones de la sucursal, y el
  /// usuario logueado no siempre es quien cerró esa caja.
  void _printSessionCashCount(CashSessionEntity session) {
    final branchName = ref.read(shellCurrentBranchNameProvider).valueOrNull;

    Printing.layoutPdf(
      name: 'efectivo-contado-${session.id.substring(0, 8)}',
      onLayout: (_) => const CashClosurePdfBuilder().buildCashCountBreakdown(
        denominations: session.closingBreakdown,
        countedTotal: session.closingAmount ?? 0,
        widthMm: 80,
        openedAt: session.openedAt,
        closedAt: session.closedAt,
        branchName: branchName,
        notes: session.notes,
      ),
    );
  }

  Future<void> _onViewDetail(CashSessionEntity session) async {
    await showDialog<void>(
      context: context,
      builder: (_) => CashClosureDetailDialog(session: session),
    );
  }

  /// Reimprime un cierre de caja sin abrir el dialog de detalle. Acceso
  /// directo desde el botón de la fila — mismo PDF que el detalle.
  ///
  /// Importante para Flutter Web: `Printing.layoutPdf` se llama
  /// inmediatamente en el callback del click (sin awaits previos) para
  /// preservar el "user gesture" que Chrome/Edge exigen para abrir la
  /// ventana de impresión. Los fetches y la generación del PDF ocurren
  /// dentro de `onLayout`, que se ejecuta una vez la ventana ya está
  /// abierta.
  Future<void> _onReprint(
    CashSessionEntity session,
    double widthMm,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    final repo = ref.read(cashRegisterRepositoryProvider);
    final branchName = ref.read(shellCurrentBranchNameProvider).valueOrNull;
    // Solo se reimprimen cerradas: ahí el cuadre sale completo para todos.
    final canSeeReconciliation = session.showsReconciliation(
      canViewLive: ref.read(canViewCashReconciliationProvider),
    );

    try {
      await Printing.layoutPdf(
        name: 'cierre-caja-${session.id.substring(0, 8)}',
        onLayout: (_) async {
          final report = await repo.fetchClosureReport(session);
          return const CashClosurePdfBuilder().build(
            session: session,
            report: report,
            widthMm: widthMm,
            branchName: branchName,
            includeReconciliation: canSeeReconciliation,
          );
        },
      );
    } catch (error) {
      messenger.showSnackBar(
        SnackBar(content: Text('No se pudo reimprimir: $error')),
      );
    }
  }

  /// Sella un cierre Z fiscal (inmutable) para una sesión ya cerrada.
  /// Pide confirmación explícita porque la operación no se puede revertir
  /// (sólo se puede emitir un cierre Z "complementario").
  Future<void> _onSealZ(String cashSessionId) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Sellar cierre Z fiscal'),
        content: const Text(
          'El cierre Z queda inmutable una vez sellado. Cualquier corrección '
          'requiere emitir un cierre Z complementario. ¿Continuar?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar'),
          ),
          FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: AppTokens.primary,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            icon: const Icon(Icons.lock_outline, size: 18),
            label: const Text('Sellar Z'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    final repository = ref.read(cashRegisterRepositoryProvider);
    try {
      final closureId = await repository.sealFiscalZClosure(cashSessionId);
      if (!mounted) return;
      ref.invalidate(cashRegisterDataProvider);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor: AppTokens.primary,
          content: Text(
            'Cierre Z sellado · ${closureId.substring(0, 8)}…',
            style: const TextStyle(color: Colors.white),
          ),
        ),
      );
    } catch (error) {
      if (!mounted) return;
      // Si ya existe un cierre Z para esta sesión, el RPC lo bloquea.
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('No se pudo sellar el cierre Z: $error')),
      );
    }
  }

  /// Diálogo para agregar (deposit) o retirar (withdrawal) efectivo de la
  /// sesión activa. El trigger SQL ajusta `expected_amount` automáticamente.
  Future<void> _onCashMovement(String sessionId, String movementType) async {
    final input = await showDialog<CashMovementInput>(
      context: context,
      builder: (_) => _CashMovementDialog(movementType: movementType),
    );
    if (input == null || !mounted) return;

    final repository = ref.read(cashRegisterRepositoryProvider);
    try {
      await repository.addMovement(input, cashSessionId: sessionId);
      if (!mounted) return;
      ref.invalidate(cashRegisterDataProvider);
      final label = movementType == 'deposit'
          ? 'Efectivo agregado a la caja'
          : 'Sangría registrada';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor: movementType == 'deposit'
              ? const Color(0xFF22C55E)
              : const Color(0xFFEF4444),
          content: Text(
            '$label · ${money(input.amount)}',
            style: const TextStyle(color: Colors.white),
          ),
        ),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('No se pudo registrar el movimiento: $error')),
      );
    }
  }
}

class _CashMovementDialog extends StatefulWidget {
  const _CashMovementDialog({required this.movementType});

  final String movementType;

  @override
  State<_CashMovementDialog> createState() => _CashMovementDialogState();
}

class _CashMovementDialogState extends State<_CashMovementDialog> {
  final _formKey = GlobalKey<FormState>();
  final _amountController = TextEditingController();
  final _reasonController = TextEditingController();
  final _notesController = TextEditingController();

  @override
  void dispose() {
    _amountController.dispose();
    _reasonController.dispose();
    _notesController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isDeposit = widget.movementType == 'deposit';
    final accent =
        isDeposit ? const Color(0xFF22C55E) : const Color(0xFFEF4444);
    return AlertDialog(
      title: Row(
        children: [
          Icon(
            isDeposit
                ? Icons.add_circle_outline
                : Icons.remove_circle_outline,
            color: accent,
          ),
          const SizedBox(width: 8),
          Text(isDeposit ? 'Agregar efectivo' : 'Sangría / Retiro'),
        ],
      ),
      content: Form(
        key: _formKey,
        child: SizedBox(
          width: 360,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                controller: _amountController,
                autofocus: true,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: const InputDecoration(
                  labelText: 'Monto',
                  prefixText: r'RD$ ',
                  border: OutlineInputBorder(),
                ),
                validator: (v) {
                  final n = double.tryParse((v ?? '').trim());
                  if (n == null || n <= 0) return 'Monto inválido';
                  return null;
                },
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _reasonController,
                decoration: InputDecoration(
                  labelText: 'Motivo',
                  hintText: isDeposit
                      ? 'p.ej. Apertura adicional del dueño'
                      : 'p.ej. Depósito al banco',
                  border: const OutlineInputBorder(),
                ),
                validator: (v) =>
                    (v == null || v.trim().isEmpty) ? 'Requerido' : null,
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _notesController,
                maxLines: 2,
                decoration: const InputDecoration(
                  labelText: 'Notas (opcional)',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancelar'),
        ),
        FilledButton.icon(
          style: FilledButton.styleFrom(backgroundColor: accent),
          onPressed: () {
            if (!(_formKey.currentState?.validate() ?? false)) return;
            Navigator.pop(
              context,
              CashMovementInput(
                movementType: widget.movementType,
                amount: double.parse(_amountController.text.trim()),
                reason: _reasonController.text.trim(),
                notes: _notesController.text.trim(),
              ),
            );
          },
          icon: Icon(
            isDeposit ? Icons.check : Icons.arrow_outward,
            size: 18,
          ),
          label: Text(isDeposit ? 'Agregar' : 'Retirar'),
        ),
      ],
    );
  }
}

class _OpenSessionDialog extends StatefulWidget {
  const _OpenSessionDialog({required this.availableCajas});

  /// Cajas a las que el usuario actual tiene acceso. Si está vacío, el
  /// dialog cae al flujo legacy (sin selector de caja). Si tiene al menos
  /// una, el usuario tiene que elegir cuál abre.
  final List<CashRegisterEntity> availableCajas;

  @override
  State<_OpenSessionDialog> createState() => _OpenSessionDialogState();
}

class _OpenSessionDialogState extends State<_OpenSessionDialog> {
  final _formKey = GlobalKey<FormState>();
  final _openingController = TextEditingController(text: '0');
  final _notesController = TextEditingController();
  String? _selectedCajaId;

  @override
  void initState() {
    super.initState();
    if (widget.availableCajas.length == 1) {
      _selectedCajaId = widget.availableCajas.first.id;
    }
  }

  @override
  void dispose() {
    _openingController.dispose();
    _notesController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final hasCajas = widget.availableCajas.isNotEmpty;
    return AlertDialog(
      title: const Text('Abrir caja'),
      content: SizedBox(
        width: ResponsiveLayout.isMobile(context) ? double.maxFinite : 380,
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (hasCajas) ...[
                DropdownButtonFormField<String>(
                  initialValue: _selectedCajaId,
                  decoration: const InputDecoration(labelText: 'Caja'),
                  items: [
                    for (final caja in widget.availableCajas)
                      DropdownMenuItem(value: caja.id, child: Text(caja.name)),
                  ],
                  onChanged: (v) => setState(() => _selectedCajaId = v),
                  validator: (v) {
                    if (v == null || v.isEmpty) return 'Elige una caja';
                    return null;
                  },
                ),
                const SizedBox(height: 10),
              ],
              TextFormField(
                controller: _openingController,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(labelText: 'Monto de apertura'),
                validator: (value) {
                  final parsed = double.tryParse(value ?? '');
                  if (parsed == null || parsed < 0) return 'Monto inválido';
                  return null;
                },
              ),
              const SizedBox(height: 10),
              TextFormField(
                controller: _notesController,
                decoration: const InputDecoration(labelText: 'Nota (opcional)'),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancelar'),
        ),
        FilledButton(onPressed: _submit, child: const Text('Abrir')),
      ],
    );
  }

  void _submit() {
    if (!_formKey.currentState!.validate()) return;

    Navigator.of(context).pop(
      OpenCashInput(
        openingAmount: double.parse(_openingController.text),
        notes: _notesController.text,
        cashRegisterId: _selectedCajaId,
      ),
    );
  }
}

/// Después de cerrar: imprimir el cierre completo (con el detalle de ventas
/// del día) o el desglose del efectivo contado. Cada botón imprime en su
/// propio clic, sin esperas antes: el navegador exige el gesto del usuario
/// para abrir la ventana de impresión. El cuadro queda abierto para poder
/// sacar los dos.
class _ClosedSessionDialog extends StatefulWidget {
  const _ClosedSessionDialog({
    required this.onPrintClosure,
    this.onPrintCashCount,
  });

  final void Function(double widthMm) onPrintClosure;

  /// Null si el cierre no tiene desglose por denominación.
  final VoidCallback? onPrintCashCount;

  @override
  State<_ClosedSessionDialog> createState() => _ClosedSessionDialogState();
}

class _ClosedSessionDialogState extends State<_ClosedSessionDialog> {
  double _widthMm = 80;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Caja cerrada'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            '¿Imprimir el cierre con el detalle de ventas del día?',
          ),
          const SizedBox(height: AppTokens.s12),
          SegmentedButton<double>(
            segments: const [
              ButtonSegment(value: 80, label: Text('80 mm')),
              ButtonSegment(value: 58, label: Text('58 mm')),
            ],
            selected: {_widthMm},
            onSelectionChanged: (s) => setState(() => _widthMm = s.first),
            showSelectedIcon: false,
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Listo'),
        ),
        if (widget.onPrintCashCount != null)
          OutlinedButton(
            onPressed: widget.onPrintCashCount,
            child: const Text('Imprimir desglose'),
          ),
        FilledButton.icon(
          onPressed: () => widget.onPrintClosure(_widthMm),
          icon: const Icon(Icons.print_outlined, size: 18),
          label: const Text('Imprimir cierre'),
        ),
      ],
    );
  }
}

class _CloseSessionDialog extends StatefulWidget {
  const _CloseSessionDialog();

  @override
  State<_CloseSessionDialog> createState() => _CloseSessionDialogState();
}

class _CloseSessionDialogState extends State<_CloseSessionDialog> {
  final _notesController = TextEditingController();

  // Denominaciones del peso dominicano (de mayor a menor).
  static const List<int> _denoms = [2000, 1000, 500, 200, 100, 50, 25, 10, 5, 1];
  late final Map<int, TextEditingController> _qty = {
    for (final d in _denoms) d: TextEditingController(),
  };

  @override
  void dispose() {
    _notesController.dispose();
    for (final c in _qty.values) {
      c.dispose();
    }
    super.dispose();
  }

  int _qtyOf(int d) => int.tryParse(_qty[d]!.text.trim()) ?? 0;
  double get _total =>
      _denoms.fold<double>(0, (sum, d) => sum + d * _qtyOf(d));

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Cerrar caja'),
      content: SizedBox(
        width: ResponsiveLayout.isMobile(context) ? double.maxFinite : 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'Cuenta el efectivo por denominación:',
              style:
                  TextStyle(fontSize: 13, color: AppTokens.mutedForeground),
            ),
            const SizedBox(height: 8),
            const Row(
              children: [
                Expanded(
                    flex: 3,
                    child: Text('Denominación',
                        style: TextStyle(
                            fontSize: 12, fontWeight: FontWeight.w700))),
                Expanded(
                    flex: 2,
                    child: Text('Cantidad',
                        style: TextStyle(
                            fontSize: 12, fontWeight: FontWeight.w700))),
                Expanded(
                    flex: 3,
                    child: Text('Subtotal',
                        textAlign: TextAlign.right,
                        style: TextStyle(
                            fontSize: 12, fontWeight: FontWeight.w700))),
              ],
            ),
            const Divider(height: 14),
            Flexible(
              child: SingleChildScrollView(
                child: Column(
                  children: [
                    for (final d in _denoms)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Row(
                          children: [
                            Expanded(
                              flex: 3,
                              child: Text(money(d.toDouble()),
                                  style: const TextStyle(
                                      fontWeight: FontWeight.w600)),
                            ),
                            Expanded(
                              flex: 2,
                              child: SizedBox(
                                height: 38,
                                child: TextField(
                                  controller: _qty[d],
                                  keyboardType: TextInputType.number,
                                  textAlign: TextAlign.center,
                                  onChanged: (_) => setState(() {}),
                                  decoration: const InputDecoration(
                                    isDense: true,
                                    hintText: '0',
                                    contentPadding: EdgeInsets.symmetric(
                                        horizontal: 8, vertical: 8),
                                    border: OutlineInputBorder(),
                                  ),
                                ),
                              ),
                            ),
                            Expanded(
                              flex: 3,
                              child: Text(
                                money(d * _qtyOf(d).toDouble()),
                                textAlign: TextAlign.right,
                                style: const TextStyle(
                                    color: AppTokens.mutedForeground),
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ),
            const Divider(height: 14),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text('Total contado',
                    style: TextStyle(
                        fontSize: 16, fontWeight: FontWeight.w800)),
                Text(money(_total),
                    style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w900,
                        color: Color(0xFF2563EB))),
              ],
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _notesController,
              decoration: const InputDecoration(labelText: 'Nota (opcional)'),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancelar'),
        ),
        FilledButton(onPressed: _submit, child: const Text('Cerrar')),
      ],
    );
  }

  void _submit() {
    Navigator.of(context).pop(
      CloseCashInput(
        closingAmount: _total,
        notes: _notesController.text,
        // El desglose viaja con el cierre para poder imprimir el comprobante
        // de efectivo contado que firma el cajero.
        denominations: {
          for (final d in _denoms)
            if (_qtyOf(d) > 0) d: _qtyOf(d),
        },
      ),
    );
  }
}

/// Panel para admin/supervisor: muestra TODAS las cajas abiertas de la
/// sucursal con nombre del cajero, hora de apertura, monto vendido y
/// efectivo esperado. Útil para que el dueño vea cuánto lleva cada uno.
class _AllCashiersPanel extends ConsumerWidget {
  const _AllCashiersPanel();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final overviewsAsync = ref.watch(allOpenCashSessionsProvider);
    // scrollable: false porque manejamos nuestro propio SingleChildScrollView
    // horizontal alrededor del DataTable (el shell aplicaba un scroll horizontal
    // que dejaba al Column padre con ancho infinito → BoxConstraints(w=∞)).
    return DataTableShell(
      title: 'Todas las cajas abiertas',
      scrollable: false,
      child: overviewsAsync.when(
        loading: () => const Padding(
          padding: EdgeInsets.all(AppTokens.s16),
          child: Center(child: CircularProgressIndicator()),
        ),
        error: (e, _) => Padding(
          padding: const EdgeInsets.all(AppTokens.s16),
          child: Text('No se pudieron cargar las cajas: $e'),
        ),
        data: (overviews) {
          if (overviews.isEmpty) {
            return const Padding(
              padding: EdgeInsets.all(AppTokens.s20),
              child: Text(
                'No hay cajas abiertas en este momento.',
                style: TextStyle(color: AppTokens.mutedForeground),
              ),
            );
          }
          final totalSold = overviews.fold<double>(
            0,
            (sum, o) => sum + o.metrics.netCollected,
          );
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              LayoutBuilder(
                builder: (context, constraints) => SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      minWidth: constraints.maxWidth.isFinite
                          ? constraints.maxWidth
                          : 0,
                    ),
                    child: DataTable(
                  columns: const [
                    DataColumn(label: Text('Caja')),
                    DataColumn(label: Text('Cajero')),
                    DataColumn(label: Text('Apertura')),
                    DataColumn(
                      label: Text('Monto apertura'),
                      numeric: true,
                    ),
                    DataColumn(label: Text('Vendido'), numeric: true),
                    DataColumn(label: Text('Gastos'), numeric: true),
                    DataColumn(
                      label: Text('Efectivo esperado'),
                      numeric: true,
                    ),
                  ],
                  rows: [
                    for (final o in overviews)
                      DataRow(cells: [
                        DataCell(Text(o.registerName ?? '-')),
                        DataCell(Text(
                          o.cashierName,
                          style: const TextStyle(
                            fontWeight: FontWeight.w600,
                          ),
                        )),
                        DataCell(Text(formatDateTime(o.session.openedAt))),
                        DataCell(Text(money(o.session.openingAmount))),
                        DataCell(Text(
                          money(o.metrics.netCollected),
                          style: const TextStyle(
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF16A34A),
                          ),
                        )),
                        DataCell(Text(money(o.metrics.totalExpenses))),
                        DataCell(Text(
                          money(o.expectedCash),
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        )),
                      ]),
                  ],
                    ),
                  ),
                ),
              ),
              // Footer de ancho completo: etiqueta a la izquierda y total a la
              // derecha, con borde superior, para que cubra toda la fila.
              Container(
                width: double.infinity,
                margin: const EdgeInsets.only(top: AppTokens.s8),
                padding: const EdgeInsets.symmetric(
                  horizontal: AppTokens.s16,
                  vertical: AppTokens.s12,
                ),
                decoration: const BoxDecoration(
                  color: Color(0xFFF8FAFC),
                  border: Border(top: BorderSide(color: AppTokens.border)),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      'Total vendido por todas las cajas',
                      style: TextStyle(
                        color: AppTokens.mutedForeground,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      money(totalSold),
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w900,
                        color: Color(0xFF2563EB),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// Lo que ve el cajero cuando no tiene permiso de cuadre: sabe con cuánto
/// abrió (su responsabilidad) y nada más. Sin esperado, sin totales por
/// método, sin diferencia.
class _BlindCloseNotice extends StatelessWidget {
  const _BlindCloseNotice({required this.openingAmount});

  final double openingAmount;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(AppTokens.s16),
      decoration: BoxDecoration(
        color: const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(AppTokens.radius),
        border: Border.all(color: AppTokens.border),
      ),
      child: Row(
        children: [
          const Icon(
            Icons.lock_outline,
            size: 20,
            color: AppTokens.mutedForeground,
          ),
          const SizedBox(width: AppTokens.s12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Apertura: ${money(openingAmount)}',
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                const Text(
                  'Al cerrar, cuenta el efectivo por denominación y decláralo. '
                  'Puedes imprimir tu desglose.',
                  style: TextStyle(
                    fontSize: 12,
                    color: AppTokens.mutedForeground,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Selector de caja del panel "Sesiones recientes".
///
/// Por defecto sigue la caja que el usuario tiene abierta en el POS: estando
/// en la caja 1 no deben aparecer los cierres de la caja 2. Admin y supervisor
/// pueden saltar a otra caja o ver todas.
class _RecentSessionsRegisterFilter extends ConsumerWidget {
  const _RecentSessionsRegisterFilter();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final registers = ref.watch(cashRegistersProvider).valueOrNull ?? const [];
    final selected = ref.watch(recentSessionsRegisterFilterProvider);
    // Una caja que ya no está en el catálogo (desactivada) dejaría el
    // Dropdown con un value fuera de sus items y eso lanza en build.
    final value = selected == null ||
            selected == kAllCashRegisters ||
            registers.any((r) => r.id == selected)
        ? selected
        : null;

    return DropdownButtonHideUnderline(
      child: DropdownButton<String?>(
        value: value,
        isDense: true,
        borderRadius: BorderRadius.circular(AppTokens.radius),
        style: const TextStyle(
          fontSize: 13,
          color: AppTokens.foreground,
          fontWeight: FontWeight.w600,
        ),
        onChanged: (next) => ref
            .read(recentSessionsRegisterFilterProvider.notifier)
            .state = next,
        items: [
          const DropdownMenuItem<String?>(
            value: null,
            child: Text('Caja en uso'),
          ),
          const DropdownMenuItem<String?>(
            value: kAllCashRegisters,
            child: Text('Todas las cajas'),
          ),
          for (final register in registers)
            DropdownMenuItem<String?>(
              value: register.id,
              child: Text(register.name),
            ),
        ],
      ),
    );
  }
}
