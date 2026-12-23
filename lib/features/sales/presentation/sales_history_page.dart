import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/tokens.dart';
import '../../../shared/formatters/formatters.dart';
import '../../../shared/widgets/empty_state.dart';
import '../../../shared/widgets/module_page.dart';
import '../../../shared/widgets/pagination_bar.dart';
import '../../../shared/widgets/print_receipt_dialog.dart';
import '../../../shared/widgets/app_snackbar.dart' show friendlyErrorMessage;
import '../../../shared/widgets/role_gate.dart';
import '../../../shared/widgets/ui_custom.dart';
import '../../cash_register/presentation/cash_register_filter_chip.dart';
import '../../cash_register/presentation/cash_register_providers.dart'
    show cashRegisterDataProvider, cashRegistersProvider;
import '../../clients/presentation/clients_providers.dart'
    show clientCreditBalancesProvider;
import '../../dashboard/presentation/dashboard_providers.dart'
    show dashboardSalesProviders;
import '../../fiscal_documents/data/fiscal_labels.dart';
import '../../inventory/data/file_io_helper.dart';
import '../../reports/export/report_export_service.dart';
import '../../settings/presentation/app_settings_providers.dart';
import '../../settings/presentation/settings_providers.dart'
    show companyEcfSettingsProvider;
import '../../shell/presentation/shell_providers.dart'
    show shellCurrentBranchNameProvider;
import '../data/sales_history_repository.dart';
import 'sales_history_export.dart';
import 'return_edit_dialog.dart';
import 'sales_history_providers.dart';
import 'sales_providers.dart';
import 'credit_note_rules.dart';

class SalesHistoryPage extends ConsumerStatefulWidget {
  const SalesHistoryPage({super.key});

  @override
  ConsumerState<SalesHistoryPage> createState() => _SalesHistoryPageState();
}

class _SalesHistoryPageState extends ConsumerState<SalesHistoryPage> {
  final _searchController = TextEditingController();

