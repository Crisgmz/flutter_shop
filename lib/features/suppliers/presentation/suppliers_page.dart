import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import '../../../core/theme/tokens.dart';
import '../../../shared/formatters/formatters.dart';
import '../../../shared/responsive/responsive_layout.dart';
import '../../../shared/widgets/empty_state.dart';
import '../../../shared/widgets/module_page.dart';
import '../../../shared/widgets/ui_custom.dart';
import '../../inventory/data/file_io_helper.dart';
import '../data/suppliers_excel_service.dart';
import '../data/suppliers_repository.dart';
import 'supplier_form_dialog.dart';
import 'suppliers_providers.dart';
import '../../../core/config/env.dart';

class SuppliersPage extends ConsumerStatefulWidget {
  const SuppliersPage({super.key});

  @override
  ConsumerState<SuppliersPage> createState() => _SuppliersPageState();
}

class _SuppliersPageState extends ConsumerState<SuppliersPage> {
  final _searchController = TextEditingController();

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final suppliersAsync = ref.watch(suppliersListProvider);
    final query = ref.watch(suppliersSearchProvider).trim().toLowerCase();
    final showInactive = ref.watch(suppliersShowInactiveProvider);

    return ModulePage(
      title: 'Proveedores',
      description: 'Catálogo de proveedores y datos de contacto.',
      actions: [
        OutlinedButton.icon(
          onPressed: () => ref.invalidate(suppliersListProvider),
          icon: const Icon(Icons.refresh, size: 18),
          label: const Text('Actualizar'),
        ),
        const SizedBox(width: AppTokens.s8),
        _buildExportMenu(),
        const SizedBox(width: AppTokens.s8),
        FilledButton.icon(
          onPressed: _onCreateSupplier,
          icon: const Icon(Icons.add_business_outlined, size: 18),
          label: const Text('Nuevo proveedor'),
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildFilterBar(showInactive),
          const SizedBox(height: AppTokens.s24),
          suppliersAsync.when(
            data: (suppliers) {
              final filtered = suppliers
                  .where((supplier) {
                    if (!showInactive && !supplier.isActive) return false;
                    if (query.isEmpty) return true;
                    final searchable = [
                      supplier.legalName,
                      supplier.tradeName ?? '',
                      supplier.rnc ?? '',
                      supplier.documentNumber ?? '',
                      supplier.email ?? '',
                      supplier.contactName ?? '',
                      supplier.city ?? '',
                      supplier.province ?? '',
                    ].join(' ').toLowerCase();
                    return searchable.contains(query);
                  })
                  .toList(growable: false);

              return DataTableShell(
                title: 'Proveedores (${filtered.length})',
                child: filtered.isEmpty
                    ? const Padding(
                        padding: EdgeInsets.all(AppTokens.s20),
                        child: Text(
                          'No hay proveedores para mostrar.',
                          style: TextStyle(color: AppTokens.mutedForeground),
                        ),
                      )
                    : DataTable(
                        columns: const [
                          DataColumn(label: Text('Nombre legal')),
                          DataColumn(label: Text('Nombre comercial')),
                          DataColumn(label: Text('RNC')),
                          DataColumn(label: Text('Contacto')),
                          DataColumn(label: Text('Teléfono')),
                          DataColumn(label: Text('Email')),
                          DataColumn(label: Text('Estado')),
                          DataColumn(label: Text('Acciones')),
                        ],
                        rows: filtered
                            .map(
                              (supplier) => DataRow(
                                cells: [
                                  DataCell(Text(
                                    supplier.legalName,
                                    style: const TextStyle(fontWeight: FontWeight.w600),
                                  )),
                                  DataCell(Text(supplier.tradeName ?? '-')),
                                  DataCell(Text(
                                    supplier.rnc ?? '-',
                                    style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                                  )),
                                  DataCell(Text(supplier.contactName ?? '-')),
                                  DataCell(Text(supplier.phone ?? '-')),
                                  DataCell(Text(supplier.email ?? '-')),
                                  DataCell(StatusBadge(
                                    label: supplier.isActive ? 'Activo' : 'Inactivo',
                                    status: supplier.isActive ? 'active' : 'inactive',
                                  )),
                                  DataCell(Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      IconButton(
                                        tooltip: 'Editar',
                                        onPressed: () => _onEditSupplier(supplier),
                                        icon: const Icon(Icons.edit_outlined, size: AppTokens.iconSizeS),
                                        visualDensity: VisualDensity.compact,
                                      ),
                                      IconButton(
                                        tooltip: supplier.isActive ? 'Desactivar' : 'Activar',
                                        onPressed: () => _onToggleActive(supplier),
                                        icon: Icon(
                                          supplier.isActive ? Icons.block_outlined : Icons.check_circle_outline,
                                          size: AppTokens.iconSizeS,
                                          color: supplier.isActive ? AppTokens.destructive : AppTokens.success,
                                        ),
                                        visualDensity: VisualDensity.compact,
                                      ),
                                    ],
                                  )),
                                ],
                              ),
                            )
                            .toList(growable: false),
                      ),
              );
            },
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (error, _) => ErrorCard(
              message: loadErrorMessage('No se pudieron cargar proveedores', error),
              onRetry: () => ref.invalidate(suppliersListProvider),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFilterBar(bool showInactive) {
    final isMobile = ResponsiveLayout.isMobile(context);

    final searchField = TextField(
      controller: _searchController,
      onChanged: (value) =>
          ref.read(suppliersSearchProvider.notifier).state = value,
      decoration: const InputDecoration(
        prefixIcon: Icon(Icons.search, size: 18),
        hintText: 'Buscar por nombre, RNC, email o contacto',
      ),
    );

    final filterChip = FilterChip(
      selected: showInactive,
      label: const Text('Mostrar inactivos'),
      onSelected: (value) =>
          ref.read(suppliersShowInactiveProvider.notifier).state = value,
    );

    if (isMobile) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [searchField, const SizedBox(height: AppTokens.s12), filterChip],
      );
    }

    return Row(
      children: [
        Expanded(child: searchField),
        const SizedBox(width: AppTokens.s12),
        filterChip,
      ],
    );
  }

  Future<void> _onCreateSupplier() async {
    final input = await showDialog<SupplierInput>(
      context: context,
      builder: (_) => const SupplierFormDialog(),
    );

    if (input == null || !mounted) return;
    await _saveSupplier(input, message: 'Proveedor creado');
  }

  Future<void> _onEditSupplier(SupplierEntity supplier) async {
    final input = await showDialog<SupplierInput>(
      context: context,
      builder: (_) => SupplierFormDialog(initial: supplier),
    );

    if (input == null || !mounted) return;
    await _saveSupplier(input, message: 'Proveedor actualizado');
  }

  Future<void> _saveSupplier(
    SupplierInput input, {
    required String message,
  }) async {
    final repository = ref.read(suppliersRepositoryProvider);

    try {
      await repository.saveSupplier(input);
      if (!mounted) return;

      ref.invalidate(suppliersListProvider);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('No se pudo guardar proveedor: $error')),
      );
    }
  }

  Future<void> _onToggleActive(SupplierEntity supplier) async {
    final repository = ref.read(suppliersRepositoryProvider);

    try {
      await repository.setSupplierActive(
        supplierId: supplier.id,
        isActive: !supplier.isActive,
      );

      if (!mounted) return;
      ref.invalidate(suppliersListProvider);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            supplier.isActive ? 'Proveedor desactivado' : 'Proveedor activado',
          ),
        ),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('No se pudo actualizar proveedor: $error')),
      );
    }
  }

  // ─── Exportación Excel / PDF ──────────────────────────────────────────────

  Widget _buildExportMenu() {
    return PopupMenuButton<String>(
      tooltip: 'Exportar proveedores',
      onSelected: (action) {
        switch (action) {
          case 'export':
            _onExportSuppliersExcel();
          case 'export_pdf':
            _onExportSuppliersPdf();
        }
      },
      itemBuilder: (_) => const [
        PopupMenuItem(
          value: 'export',
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.table_chart_outlined, size: 18),
            title: Text('Exportar a Excel'),
          ),
        ),
        PopupMenuItem(
          value: 'export_pdf',
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.picture_as_pdf_outlined, size: 18),
            title: Text('Exportar a PDF'),
          ),
        ),
      ],
      child: OutlinedButton.icon(
        onPressed: null,
        icon: const Icon(Icons.ios_share_rounded, size: 18),
        label: const Text('Exportar'),
        style: OutlinedButton.styleFrom(
          foregroundColor: AppTokens.foreground,
        ),
      ),
    );
  }

  Future<void> _onExportSuppliersExcel() async {
    final List<SupplierEntity> suppliers;
    try {
      suppliers = await ref.read(suppliersListProvider.future);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(loadErrorMessage('No se pudieron cargar proveedores', e))),
      );
      return;
    }
    if (!mounted) return;
    if (suppliers.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No hay proveedores para exportar.')),
      );
      return;
    }

    try {
      final bytes = SuppliersExcelService().buildExport(suppliers: suppliers);
      final saved = await FileIoHelper.saveBytes(
        bytes: bytes,
        fileName: 'proveedores_${_timestamp()}.xlsx',
        dialogTitle: 'Guardar Proveedores Excel',
        extension: 'xlsx',
      );
      if (!mounted) return;
      if (saved) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Proveedores exportados a Excel (${suppliers.length} proveedores)'),
          ),
        );
      }
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('No se pudo exportar a Excel: $error')),
      );
    }
  }

  Future<void> _onExportSuppliersPdf() async {
    final List<SupplierEntity> suppliers;
    try {
      suppliers = await ref.read(suppliersListProvider.future);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(loadErrorMessage('No se pudieron cargar proveedores', e))),
      );
      return;
    }
    if (!mounted) return;
    if (suppliers.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No hay proveedores para exportar.')),
      );
      return;
    }

    try {
      final bytes = await _buildSuppliersPdf(suppliers);
      final saved = await FileIoHelper.saveBytes(
        bytes: bytes,
        fileName: 'proveedores_${_timestamp()}.pdf',
        dialogTitle: 'Guardar Reporte de Proveedores',
        extension: 'pdf',
      );
      if (!mounted) return;
      if (saved) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Reporte PDF exportado (${suppliers.length} proveedores)'),
          ),
        );
      }
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('No se pudo exportar a PDF: $error')),
      );
    }
  }

  Future<Uint8List> _buildSuppliersPdf(List<SupplierEntity> suppliers) async {
    final pdf = pw.Document(
      theme: pw.ThemeData.withFont(
        base: await PdfGoogleFonts.robotoRegular(),
        bold: await PdfGoogleFonts.robotoBold(),
        italic: await PdfGoogleFonts.robotoItalic(),
      ),
    );

    final accent = PdfColor.fromInt(0xFF0D6EFD); // AppTokens.primary
    final muted = PdfColor.fromInt(0xFF66798E);  // AppTokens.mutedForeground
    final borderCol = PdfColor.fromInt(0xFFE9ECEF);

    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.letter,
        margin: const pw.EdgeInsets.all(32),
        header: (context) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.stretch,
          children: [
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Text(
                  'REPORTE DE PROVEEDORES',
                  style: pw.TextStyle(
                    fontSize: 16,
                    fontWeight: pw.FontWeight.bold,
                    color: accent,
                  ),
                ),
                pw.Text(
                  formatDateTime(DateTime.now()),
                  style: pw.TextStyle(fontSize: 10, color: muted),
                ),
              ],
            ),
            pw.SizedBox(height: 4),
            pw.Text(
              '${Env.appName} — Sistema de Gestión Comercial',
              style: pw.TextStyle(fontSize: 9, color: muted),
            ),
            pw.SizedBox(height: 12),
            pw.Divider(height: 1, color: borderCol),
            pw.SizedBox(height: 16),
          ],
        ),
        footer: (context) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.stretch,
          children: [
            pw.Divider(height: 1, color: borderCol),
            pw.SizedBox(height: 8),
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Text(
                  '${Env.appName} — Reporte generado automáticamente',
                  style: pw.TextStyle(fontSize: 8, color: muted),
                ),
                pw.Text(
                  'Pág. ${context.pageNumber} de ${context.pagesCount}',
                  style: pw.TextStyle(fontSize: 8, color: muted),
                ),
              ],
            ),
          ],
        ),
        build: (context) => [
          // KPI summary
          pw.Container(
            padding: const pw.EdgeInsets.all(12),
            margin: const pw.EdgeInsets.only(bottom: 20),
            decoration: pw.BoxDecoration(
              color: PdfColor.fromInt(0xFFF8F9FA),
              borderRadius: const pw.BorderRadius.all(pw.Radius.circular(6)),
            ),
            child: pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceAround,
              children: [
                _buildPdfKpi('Total Proveedores', suppliers.length.toString(), accent),
                _buildPdfKpi('Activos', suppliers.where((s) => s.isActive).length.toString(), accent),
              ],
            ),
          ),

          // Table
          pw.Table(
            border: pw.TableBorder(
              bottom: pw.BorderSide(color: borderCol, width: 0.5),
              horizontalInside: pw.BorderSide(color: borderCol, width: 0.5),
            ),
            columnWidths: const {
              0: pw.FlexColumnWidth(3),   // Nombre legal
              1: pw.FlexColumnWidth(2),   // Comercial
              2: pw.FlexColumnWidth(1.8), // RNC
              3: pw.FlexColumnWidth(1.8), // Contacto
              4: pw.FlexColumnWidth(1.5), // Teléfono
              5: pw.FlexColumnWidth(1),   // Estado
            },
            children: [
              // Header
              pw.TableRow(
                decoration: pw.BoxDecoration(
                  color: accent,
                  borderRadius: const pw.BorderRadius.only(
                    topLeft: pw.Radius.circular(4),
                    topRight: pw.Radius.circular(4),
                  ),
                ),
                children: [
                  _buildPdfTableHeaderCell('Nombre legal'),
                  _buildPdfTableHeaderCell('Nombre comercial'),
                  _buildPdfTableHeaderCell('RNC'),
                  _buildPdfTableHeaderCell('Contacto'),
                  _buildPdfTableHeaderCell('Teléfono'),
                  _buildPdfTableHeaderCell('Estado'),
                ],
              ),
              // Rows
              ...List.generate(suppliers.length, (idx) {
                final s = suppliers[idx];
                return pw.TableRow(
                  children: [
                    _buildPdfTableCellCell(s.legalName, isBold: true),
                    _buildPdfTableCellCell(s.tradeName ?? '-'),
                    _buildPdfTableCellCell(s.rnc ?? '-'),
                    _buildPdfTableCellCell(s.contactName ?? '-'),
                    _buildPdfTableCellCell(s.phone ?? '-'),
                    _buildPdfTableCellCell(s.isActive ? 'Activo' : 'Inactivo'),
                  ],
                );
              }),
            ],
          ),
        ],
      ),
    );

    return pdf.save();
  }

  String _timestamp() {
    final n = DateTime.now();
    return '${n.year}${n.month.toString().padLeft(2, '0')}'
        '${n.day.toString().padLeft(2, '0')}_'
        '${n.hour.toString().padLeft(2, '0')}'
        '${n.minute.toString().padLeft(2, '0')}';
  }

  pw.Widget _buildPdfKpi(String label, String value, PdfColor color) {
    return pw.Column(
      mainAxisSize: pw.MainAxisSize.min,
      children: [
        pw.Text(
          label.toUpperCase(),
          style: pw.TextStyle(
            fontSize: 8,
            fontWeight: pw.FontWeight.bold,
            color: PdfColor.fromInt(0xFF66798E),
          ),
        ),
        pw.SizedBox(height: 4),
        pw.Text(
          value,
          style: pw.TextStyle(
            fontSize: 14,
            fontWeight: pw.FontWeight.bold,
            color: color,
          ),
        ),
      ],
    );
  }

  pw.Widget _buildPdfTableHeaderCell(String text, {pw.TextAlign align = pw.TextAlign.left}) {
    return pw.Padding(
      padding: const pw.EdgeInsets.symmetric(vertical: 8, horizontal: 6),
      child: pw.Text(
        text,
        textAlign: align,
        style: pw.TextStyle(
          color: PdfColors.white,
          fontSize: 8,
          fontWeight: pw.FontWeight.bold,
        ),
      ),
    );
  }

  pw.Widget _buildPdfTableCellCell(
    String text, {
    pw.TextAlign align = pw.TextAlign.left,
    bool isBold = false,
    bool isAlert = false,
  }) {
    return pw.Padding(
      padding: const pw.EdgeInsets.symmetric(vertical: 6, horizontal: 6),
      child: pw.Text(
        text,
        textAlign: align,
        style: pw.TextStyle(
          fontSize: 8,
          fontWeight: isBold ? pw.FontWeight.bold : pw.FontWeight.normal,
          color: isAlert ? PdfColor.fromInt(0xFFDC3545) : PdfColors.black,
        ),
      ),
    );
  }
}