  @override
  void initState() {
    super.initState();
    final initial = ref.read(salesHistoryFilterProvider).search;
    _searchController.text = initial;
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  void _setFilter(SalesHistoryFilter Function(SalesHistoryFilter) update) {
    final current = ref.read(salesHistoryFilterProvider);
    ref.read(salesHistoryFilterProvider.notifier).state = update(current);
    ref.read(salesHistoryPageIndexProvider.notifier).state = 0;
  }

  @override
  Widget build(BuildContext context) {
    final filter = ref.watch(salesHistoryFilterProvider);
    final pageIndex = ref.watch(salesHistoryPageIndexProvider);
    final pageAsync = ref.watch(salesHistoryPageProvider);
    // La ganancia es información gerencial: el cajero NO la ve.
    final canViewProfit = ref.watch(canViewProfitProvider);

    return ModulePage(
      title: 'Historial de ventas',
      description:
          'Buscar, ver detalle, reimprimir o editar ventas y devoluciones.',
      actions: [
        const _ExportPdfButton(),
        OutlinedButton.icon(
          onPressed: () {
            ref.invalidate(salesHistoryPageProvider);
          },
          icon: const Icon(Icons.refresh, size: 18),
          label: const Text('Actualizar'),
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _FiltersBar(
            filter: filter,
            searchController: _searchController,
            onChanged: _setFilter,
          ),
          const SizedBox(height: AppTokens.s16),
          pageAsync.when(
            loading: () => const _HistoryLoading(),
            // Nunca el error técnico (57014 y compañía): se reintentó solo
            // y, si aun así no respondió, se dice en palabras.
            error: (e, _) {
              debugPrint('Historial de ventas: $e');
              return ErrorCard(
                message: isTransientLoadError(e)
                    ? 'El historial está tardando más de lo normal y no '
                        'terminó de cargar. Toca "Reintentar" en un momento.'
                    : 'No se pudo cargar el historial. Toca "Reintentar".',
                onRetry: () => ref.invalidate(salesHistoryPageProvider),
              );
            },
            data: (page) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                DataTableShell(
                  scrollable: false,
                  title: 'Ventas y devoluciones',
                  child: page.rows.isEmpty
                      ? const Padding(
                          padding: EdgeInsets.all(AppTokens.s20),
                          child: Text(
                            'No hay documentos con esos filtros.',
                            style: TextStyle(
                              color: AppTokens.mutedForeground,
                            ),
                          ),
                        )
                      : FlexTable(
                          // La columna Ganancia y su celda se agregan/quitan
                          // JUNTAS: FlexTable exige el mismo conteo.
                          columns: [
                            const FlexTableColumn(label: 'Fecha'),
                            const FlexTableColumn(label: 'Número', flex: 2),
                            const FlexTableColumn(label: 'Cliente', flex: 2),
                            const FlexTableColumn(label: 'NCF'),
                            const FlexTableColumn(label: 'Estado'),
                            const FlexTableColumn(label: 'Caja', flex: 2),
                            const FlexTableColumn(label: 'Cobro', flex: 2),
                            // Ancho mínimo: en pantallas de laptop el monto
                            // se partía en renglones ("1,335.0" y "0").
                            const FlexTableColumn(
                              label: 'Total',
                              numeric: true,
                              minWidth: _amountColumnWidth,
                            ),
                            if (canViewProfit)
                              const FlexTableColumn(
                                label: 'Ganancia',
                                numeric: true,
                                minWidth: _amountColumnWidth,
                              ),
                            const FlexTableColumn(label: 'Acción', flex: 2),
                          ],
                          // Las devoluciones se pintan con un rojo muy suave
                          // para distinguirlas de un vistazo.
                          rowColors: page.rows
                              .map<Color?>(
                                (row) => row.isReturn
                                    ? AppTokens.destructive.withValues(
                                        alpha: 0.06,
                                      )
                                    : null,
                              )
                              .toList(growable: false),
                          rows: page.rows
                              .map((row) => [
                                    Text(formatDate(row.saleDate)),
                                    Text(
                                      row.saleNumber,
                                      style: const TextStyle(
                                        fontFamily: 'monospace',
                                        fontSize: 12,
                                      ),
                                    ),
                                    Text(row.clientName ?? 'Cliente General'),
                                    Text(
                                      // La proforma no tiene NCF: se ve su
                                      // número PRF.
                                      row.ncf ?? row.proformaNumber ?? '-',
                                      style: const TextStyle(
                                        fontFamily: 'monospace',
                                        fontSize: 12,
                                      ),
                                    ),
                                    row.isProforma
                                        ? Wrap(
                                            spacing: 4,
                                            runSpacing: 4,
                                            children: [
                                              _StatusChip(status: row.status),
                                              const _ProformaChip(),
                                            ],
                                          )
                                        : _StatusChip(status: row.status),
                                    Text(row.cashRegisterName ?? '—'),
                                    _paymentMethodsCell(
                                        row.paymentMethod, row.status),
                                    _AmountCell(
                                      row.totalAmount,
                                      style: TextStyle(
                                        fontWeight: FontWeight.w700,
                                        color: row.totalAmount < 0
                                            ? AppTokens.destructive
                                            : null,
                                      ),
                                    ),
                                    if (canViewProfit)
                                      _AmountCell(
                                        row.profit,
                                        style: TextStyle(
                                          fontWeight: FontWeight.w600,
                                          color: row.profit < 0
                                              ? AppTokens.destructive
                                              : AppTokens.success,
                                        ),
                                      ),
                                    _RowActions(row: row),
                                  ])
                              .toList(growable: false),
                        ),
                ),
                const SizedBox(height: AppTokens.s12),
                PaginationBar(
                  pageIndex: pageIndex,
                  pageSize: SalesHistoryRepository.pageSize,
                  hasMore: page.hasMore,
                  rowsInPage: page.rows.length,
                  onPageChanged: (index) => ref
                      .read(salesHistoryPageIndexProvider.notifier)
                      .state = index,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// PDF con TODO lo que trae el filtro activo, no solo la página en
/// pantalla (hasta [SalesHistoryRepository.exportMaxRows] documentos).
class _ExportPdfButton extends ConsumerStatefulWidget {
  const _ExportPdfButton();

  @override
  ConsumerState<_ExportPdfButton> createState() => _ExportPdfButtonState();
}

class _ExportPdfButtonState extends ConsumerState<_ExportPdfButton> {
  bool _busy = false;

  Future<void> _export() async {
    setState(() => _busy = true);
    try {
      final filter = ref.read(salesHistoryFilterProvider);
      final includeProfit = ref.read(canViewProfitProvider);
      final branchName = ref.read(shellCurrentBranchNameProvider).valueOrNull;
      final registers = ref.read(cashRegistersProvider).valueOrNull ?? const [];
      final registerName = registers
          .where((r) => r.id == filter.cashRegisterId)
          .map((r) => r.name)
          .firstOrNull;

      final result = await ref
          .read(salesHistoryRepositoryProvider)
          .fetchAll(filter: filter);
      final bytes = await ReportExportService().renderBytes(
        data: salesHistoryReport(
          rows: result.rows,
          filter: filter,
          includeProfit: includeProfit,
          truncated: result.hasMore,
          cashRegisterName: registerName,
        ),
        format: ReportExportFormat.pdf,
        settings: await ref.read(appSettingsProvider.future),
        branchName: branchName,
      );
      final saved = await FileIoHelper.saveBytes(
        bytes: bytes,
        fileName: 'historial_ventas_${_fileStamp(DateTime.now())}.pdf',
        extension: 'pdf',
        dialogTitle: 'Guardar historial de ventas',
      );
      if (!mounted || !saved) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            result.hasMore
                ? 'PDF exportado con los ${qty(result.rows.length)} '
                    'documentos más recientes.'
                : 'PDF exportado.',
          ),
        ),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('No se pudo exportar el PDF: $error')),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return OutlinedButton.icon(
      onPressed: _busy ? null : _export,
      icon: _busy
          ? const SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(Icons.picture_as_pdf_outlined, size: 18),
      label: const Text('PDF'),
    );
  }
}

String _fileStamp(DateTime d) => '${d.year}'
    '${d.month.toString().padLeft(2, '0')}'
    '${d.day.toString().padLeft(2, '0')}';

/// Celda de cobro. Si hubo varios métodos (ej. "cash,transfer"), los muestra
/// uno debajo del otro. Si no hay pagos pero la venta es a crédito, "Crédito".
Widget _paymentMethodsCell(String? method, String status) {
  return Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    children: [
      for (final l in salesHistoryPaymentLabels(method, status))
        Text(l, style: const TextStyle(fontSize: 13)),
    ],
  );
}

// ─────────────────────────────────────────────────────────────────────────
// Filtros: fechas + búsqueda + status
// ─────────────────────────────────────────────────────────────────────────

class _FiltersBar extends StatelessWidget {
  const _FiltersBar({
    required this.filter,
    required this.searchController,
    required this.onChanged,
  });

  final SalesHistoryFilter filter;
  final TextEditingController searchController;
  final void Function(SalesHistoryFilter Function(SalesHistoryFilter))
      onChanged;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: AppTokens.s12,
      runSpacing: AppTokens.s8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        SizedBox(
          width: 280,
          child: TextField(
            controller: searchController,
            onSubmitted: (v) => onChanged((f) => f.copyWith(search: v)),
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.search, size: 18),
              hintText: 'Número de venta, NCF o IMEI',
              isDense: true,
              border: const OutlineInputBorder(),
              suffixIcon: filter.search.isEmpty
                  ? null
                  : IconButton(
                      icon: const Icon(Icons.close, size: 16),
                      onPressed: () {
                        searchController.clear();
                        onChanged((f) => f.copyWith(search: ''));
                      },
                    ),
            ),
          ),
        ),
        _DateChip(
          label: 'Desde',
          value: filter.from,
          onChanged: (d) => onChanged((f) =>
              d == null ? f.copyWith(clearFrom: true) : f.copyWith(from: d)),
        ),
        _DateChip(
          label: 'Hasta',
          value: filter.to,
          onChanged: (d) => onChanged((f) =>
              d == null ? f.copyWith(clearTo: true) : f.copyWith(to: d)),
        ),
        _StatusFilter(
          active: filter.statuses,
          onChanged: (s) => onChanged((f) => f.copyWith(statuses: s)),
        ),
        FilterChip(
          label: const Text('Proformas'),
          tooltip: 'Solo facturas proforma sin comprobante fiscal',
          selected: filter.proformaOnly,
          onSelected: (v) => onChanged((f) => f.copyWith(proformaOnly: v)),
        ),
        CashRegisterFilterChip(
          selectedId: filter.cashRegisterId,
          onChanged: (id) => onChanged(
            (f) => id == null
                ? f.copyWith(clearCashRegister: true)
                : f.copyWith(cashRegisterId: id),
          ),
        ),
      ],
    );
  }
}

class _DateChip extends StatelessWidget {
  const _DateChip({
    required this.label,
    required this.value,
    required this.onChanged,
  });

  final String label;
  final DateTime? value;
  final ValueChanged<DateTime?> onChanged;

  @override
  Widget build(BuildContext context) {
    return OutlinedButton.icon(
      onPressed: () async {
        final now = DateTime.now();
        final picked = await showDatePicker(
          context: context,
          initialDate: value ?? now,
          firstDate: DateTime(now.year - 5),
          lastDate: DateTime(now.year + 1),
        );
        if (picked != null) onChanged(picked);
      },
      icon: const Icon(Icons.calendar_today, size: 16),
      label: Text(
        value == null ? label : '$label: ${formatDate(value!)}',
      ),
    );
  }
}

class _StatusFilter extends StatelessWidget {
  const _StatusFilter({required this.active, required this.onChanged});

  final List<String> active;
  final ValueChanged<List<String>> onChanged;

  static const _options = {
    'completed': 'Pagadas',
    'credit': 'A crédito',
    'pending': 'Pendientes',
    'returned': 'Devoluciones',
  };

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 6,
      children: _options.entries.map((entry) {
        final selected = active.contains(entry.key);
        return FilterChip(
          label: Text(entry.value),
          selected: selected,
          onSelected: (s) {
            final next = List<String>.from(active);
            if (s) {
              next.add(entry.key);
            } else {
              next.remove(entry.key);
            }
            onChanged(next);
          },
        );
      }).toList(growable: false),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────
// Chip de estado
// ─────────────────────────────────────────────────────────────────────────

class _StatusChip extends StatelessWidget {
  const _StatusChip({required this.status});

  final String status;

  @override
  Widget build(BuildContext context) {
    final label = salesHistoryStatusLabel(status);
    final color = switch (status) {
      'completed' => const Color(0xFF16A34A),
      'credit' => const Color(0xFFF59E0B),
      'pending' => const Color(0xFF6B7280),
      'voided' => const Color(0xFFEF4444),
      'returned' => AppTokens.destructive,
      _ => AppTokens.mutedForeground,
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: color,
          fontWeight: FontWeight.w700,
          fontSize: 11,
        ),
      ),
    );
  }
}

/// Marca de factura proforma (venta sin NCF, migración 110).
class _ProformaChip extends StatelessWidget {
  const _ProformaChip();

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.tertiary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        'Proforma',
        style: TextStyle(
          color: color,
          fontWeight: FontWeight.w700,
          fontSize: 11,
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────
// Acciones por fila
// ─────────────────────────────────────────────────────────────────────────

class _RowActions extends ConsumerWidget {
  const _RowActions({required this.row});

  final SalesHistoryRow row;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Devoluciones: no se anulan (para revertirlas hay que hacer una venta
    // nueva). Se ven y se imprimen como NOTA DE CRÉDITO, y admin/supervisor
    // las corrigen (migración 126: quitar líneas, cantidades, precio,
    // método y notas).
    if (row.isReturn) {
      final canEditReturn = ref.watch(roleAccessProvider).canVoidSale;
      return Wrap(
        spacing: 4,
        children: [
          IconButton(
            tooltip: 'Ver detalle de la devolución',
            icon: const Icon(Icons.visibility_outlined, size: 18),
            visualDensity: VisualDensity.compact,
            onPressed: () => _showDetail(context, ref, row),
          ),
          IconButton(
            tooltip: 'Imprimir devolución',
            icon: const Icon(Icons.print_outlined, size: 18),
            visualDensity: VisualDensity.compact,
            onPressed: () => _printReturn(context, ref, row.id),
          ),
          if (canEditReturn)
            IconButton(
              tooltip: 'Editar devolución',
              icon: const Icon(Icons.edit_note, size: 20),
              visualDensity: VisualDensity.compact,
              onPressed: () => _editReturn(context, ref, row),
            ),
          // Sin comprobante: si la factura tenía NCF de papel, se le puede
          // poner el B04 que no salió (migración 129).
          if (canEditReturn && (row.ncf ?? '').trim().isEmpty)
            IconButton(
              tooltip: 'Asignar comprobante B04',
              icon: const Icon(Icons.receipt_long_outlined, size: 18),
              visualDensity: VisualDensity.compact,
              onPressed: () => _assignReturnB04(context, ref, row),
            ),
        ],
      );
    }

    // Cuentas GUARDADAS (pendientes): acciones propias — reabrir para cobrar,
    // imprimir la cuenta o descartarla (devuelve el stock reservado). No
    // aplica editar/anular porque todavía no es una venta real.
    if (row.status == 'pending') {
      return Wrap(
        spacing: 4,
        children: [
          IconButton(
            tooltip: 'Ver detalle',
            icon: const Icon(Icons.visibility_outlined, size: 18),
            visualDensity: VisualDensity.compact,
            onPressed: () => _showDetail(context, ref, row),
          ),
          IconButton(
            tooltip: 'Imprimir cuenta guardada',
            icon: const Icon(Icons.print_outlined, size: 18),
            visualDensity: VisualDensity.compact,
            onPressed: () => _reprint(context, ref, row.id, allowPending: true),
          ),
          FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFF22C55E),
              padding: const EdgeInsets.symmetric(horizontal: 12),
              visualDensity: VisualDensity.compact,
            ),
            icon: const Icon(Icons.play_arrow, size: 18),
            label: const Text('Reabrir'),
            onPressed: () => _reopenHeldSale(context, ref, row),
          ),
          IconButton(
            tooltip: 'Descartar cuenta (devuelve stock)',
            icon: const Icon(
              Icons.delete_outline,
              size: 18,
              color: AppTokens.error,
            ),
            visualDensity: VisualDensity.compact,
            onPressed: () => _discardHeldSale(context, ref, row),
          ),
        ],
      );
    }

    // Una venta anulada ya no se toca: editarla o volver a anularla solo
    // devuelve un error del RPC. Se queda en el historial para consultarla e
    // imprimirla — que desde la migración 88 vuelve a mostrar sus artículos.
    final isVoided = row.status == 'voided';
    // Anular devuelve stock y borra los pagos: es una acción de gerencia. El
    // RPC exige el mismo permiso, así que esto oculta el botón en vez de
    // dejar que el usuario lo apriete y choque contra un error.
    final canVoid = ref.watch(canVoidSaleProvider);
    // Editar la venta completa ya lo bloqueaba el RPC (admin o supervisor);
    // el gate evita el error confuso de apretar y que no pase nada.
    final canEdit = ref.watch(roleAccessProvider).canVoidSale;
    // Convertir la proforma en comprobante (migración 110): solo cobrada o a
    // crédito, y con el permiso (de fábrica, el admin).
    final canConvert = row.isProforma &&
        (row.status == 'completed' || row.status == 'credit') &&
        ref.watch(canConvertProformaProvider);

    return Wrap(
      spacing: 4,
      children: [
        IconButton(
          tooltip: 'Ver detalle',
          icon: const Icon(Icons.visibility_outlined, size: 18),
          visualDensity: VisualDensity.compact,
          onPressed: () => _showDetail(context, ref, row),
        ),
        // Anulada: lo que se imprime es su nota de crédito B04, si la tiene.
        IconButton(
          tooltip: isVoided ? 'Imprimir nota de crédito' : 'Reimprimir',
          icon: const Icon(Icons.print_outlined, size: 18),
          visualDensity: VisualDensity.compact,
          onPressed: () => isVoided
              ? _printSaleDocument(context, ref, row.id, voidCreditNote: true)
              : _reprint(context, ref, row.id),
        ),
        if (!isVoided)
          IconButton(
            tooltip: 'Editar notas / cliente',
            icon: const Icon(Icons.edit_outlined, size: 18),
            visualDensity: VisualDensity.compact,
            onPressed: () => _editMetadata(context, ref, row),
          ),
        if (!isVoided && canEdit)
          IconButton(
            tooltip: 'Editar venta completa',
            icon: const Icon(Icons.edit_note, size: 20),
            visualDensity: VisualDensity.compact,
            onPressed: () =>
                context.go('/ventas/historial/${row.id}/editar'),
          ),
        if (!isVoided && canVoid)
          IconButton(
            tooltip: 'Eliminar (anular y devolver stock)',
            icon: const Icon(
              Icons.delete_outline,
              size: 18,
              color: AppTokens.error,
            ),
            visualDensity: VisualDensity.compact,
            onPressed: () => _voidSale(context, ref, row),
          ),
        if (canConvert)
          IconButton(
            tooltip: 'Convertir en comprobante fiscal',
            icon: const Icon(Icons.receipt_long_outlined, size: 18),
            visualDensity: VisualDensity.compact,
            onPressed: () => _convertProforma(context, ref, row),
          ),
      ],
    );
  }

  /// Le pone comprobante fiscal a una proforma: elige el tipo, la base toma
  /// el NCF siguiente y se ofrece reimprimirla ya como factura.
  Future<void> _convertProforma(
    BuildContext context,
    WidgetRef ref,
    SalesHistoryRow row,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    final receiptType = await showDialog<String>(
      context: context,
      builder: (_) => _ConvertProformaDialog(row: row),
    );
    if (receiptType == null || !context.mounted) return;
    try {
      final ncf = await ref.read(salesRepositoryProvider).convertProformaToReceipt(
            saleId: row.id,
            receiptType: receiptType,
          );
      ref.invalidate(salesHistoryPageProvider);
      // Sin botón "Imprimir" en el aviso: al refrescar la lista esta fila se
      // reconstruye y su context ya no sirve para abrir la impresión.
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            'Proforma ${row.proformaNumber ?? row.saleNumber} convertida: '
            'NCF $ncf. Reimprímela para entregarla como factura.',
          ),
        ),
      );
    } catch (error) {
      messenger.showSnackBar(
        SnackBar(content: Text('No se pudo convertir la proforma: $error')),
      );
    }
  }

  /// Reabre una cuenta guardada: carga sus productos al carrito del POS y
  /// navega a Ventas. Al completarla allí, el POS descarta esta pendiente
  /// (devuelve su stock) y registra la venta real.
  Future<void> _reopenHeldSale(
    BuildContext context,
    WidgetRef ref,
    SalesHistoryRow row,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final draft =
          await ref.read(salesRepositoryProvider).loadHeldSaleForReopen(row.id);
      if (draft == null || draft.items.isEmpty) {
        messenger.showSnackBar(const SnackBar(
          content: Text('No se pudo cargar la cuenta (sin productos válidos).'),
        ));
        return;
      }
      // Carga el carrito en el draft del POS y marca la cuenta como reabierta
      // (heldSaleId viaja en el draft y sobrevive recargas en web).
      final saleDraft = SaleDraft(
        items: draft.items,
        receiptType: draft.receiptType,
        clientId: draft.clientId,
        notes: draft.notes,
        invoiceDetails: draft.invoiceDetails,
        heldSaleId: row.id,
      );
      ref.read(saleDraftProvider.notifier).state = saleDraft;
      saveSaleDraftToStore(saleDraft);
      // El POS puede seguir montado debajo en el stack del shell (historial
      // es ruta hija de /ventas): avisarle que re-hidrate el carrito.
      ref.read(saleDraftReloadTickProvider.notifier).state++;
      if (!context.mounted) return;
      context.go('/ventas');
    } catch (error) {
      messenger.showSnackBar(
        SnackBar(content: Text('No se pudo reabrir la cuenta: $error')),
      );
    }
  }

  /// Descarta una cuenta guardada: devuelve el stock reservado y la elimina.
  Future<void> _discardHeldSale(
    BuildContext context,
    WidgetRef ref,
    SalesHistoryRow row,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    final saleLabel =
        row.saleNumber.isEmpty ? row.id.substring(0, 8) : row.saleNumber;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Descartar cuenta guardada'),
        content: Text(
          '¿Descartar la cuenta $saleLabel?\n\n'
          'Se devolverá el stock reservado y la cuenta desaparecerá del '
          'historial. Esta acción no se puede deshacer.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppTokens.error),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Descartar'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    try {
      await ref.read(salesRepositoryProvider).discardHeldSale(row.id);
      ref.invalidate(salesHistoryPageProvider);
      messenger.showSnackBar(
        const SnackBar(content: Text('Cuenta descartada y stock devuelto.')),
      );
    } catch (error) {
      messenger.showSnackBar(
        SnackBar(content: Text('No se pudo descartar: $error')),
      );
    }
  }

  Future<void> _voidSale(
    BuildContext context,
    WidgetRef ref,
    SalesHistoryRow row,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    final saleLabel = row.saleNumber.isEmpty
        ? row.id.substring(0, 8)
        : row.saleNumber;
    final ncf = (row.ncf ?? '').trim().toUpperCase();
    // e-CF: la E34 sale sola al anular (migración 107).
    final isElectronic = ncf.startsWith('E');
    // Papel con cliente que usa el NCF: se pregunta si va B04 (migración 129).
    final asksCreditNote = voidAsksCreditNote(ncf);
    final choice = await showDialog<_VoidChoice>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Anular venta'),
        content: Text(
          '¿Anular la venta $saleLabel?\n\n'
          'Esto va a:\n'
          '• Devolver el stock de los productos vendidos\n'
          '• Borrar los pagos asociados\n'
          '• Marcar la venta como anulada\n'
          '${isElectronic ? '• Emitir la nota de crédito E34 y enviarla a la DGII\n' : ''}'
          '\nLa acción no se puede deshacer.'
          '${asksCreditNote ? '\n\nEsta venta tiene el comprobante $ncf. '
              '¿Deseas emitir una nota de crédito B04 que lo anule?' : ''}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancelar'),
          ),
          if (asksCreditNote) ...[
            OutlinedButton(
              onPressed: () => Navigator.pop(ctx, _VoidChoice.plain),
              child: const Text('Anular sin nota de crédito'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: AppTokens.error),
              onPressed: () => Navigator.pop(ctx, _VoidChoice.withCreditNote),
              child: const Text('Anular y emitir B04'),
            ),
          ] else
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: AppTokens.error),
              onPressed: () => Navigator.pop(ctx, _VoidChoice.plain),
              child: const Text('Anular venta'),
            ),
        ],
      ),
    );
    if (choice == null) return;

    final VoidSaleResult result;
    try {
      result = await ref.read(salesHistoryRepositoryProvider).voidSale(
            row.id,
            issueCreditNote: choice == _VoidChoice.withCreditNote,
          );
    } catch (error) {
      messenger.showSnackBar(
        SnackBar(
          content: Text('No se pudo anular: ${friendlyErrorMessage(error)}'),
        ),
      );
      return;
    }
    ref.invalidate(salesHistoryPageProvider);

    final message = voidResultMessage(result);
    if (result.kind == 'B04' && result.issued) {
      if (!context.mounted) return;
      final print = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Venta anulada'),
          content: Text(message),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cerrar'),
            ),
            FilledButton.icon(
              icon: const Icon(Icons.print_outlined, size: 18),
              label: const Text('Imprimir nota de crédito'),
              onPressed: () => Navigator.pop(ctx, true),
            ),
          ],
        ),
      );
      if (print == true && context.mounted) {
        await _printSaleDocument(context, ref, row.id, voidCreditNote: true);
      }
      return;
    }
    if (result.kind == 'E34' && !result.issued) {
      // Falta la E34: hay que hacer algo (secuencia, confirmar la DGII).
      if (!context.mounted) return;
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          icon: const Icon(Icons.warning_amber_rounded,
              color: AppTokens.warning),
          title: const Text('Venta anulada sin E34'),
          content: Text(message),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Entendido'),
            ),
          ],
        ),
      );
      return;
    }
    messenger.showSnackBar(SnackBar(content: Text(message)));
  }


  Future<void> _showDetail(
    BuildContext context,
    WidgetRef ref,
    SalesHistoryRow row,
  ) async {
    await showDialog(
      context: context,
      builder: (_) =>
          _SaleDetailDialog(docId: row.id, isReturn: row.isReturn),
    );
  }

  Future<void> _printReturn(
    BuildContext context,
    WidgetRef ref,
    String returnId,
  ) =>
      _printSaleDocument(context, ref, returnId, isReturn: true);

  Future<void> _editReturn(
    BuildContext context,
    WidgetRef ref,
    SalesHistoryRow row,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    final result = await showDialog<ReturnEditResult>(
      context: context,
      barrierDismissible: false,
      builder: (_) => ReturnEditDialog(returnId: row.id),
    );
    if (result == null) return;
    // Cambian stock, caja, saldo a favor y deuda del cliente.
    ref.invalidate(salesHistoryPageProvider);
    ref.invalidate(salesHistoryDetailProvider((id: row.id, isReturn: true)));
    ref.invalidate(salesProductsProvider);
    ref.invalidate(cashRegisterDataProvider);
    ref.invalidate(clientCreditBalancesProvider);
    final clientId = row.clientId;
    if (clientId != null && clientId.isNotEmpty) {
      ref.invalidate(clientCreditBalanceProvider(clientId));
    }
    dashboardSalesProviders.forEach(ref.invalidate);
    final changed = (result.previousTotal - result.totalAmount).abs() > 0.005;
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          'Devolución ${result.returnNumber} corregida'
          '${changed ? ': ${money(result.previousTotal)} → '
              '${money(result.totalAmount)}' : ''}.',
        ),
      ),
    );
  }

  /// Le pone a la devolución el B04 que no le salió al procesarla.
  Future<void> _assignReturnB04(
    BuildContext context,
    WidgetRef ref,
    SalesHistoryRow row,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    final repo = ref.read(salesHistoryRepositoryProvider);
    final ReturnCreditNoteInfo? info;
    try {
      info = await repo.fetchReturnCreditNoteInfo(row.id);
    } catch (error) {
      messenger.showSnackBar(
        SnackBar(content: Text(friendlyErrorMessage(error))),
      );
      return;
    }
    if (info == null) {
      messenger.showSnackBar(
        const SnackBar(content: Text('No se encontró la devolución.')),
      );
      return;
    }
    final blocker = returnB04Blocker(info);
    if (blocker != null) {
      messenger.showSnackBar(SnackBar(content: Text(blocker)));
      return;
    }
    if (!context.mounted) return;

    final date = info.returnDate;
    final late = returnB04IsLate(date, DateTime.now());
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Asignar comprobante B04'),
        content: Text(
          '¿Asignarle una nota de crédito B04 a la devolución '
          '${info!.returnNumber}?\n\n'
          '• Modifica el NCF ${info.originalNcf} de la factura '
          '${info.originalSaleNumber}\n'
          '• Sale con la fecha de la devolución'
          '${date == null ? '' : ' (${formatDate(date)})'}\n'
          '• Gasta un número de la secuencia B04'
          '${late ? '\n\nOjo: la devolución es de un mes anterior. La B04 '
              'va en el 607 de ese mes: si ya lo enviaste, hay que '
              'rectificarlo.' : ''}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Asignar B04'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    final String ncf;
    try {
      ncf = await repo.assignReturnCreditNote(row.id);
    } catch (error) {
      messenger.showSnackBar(
        SnackBar(
          content: Text('No se asignó el B04: ${friendlyErrorMessage(error)}'),
        ),
      );
      return;
    }
    ref.invalidate(salesHistoryPageProvider);
    ref.invalidate(salesHistoryDetailProvider((id: row.id, isReturn: true)));
    if (!context.mounted) return;
    final print = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('B04 asignado'),
        content: Text(
          'La devolución ${info!.returnNumber} ya tiene la nota de crédito '
          '$ncf (modifica el ${info.originalNcf}).',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cerrar'),
          ),
          FilledButton.icon(
            icon: const Icon(Icons.print_outlined, size: 18),
            label: const Text('Imprimir nota de crédito'),
            onPressed: () => Navigator.pop(ctx, true),
          ),
        ],
      ),
    );
    if (print == true && context.mounted) {
      await _printReturn(context, ref, row.id);
    }
  }

  Future<void> _reprint(
    BuildContext context,
    WidgetRef ref,
    String saleId, {
    bool allowPending = false,
  }) =>
      _printSaleDocument(context, ref, saleId, allowPending: allowPending);

  Future<void> _editMetadata(
    BuildContext context,
    WidgetRef ref,
    SalesHistoryRow row,
  ) async {
    final result = await showDialog<_MetadataEditResult>(
      context: context,
      builder: (_) => _MetadataEditDialog(row: row),
    );
    if (result == null || !context.mounted) return;

    try {
      await ref.read(salesHistoryRepositoryProvider).updateSaleMetadata(
            saleId: row.id,
            notes: result.notes,
            clientId: result.clientId,
            clearClient: result.clearClient,
          );
      ref.invalidate(salesHistoryPageProvider);
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Venta ${row.saleNumber} actualizada.')),
      );
    } catch (e) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('No se pudo actualizar: $e')),
      );
    }
  }
}

/// Cómo se anula: sin nota de crédito, o con B04 (venta con NCF B01/B14/B15).
enum _VoidChoice { plain, withCreditNote }

/// Ancho mínimo de las columnas Total y Ganancia (16 px de padding por lado
/// + espacio para "999,999.00").
const double _amountColumnWidth = 116;

/// Monto de la tabla sin "RD$" y en un solo renglón, como en la factura A4:
/// si no cabe se achica en vez de partirse.
class _AmountCell extends StatelessWidget {
  const _AmountCell(this.amount, {required this.style});

  final double amount;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    return FittedBox(
      fit: BoxFit.scaleDown,
      alignment: Alignment.centerRight,
      child: Text(
        moneyPlain(amount),
        maxLines: 1,
        softWrap: false,
        style: style,
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────
// Dialogo: detalle de venta
// ─────────────────────────────────────────────────────────────────────────

/// Reimprime una venta (o devolución, con [isReturn]) con la vista previa de
/// siempre. [allowPending] deja imprimir una cuenta guardada;
/// [voidCreditNote], la nota de crédito B04 de una venta anulada.
Future<void> _printSaleDocument(
  BuildContext context,
  WidgetRef ref,
  String docId, {
  bool isReturn = false,
  bool allowPending = false,
  bool voidCreditNote = false,
}) async {
  try {
    final salesRepo = ref.read(salesRepositoryProvider);
    final job = isReturn
        ? await salesRepo.prepareReturnPrintJob(returnId: docId)
        : await salesRepo.prepareCompletedSalePrintJob(
            saleId: docId,
            allowPending: allowPending,
            voidCreditNote: voidCreditNote,
          );
    if (!context.mounted) return;
    if (job == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            isReturn
                ? 'No se encontró la devolución.'
                : voidCreditNote
                    ? 'Esta venta anulada no tiene nota de crédito B04 para '
                        'imprimir.'
                    : 'No se pudo preparar la factura.',
          ),
        ),
      );
      return;
    }
    await PrintReceiptDialog.show(context, job);
  } catch (e) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Error al preparar impresión: $e')),
    );
  }
}

/// Abre el detalle de una venta (o devolución, con [isReturn]) desde otra
/// pantalla — por ejemplo el historial del producto en Inventario.
Future<void> showSaleDetailDialog(
  BuildContext context, {
  required String docId,
  bool isReturn = false,
}) {
  return showDialog<void>(
    context: context,
    builder: (_) => _SaleDetailDialog(docId: docId, isReturn: isReturn),
  );
}

class _SaleDetailDialog extends ConsumerWidget {
  const _SaleDetailDialog({required this.docId, this.isReturn = false});

  final String docId;
  final bool isReturn;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final detailAsync = ref.watch(
      salesHistoryDetailProvider((id: docId, isReturn: isReturn)),
    );
    return AlertDialog(
      title: Text(isReturn ? 'Detalle de devolución' : 'Detalle de venta'),
      content: SizedBox(
        width: 640,
        child: detailAsync.when(
          loading: () => const SizedBox(
            height: 200,
            child: Center(child: CircularProgressIndicator()),
          ),
          error: (e, _) => Text('Error: $e'),
          data: (detail) {
            if (detail == null) {
              return Text(
                isReturn
                    ? 'Devolución no encontrada.'
                    : 'Venta no encontrada.',
              );
            }
            return SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _DetailKv('Número', detail.sale.saleNumber),
                  _DetailKv('Fecha', formatDateTime(detail.sale.saleDate)),
                  _DetailKv(
                    'Cliente',
                    detail.sale.clientName ?? 'Cliente General',
                  ),
                  if (detail.sale.ncf != null)
                    _DetailKv('NCF', detail.sale.ncf!),
                  if (isReturn && detail.paymentMethod != null)
                    _DetailKv(
                      'Reembolso',
                      paymentMethodLabel(detail.paymentMethod!),
                    ),
                  if (detail.sale.notes != null)
                    _DetailKv('Notas', detail.sale.notes!),
                  const Divider(height: 24),
                  FlexTable(
                    columns: const [
                      FlexTableColumn(label: 'Producto', flex: 3),
                      FlexTableColumn(label: 'Cant.', numeric: true),
                      FlexTableColumn(label: 'P. unit.', numeric: true),
                      FlexTableColumn(label: 'Subtotal', numeric: true),
                      FlexTableColumn(label: 'ITBIS', numeric: true),
                      FlexTableColumn(label: 'Total', numeric: true),
                    ],
                    rows: detail.items
                        .map((it) => [
                              Text(it.description),
                              Text(_qty(it.quantity)),
                              Text(money(it.unitPrice)),
                              Text(money(it.lineSubtotal)),
                              Text(money(it.lineTax)),
                              Text(
                                money(it.lineTotal),
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ])
                        .toList(growable: false),
                  ),
                  const SizedBox(height: 16),
                  Align(
                    alignment: Alignment.centerRight,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text('Subtotal: ${money(detail.subtotal)}'),
                        Text('ITBIS: ${money(detail.taxAmount)}'),
                        const SizedBox(height: 4),
                        Text(
                          isReturn
                              ? 'Total devuelto: '
                                    '${money(detail.sale.totalAmount)}'
                              : 'Total: ${money(detail.sale.totalAmount)}',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w900,
                            color: isReturn ? AppTokens.destructive : null,
                          ),
                        ),
                        if (!isReturn)
                          Text(
                            'Pagado: ${money(detail.sale.paidAmount)}',
                            style: const TextStyle(fontSize: 12),
                          ),
                        if (detail.sale.balanceDue > 0)
                          Text(
                            'Pendiente: ${money(detail.sale.balanceDue)}',
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                              color: AppTokens.destructive,
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
      actions: [
        // Reimprimir desde el detalle (por ejemplo, abierto con el ojito del
        // historial del producto, donde no está el botón de la fila).
        if (detailAsync.valueOrNull case final detail?)
          TextButton.icon(
            onPressed: () => _printSaleDocument(
              context,
              ref,
              docId,
              isReturn: isReturn,
              allowPending: detail.sale.status == 'pending',
            ),
            icon: const Icon(Icons.print_outlined, size: 18),
            label: const Text('Imprimir'),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cerrar'),
        ),
      ],
    );
  }

  String _qty(double v) =>
      v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(2);
}

class _DetailKv extends StatelessWidget {
  const _DetailKv(this.k, this.v);
  final String k;
  final String v;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          SizedBox(
            width: 100,
            child: Text(
              k,
              style: const TextStyle(
                fontWeight: FontWeight.w600,
                fontSize: 12,
                color: AppTokens.mutedForeground,
              ),
            ),
          ),
          Expanded(child: Text(v, style: const TextStyle(fontSize: 13))),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────
// Dialogo: editar metadata (notas, cliente)
// ─────────────────────────────────────────────────────────────────────────

class _MetadataEditResult {
  _MetadataEditResult({
    required this.notes,
    required this.clientId,
    required this.clearClient,
  });
  final String? notes;
  final String? clientId;
  final bool clearClient;
}

class _MetadataEditDialog extends ConsumerStatefulWidget {
  const _MetadataEditDialog({required this.row});

  final SalesHistoryRow row;

  @override
  ConsumerState<_MetadataEditDialog> createState() =>
      _MetadataEditDialogState();
}

class _MetadataEditDialogState
    extends ConsumerState<_MetadataEditDialog> {
  late final TextEditingController _notesCtrl;
  String? _clientId;
  bool _initialized = false;

  @override
  void initState() {
    super.initState();
    _notesCtrl = TextEditingController(text: widget.row.notes ?? '');
    _clientId = widget.row.clientId;
  }

  @override
  void dispose() {
    _notesCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final clientsAsync = ref.watch(salesClientsProvider);
    if (!_initialized) {
      // Una sola inicialización tras tener los clientes (para mantener
      // consistencia de tipos en el dropdown).
      _initialized = true;
    }

    return AlertDialog(
      title: Text('Editar venta ${widget.row.saleNumber}'),
      content: SizedBox(
        width: 480,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Solo edita campos seguros (notas y cliente). Items, precios y '
              'NCF requieren editar la venta completa.',
              style: TextStyle(
                fontSize: 12,
                color: AppTokens.mutedForeground,
              ),
            ),
            const SizedBox(height: AppTokens.s16),
            const Text(
              'Cliente',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 4),
            clientsAsync.when(
              loading: () => const LinearProgressIndicator(),
              error: (e, _) => Text('Error al cargar: $e'),
              data: (clients) => DropdownButtonFormField<String?>(
                initialValue: _clientId,
                isExpanded: true,
                decoration: const InputDecoration(
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
                items: [
                  const DropdownMenuItem(
                    value: null,
                    child: Text('Cliente General'),
                  ),
                  ...clients.map(
                    (c) => DropdownMenuItem(
                      value: c.id,
                      child: Text(c.fullName),
                    ),
                  ),
                ],
                onChanged: (v) => setState(() => _clientId = v),
              ),
            ),
            const SizedBox(height: AppTokens.s16),
            const Text(
              'Notas',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 4),
            TextField(
              controller: _notesCtrl,
              maxLines: 3,
              decoration: const InputDecoration(
                isDense: true,
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancelar'),
        ),
        FilledButton(
          onPressed: () {
            final clear = _clientId == null;
            Navigator.pop(
              context,
              _MetadataEditResult(
                notes: _notesCtrl.text,
                clientId: clear ? null : _clientId,
                clearClient: clear,
              ),
            );
          },
          child: const Text('Guardar'),
        ),
      ],
    );
  }
}

/// Elige a qué comprobante fiscal se convierte una proforma. Devuelve el
/// `receipt_type` elegido, o null si se cancela.
class _ConvertProformaDialog extends ConsumerStatefulWidget {
  const _ConvertProformaDialog({required this.row});

  final SalesHistoryRow row;

  @override
  ConsumerState<_ConvertProformaDialog> createState() =>
      _ConvertProformaDialogState();
}

class _ConvertProformaDialogState
    extends ConsumerState<_ConvertProformaDialog> {
  String _receiptType = kSaleFiscalReceiptTypes.first;

  @override
  Widget build(BuildContext context) {
    final electronic = ref
            .watch(companyEcfSettingsProvider)
            .valueOrNull
            ?.electronicEnabled ??
        false;
    final row = widget.row;
    return AlertDialog(
      title: const Text('Convertir en comprobante'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Proforma ${row.proformaNumber ?? row.saleNumber} · '
                '${money(row.totalAmount)}',
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: AppTokens.s8),
              const Text(
                'Se le asigna el próximo NCF del comprobante que elijas, con '
                'fecha de hoy. No se puede deshacer.',
              ),
              const SizedBox(height: AppTokens.s12),
              RadioGroup<String>(
                groupValue: _receiptType,
                onChanged: (v) {
                  if (v != null) setState(() => _receiptType = v);
                },
                child: Column(
                  children: [
                    for (final type in kSaleFiscalReceiptTypes)
                      RadioListTile<String>(
                        value: type,
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text(
                          '${fiscalReceiptLabel(type)} '
                          '(${fiscalReceiptCode(type, electronic: electronic)})',
                        ),
                      ),
                  ],
                ),
              ),
              if (_receiptType != 'consumer_final')
                Text(
                  'Este comprobante exige que la venta tenga un cliente con '
                  'RNC o cédula.',
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                    fontSize: 12,
                  ),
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
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_receiptType),
          child: const Text('Convertir'),
        ),
      ],
    );
  }
}

/// Cargando el historial. Si tarda (el proveedor está reintentando), lo dice
/// en vez de quedarse mudo.
class _HistoryLoading extends StatefulWidget {
  const _HistoryLoading();

  @override
  State<_HistoryLoading> createState() => _HistoryLoadingState();
}

class _HistoryLoadingState extends State<_HistoryLoading> {
  Timer? _timer;
  bool _slow = false;

  @override
  void initState() {
    super.initState();
    _timer = Timer(const Duration(seconds: 4), () {
      if (mounted) setState(() => _slow = true);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppTokens.s32),
      child: Column(
        children: [
          const Center(child: CircularProgressIndicator()),
          if (_slow) ...[
            const SizedBox(height: AppTokens.s12),
            const Text(
              'Está tardando más de lo normal, seguimos cargando…',
              textAlign: TextAlign.center,
              style: TextStyle(color: AppTokens.mutedForeground),
            ),
          ],
        ],
      ),
    );
  }
}
