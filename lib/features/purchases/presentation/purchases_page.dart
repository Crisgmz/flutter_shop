import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import '../../../core/theme/tokens.dart';
import '../../../shared/formatters/formatters.dart';
import '../../../shared/pricing/margin.dart';
import '../../../shared/responsive/responsive_layout.dart';
import '../../../shared/widgets/empty_state.dart';
import '../../../shared/widgets/module_page.dart';
import '../../../shared/widgets/print_receipt_dialog.dart';
import '../../../shared/widgets/ui_custom.dart';
import '../../inventory/data/file_io_helper.dart';
import '../../inventory/data/inventory_repository.dart';
import '../../inventory/presentation/inventory_providers.dart';
import '../../inventory/presentation/product_form_dialog.dart';
import '../../suppliers/data/suppliers_repository.dart';
import '../../suppliers/presentation/supplier_form_dialog.dart';
import '../../suppliers/presentation/suppliers_providers.dart';
import '../data/purchases_excel_service.dart';
import '../data/purchases_repository.dart';
import 'purchases_providers.dart';
import '../../../core/config/env.dart';

class PurchasesPage extends ConsumerStatefulWidget {
  const PurchasesPage({super.key});

  @override
  ConsumerState<PurchasesPage> createState() => _PurchasesPageState();
}

class _PurchasesPageState extends ConsumerState<PurchasesPage> {
  final _searchController = TextEditingController();

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final purchasesAsync = ref.watch(purchasesListProvider);

    return ModulePage(
      title: 'Compras',
      description: 'Registro de facturas de proveedor y entrada de inventario.',
      actions: [
        OutlinedButton.icon(
          onPressed: () {
            ref.invalidate(purchasesListProvider);
            ref.invalidate(purchaseSuppliersProvider);
            ref.invalidate(purchaseProductsProvider);
          },
          icon: const Icon(Icons.refresh, size: 18),
          label: const Text('Actualizar'),
        ),
        const SizedBox(width: AppTokens.s8),
        _buildExportMenu(),
        const SizedBox(width: AppTokens.s8),
        FilledButton.icon(
          onPressed: _onNewPurchase,
          icon: const Icon(Icons.add_shopping_cart_outlined, size: 18),
          label: const Text('Nueva compra'),
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            controller: _searchController,
            onChanged: (value) =>
                ref.read(purchasesSearchProvider.notifier).state = value,
            decoration: const InputDecoration(
              prefixIcon: Icon(Icons.search, size: 18),
              hintText: 'Buscar por número, proveedor, factura o IMEI',
            ),
          ),
          const SizedBox(height: AppTokens.s24),
          purchasesAsync.when(
            data: (_) {
              final filtered = ref.watch(purchasesFilteredProvider);
              final monthTotal = ref.watch(purchasesFilteredTotalProvider);

              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _KpisGrid(count: filtered.length, total: monthTotal),
                  const SizedBox(height: AppTokens.s24),
                  Container(
                    decoration: BoxDecoration(
                      color: AppTokens.card,
                      borderRadius: BorderRadius.circular(AppTokens.radius),
                      border: Border.all(color: AppTokens.border),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.all(AppTokens.s20),
                          child: Text(
                            'Compras (${filtered.length})',
                            style: const TextStyle(
                                fontSize: 18, fontWeight: FontWeight.bold),
                          ),
                        ),
                        if (filtered.isEmpty)
                          const Padding(
                            padding: EdgeInsets.all(AppTokens.s20),
                            child: Text(
                              'No hay compras registradas.',
                              style: TextStyle(
                                  color: AppTokens.mutedForeground),
                            ),
                          )
                        else ...[
                          const _PurchaseRowHeader(),
                          SizedBox(
                            height: (MediaQuery.of(context).size.height *
                                    0.6)
                                .clamp(360.0, double.infinity),
                            child: ListView.builder(
                              itemCount: filtered.length,
                              itemExtent: 56,
                              itemBuilder: (context, index) {
                                final p = filtered[index];
                                return _PurchaseRow(
                                  key: ValueKey(p.id),
                                  purchase: p,
                                  onView: () => _onViewPurchase(p),
                                  onEdit: () => _onEditPurchase(p),
                                  onPrint: () => _onPrintPurchase(p),
                                  onDelete: () => _onDeletePurchase(p),
                                );
                              },
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              );
            },
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (error, _) => ErrorCard(
              message: loadErrorMessage('No se pudieron cargar compras', error),
              onRetry: () => ref.invalidate(purchasesListProvider),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _onNewPurchase() async {
    List<PurchaseSupplier> suppliers;
    List<PurchaseProduct> products;

    try {
      suppliers = await ref.read(purchaseSuppliersProvider.future);
      products = await ref.read(purchaseProductsProvider.future);
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('No se pudo abrir formulario: $error')),
      );
      return;
    }

    if (!mounted) return;

    final input = await showDialog<PurchaseCreateInput>(
      context: context,
      builder: (_) => _NewPurchaseDialog(
        suppliers: suppliers,
        products: products,
        onCreateSupplier: _createSupplierInline,
        onCreateProduct: _createProductInline,
      ),
    );

    if (input == null || !mounted) return;

    final repository = ref.read(purchasesRepositoryProvider);

    try {
      await repository.createPurchase(input);
      if (!mounted) return;

      ref.invalidate(purchasesListProvider);
      ref.invalidate(purchaseProductsProvider);

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Compra registrada exitosamente.')),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('No se pudo registrar compra: $error')),
      );
    }
  }

  /// Alta de proveedor sin salir de la compra: el MISMO formulario completo de
  /// Proveedores. Devuelve el proveedor recargado para dejarlo elegido.
  Future<PurchaseSupplier?> _createSupplierInline() async {
    final input = await showDialog<SupplierInput>(
      context: context,
      builder: (_) => const SupplierFormDialog(),
    );
    if (input == null || !mounted) return null;

    try {
      final id =
          await ref.read(suppliersRepositoryProvider).saveSupplier(input);
      ref.invalidate(suppliersListProvider);
      ref.invalidate(purchaseSuppliersProvider);
      final suppliers = await ref.read(purchaseSuppliersProvider.future);
      return suppliers.where((s) => s.id == id).firstOrNull;
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('No se pudo crear el proveedor: $error')),
        );
      }
      return null;
    }
  }

  /// Alta de producto sin salir de la compra: el MISMO formulario completo de
  /// Inventario (como el "+" del POS). Devuelve el producto recargado para
  /// dejarlo elegido en "Agregar item".
  Future<PurchaseProduct?> _createProductInline() async {
    final List<InventoryCategory> categories;
    try {
      categories = await ref.read(inventoryCategoriesProvider.future);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(loadErrorMessage('No se pudieron cargar las categorías', error))),
        );
      }
      return null;
    }
    if (!mounted) return null;

    final input = await showDialog<InventoryProductInput>(
      context: context,
      builder: (_) => ProductFormDialog(categories: categories),
    );
    if (input == null || !mounted) return null;

    try {
      final id = await ref.read(inventoryRepositoryProvider).saveProduct(input);
      ref.invalidate(inventoryProductsProvider);
      ref.invalidate(purchaseProductsProvider);
      final products = await ref.read(purchaseProductsProvider.future);
      return products.where((p) => p.id == id).firstOrNull;
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('No se pudo crear el producto: $error')),
        );
      }
      return null;
    }
  }

  Future<void> _onViewPurchase(PurchaseSummary p) async {
    final detail = await _loadPurchaseDetail(p.id);
    if (detail == null || !mounted) return;
    await showDialog(
      context: context,
      builder: (_) => _PurchaseDetailDialog(purchaseId: p.id, detail: detail),
    );
  }

  Future<void> _onEditPurchase(PurchaseSummary p) async {
    final List<PurchaseSupplier> suppliers;
    final List<PurchaseProduct> products;
    final PurchaseDetail? detail;
    try {
      suppliers = await ref.read(purchaseSuppliersProvider.future);
      products = await ref.read(purchaseProductsProvider.future);
      detail =
          await ref.read(purchasesRepositoryProvider).fetchPurchaseDetail(p.id);
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('No se pudo abrir la compra: $error')),
      );
      return;
    }
    if (detail == null || !mounted) return;

    final input = await showDialog<PurchaseCreateInput>(
      context: context,
      builder: (_) => _NewPurchaseDialog(
        suppliers: suppliers,
        products: products,
        initial: detail,
        onCreateSupplier: _createSupplierInline,
        onCreateProduct: _createProductInline,
      ),
    );
    if (input == null || !mounted) return;

    try {
      await ref.read(purchasesRepositoryProvider).updatePurchase(p.id, input);
      if (!mounted) return;
      ref.invalidate(purchasesListProvider);
      ref.invalidate(purchaseProductsProvider);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Compra actualizada.')),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('No se pudo actualizar la compra: $error')),
      );
    }
  }

  Future<void> _onPrintPurchase(PurchaseSummary p) async {
    try {
      final job = await ref
          .read(purchasesRepositoryProvider)
          .preparePurchasePrintJob(p.id);
      if (job == null) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('No se pudo preparar la impresión.')),
        );
        return;
      }
      if (!mounted) return;
      await PrintReceiptDialog.show(context, job);
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('No se pudo imprimir: $error')),
      );
    }
  }

  Future<void> _onDeletePurchase(PurchaseSummary p) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Eliminar compra'),
        content: Text(
          '¿Eliminar la compra ${p.purchaseNumber ?? ''}?\n\n'
          'Se revertirá el stock que esta compra había sumado al inventario. '
          'Esta acción no se puede deshacer.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppTokens.error),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Eliminar'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    try {
      await ref.read(purchasesRepositoryProvider).deletePurchase(p.id);
      if (!mounted) return;
      ref.invalidate(purchasesListProvider);
      ref.invalidate(purchaseProductsProvider);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Compra eliminada.')),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('No se pudo eliminar la compra: $error')),
      );
    }
  }

  Future<PurchaseDetail?> _loadPurchaseDetail(String id) async {
    try {
      return await ref
          .read(purchasesRepositoryProvider)
          .fetchPurchaseDetail(id);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(loadErrorMessage('No se pudo cargar la compra', error))),
        );
      }
      return null;
    }
  }

  Widget _buildExportMenu() {
    return PopupMenuButton<String>(
      tooltip: 'Exportar reporte',
      position: PopupMenuPosition.under,
      onSelected: (value) {
        if (value == 'export_excel') {
          _onExportPurchasesExcel();
        } else if (value == 'export_pdf') {
          _onExportPurchasesPdf();
        }
      },
      itemBuilder: (_) => const [
        PopupMenuItem(
          value: 'export_excel',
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
          disabledForegroundColor: AppTokens.foreground,
        ),
      ),
    );
  }

  Future<void> _onExportPurchasesExcel() async {
    final List<PurchaseSummary> purchases;
    try {
      purchases = await ref.read(purchasesListProvider.future);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(loadErrorMessage('No se pudieron cargar compras', e))),
      );
      return;
    }
    if (!mounted) return;
    if (purchases.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No hay compras para exportar.')),
      );
      return;
    }

    try {
      final bytes = PurchasesExcelService().buildExport(purchases: purchases);
      final saved = await FileIoHelper.saveBytes(
        bytes: bytes,
        fileName: 'compras_${_timestamp()}.xlsx',
        dialogTitle: 'Guardar Compras Excel',
        extension: 'xlsx',
      );
      if (!mounted) return;
      if (saved) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Compras exportadas a Excel (${purchases.length} compras)'),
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

  Future<void> _onExportPurchasesPdf() async {
    final List<PurchaseSummary> purchases;
    try {
      purchases = await ref.read(purchasesListProvider.future);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(loadErrorMessage('No se pudieron cargar compras', e))),
      );
      return;
    }
    if (!mounted) return;
    if (purchases.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No hay compras para exportar.')),
      );
      return;
    }

    try {
      final bytes = await _buildPurchasesPdf(purchases);
      final saved = await FileIoHelper.saveBytes(
        bytes: bytes,
        fileName: 'compras_${_timestamp()}.pdf',
        dialogTitle: 'Guardar Reporte de Compras',
        extension: 'pdf',
      );
      if (!mounted) return;
      if (saved) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Reporte PDF exportado (${purchases.length} compras)'),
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

  String _timestamp() {
    final now = DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${now.year}${two(now.month)}${two(now.day)}_${two(now.hour)}${two(now.minute)}';
  }

  Future<Uint8List> _buildPurchasesPdf(List<PurchaseSummary> purchases) async {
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

    final totalAmount = purchases.fold<double>(0, (sum, p) => sum + p.totalAmount);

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
                  'REPORTE DE COMPRAS',
                  style: pw.TextStyle(
                    fontSize: 16,
                    fontWeight: pw.FontWeight.bold,
                    color: accent,
                  ),
                ),
                pw.Text(
                  _fmtDateTime(DateTime.now()),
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
                _buildPdfKpi('Transacciones', purchases.length.toString(), accent),
                _buildPdfKpi('Total Compras', money(totalAmount), accent),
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
              0: pw.FlexColumnWidth(1.2), // Fecha
              1: pw.FlexColumnWidth(2.0), // Código Compra
              2: pw.FlexColumnWidth(1.8), // Factura
              3: pw.FlexColumnWidth(2.5), // Proveedor
              4: pw.FlexColumnWidth(1.2), // Estado
              5: pw.FlexColumnWidth(1.2), // Pago
              6: pw.FlexColumnWidth(1.5), // Total
            },
            children: [
              // Header
              pw.TableRow(
                decoration: pw.BoxDecoration(
                  color: PdfColor.fromInt(0xFFF8F9FA),
                ),
                children: [
                  _pdfHeaderCell('Fecha'),
                  _pdfHeaderCell('Compra'),
                  _pdfHeaderCell('Factura'),
                  _pdfHeaderCell('Proveedor'),
                  _pdfHeaderCell('Estado'),
                  _pdfHeaderCell('Pago'),
                  _pdfHeaderCell('Total', alignRight: true),
                ],
              ),
              // Rows
              ...purchases.map(
                (p) => pw.TableRow(
                  children: [
                    _pdfCell(p.purchaseDate.toIso8601String().split('T').first),
                    _pdfCell(p.purchaseNumber ?? '-'),
                    _pdfCell(p.invoiceNumber ?? '-'),
                    _pdfCell(p.supplierName, bold: true),
                    _pdfCell(_statusLabel(p.status)),
                    _pdfCell(_paymentStatusLabel(p.paymentStatus)),
                    _pdfCell(money(p.totalAmount), alignRight: true),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );

    return pdf.save();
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

  pw.Widget _pdfHeaderCell(String text, {bool alignRight = false}) {
    return pw.Padding(
      padding: const pw.EdgeInsets.symmetric(horizontal: 6, vertical: 8),
      child: pw.Text(
        text,
        style: pw.TextStyle(fontSize: 8, fontWeight: pw.FontWeight.bold),
        textAlign: alignRight ? pw.TextAlign.right : pw.TextAlign.left,
      ),
    );
  }

  pw.Widget _pdfCell(String text, {bool bold = false, bool alignRight = false}) {
    return pw.Padding(
      padding: const pw.EdgeInsets.symmetric(horizontal: 6, vertical: 6),
      child: pw.Text(
        text,
        style: pw.TextStyle(fontSize: 8, fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal),
        textAlign: alignRight ? pw.TextAlign.right : pw.TextAlign.left,
      ),
    );
  }

  String _fmtDateTime(DateTime dt) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${dt.year}-${two(dt.month)}-${two(dt.day)} ${two(dt.hour)}:${two(dt.minute)}';
  }

  String _statusLabel(String status) {
    switch (status.toLowerCase()) {
      case 'draft':
        return 'Borrador';
      case 'ordered':
        return 'Pedido';
      case 'posted':
        return 'Registrado';
      case 'received':
        return 'Recibido';
      case 'cancelled':
        return 'Cancelado';
      default:
        return status;
    }
  }

  String _paymentStatusLabel(String status) {
    switch (status.toLowerCase()) {
      case 'pending':
        return 'Pendiente';
      case 'partial':
        return 'Parcial';
      case 'paid':
        return 'Pagado';
      case 'overdue':
        return 'Vencido';
      default:
        return status;
    }
  }
}

class _NewPurchaseDialog extends StatefulWidget {
  const _NewPurchaseDialog({
    required this.suppliers,
    required this.products,
    this.initial,
    this.onCreateSupplier,
    this.onCreateProduct,
  });

  final List<PurchaseSupplier> suppliers;
  final List<PurchaseProduct> products;

  /// Alta sin salir de la compra: abren el formulario completo, guardan y
  /// devuelven lo creado (o null si se canceló o falló) para dejarlo elegido.
  final Future<PurchaseSupplier?> Function()? onCreateSupplier;
  final Future<PurchaseProduct?> Function()? onCreateProduct;

  /// Si viene, el diálogo abre en modo edición precargado con esta compra.
  final PurchaseDetail? initial;

  @override
  State<_NewPurchaseDialog> createState() => _NewPurchaseDialogState();
}

class _NewPurchaseDialogState extends State<_NewPurchaseDialog> {
  final _formKey = GlobalKey<FormState>();

  final _invoiceController = TextEditingController();
  final _ncfController = TextEditingController();
  final _notesController = TextEditingController();
  final _categoryController = TextEditingController();
  final _paidAmountController = TextEditingController(text: '0');
  final _qtyController = TextEditingController(text: '1');
  final _costController = TextEditingController(text: '0');
  final _taxController = TextEditingController(text: '0');
  final _marginController = TextEditingController();
  final _priceController = TextEditingController(text: '0');

  String? _supplierId;
  DateTime _purchaseDate = DateTime.now();
  DateTime? _expectedAt;
  DateTime? _dueDate;
  String _paymentStatus = 'paid';
  bool _assignNcf = false;

  String? _lineProductId;
  final List<PurchaseLineInput> _lines = [];

  /// Copias que crecen con lo que se crea desde aquí mismo.
  late final List<PurchaseSupplier> _suppliers = [...widget.suppliers];
  late final List<PurchaseProduct> _products = [...widget.products];

  /// El proveedor y el buscador de producto solo leen su valor inicial al
  /// crearse: tras un alta se reconstruyen (key nueva) para mostrar lo nuevo.
  int _supplierFieldVersion = 0;
  int _productFieldVersion = 0;

  @override
  void initState() {
    super.initState();
    // El producto se elige escribiendo en el autocomplete — sin preselección.
    final initial = widget.initial;
    if (initial != null) {
      _supplierId = initial.supplierId;
      _invoiceController.text = initial.invoiceNumber ?? '';
      final initialNcf = initial.ncf?.trim() ?? '';
      if (initialNcf.isNotEmpty) {
        _assignNcf = true;
        _ncfController.text = initialNcf;
      }
      _categoryController.text = initial.purchaseCategory ?? '';
      _notesController.text = initial.notes ?? '';
      _purchaseDate = initial.purchaseDate;
      _expectedAt = initial.expectedAt;
      _dueDate = initial.dueDate;
      _paymentStatus = initial.paymentStatus;
      final productsById = {for (final p in _products) p.id: p};
      for (final item in initial.items) {
        final product = productsById[item.productId] ??
            PurchaseProduct(
              id: item.productId ?? '',
              name: item.description,
              cost: item.unitCost,
              price: 0,
              stock: 0,
              sku: item.sku,
              unit: item.unitName,
            );
        _lines.add(
          PurchaseLineInput(
            product: product,
            quantity: item.quantity,
            unitCost: item.unitCost,
            taxRate: item.taxRate,
            salePrice: product.price,
            imeis: List<String>.from(item.imeis),
          ),
        );
      }
    }
  }

  bool get _isEditing => widget.initial != null;

  @override
  void dispose() {
    _invoiceController.dispose();
    _ncfController.dispose();
    _notesController.dispose();
    _paidAmountController.dispose();
    _categoryController.dispose();
    _qtyController.dispose();
    _costController.dispose();
    _taxController.dispose();
    _marginController.dispose();
    _priceController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final subtotal = _round2(
      _lines.fold<double>(0, (sum, line) => sum + line.lineSubtotal),
    );
    final taxAmount = _round2(
      _lines.fold<double>(0, (sum, line) => sum + line.lineTax),
    );
    final total = _round2(subtotal + taxAmount);
    final dialogMobile = ResponsiveLayout.isMobile(context);

    return AlertDialog(
      title: Text(_isEditing ? 'Editar compra' : 'Nueva compra'),
      content: SizedBox(
        width: dialogMobile ? double.maxFinite : 760,
        child: Form(
          key: _formKey,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (widget.onCreateSupplier != null) ...[
                  _createButton(
                    label: 'Agregar proveedor',
                    icon: Icons.add_circle,
                    onPressed: _createSupplier,
                  ),
                  const SizedBox(height: 10),
                ],
                DropdownButtonFormField<String>(
                  key: ValueKey('supplier-$_supplierFieldVersion'),
                  initialValue: _supplierId,
                  decoration: const InputDecoration(labelText: 'Proveedor'),
                  items: _suppliers
                      .map(
                        (supplier) => DropdownMenuItem<String>(
                          value: supplier.id,
                          child: Text(supplier.name),
                        ),
                      )
                      .toList(growable: false),
                  onChanged: (value) => setState(() => _supplierId = value),
                  validator: (value) {
                    if (value == null || value.isEmpty) {
                      return 'Selecciona proveedor';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: TextFormField(
                        controller: _invoiceController,
                        decoration: const InputDecoration(
                          labelText: 'Número factura (opcional)',
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: TextFormField(
                        readOnly: true,
                        decoration: InputDecoration(
                          labelText: 'Fecha',
                          suffixIcon: IconButton(
                            onPressed: _pickDate,
                            icon: const Icon(Icons.calendar_month_outlined),
                          ),
                        ),
                        controller: TextEditingController(
                          text: formatDate(_purchaseDate),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                // NCF del comprobante de compra (para el reporte DGII 606).
                // Se escribe a mano y queda separado del número de factura.
                Container(
                  decoration: BoxDecoration(
                    color: AppTokens.background,
                    borderRadius: BorderRadius.circular(AppTokens.radius),
                    border: Border.all(color: AppTokens.border),
                  ),
                  padding: const EdgeInsets.fromLTRB(4, 0, 12, 0),
                  child: Column(
                    children: [
                      CheckboxListTile(
                        value: _assignNcf,
                        onChanged: (value) => setState(() {
                          _assignNcf = value ?? false;
                          if (!_assignNcf) _ncfController.clear();
                        }),
                        controlAffinity: ListTileControlAffinity.leading,
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                        title: const Text('Asignar NCF comprobante de compra'),
                      ),
                      if (_assignNcf)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(8, 0, 0, 12),
                          child: TextFormField(
                            controller: _ncfController,
                            textCapitalization: TextCapitalization.characters,
                            decoration: const InputDecoration(
                              labelText: 'No.',
                              hintText: 'Ej: B0100000123',
                            ),
                            validator: (value) {
                              // Opcional: si se deja vacío no pasa nada (se
                              // guarda sin NCF). Si se escribe algo, debe tener
                              // formato válido para que sirva en el 606.
                              final ncf = (value ?? '').trim();
                              if (ncf.isEmpty) return null;
                              if (!_isValidNcf(ncf)) {
                                return 'NCF inválido (ej: B0100000123)';
                              }
                              return null;
                            },
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: DropdownButtonFormField<String>(
                        initialValue: _paymentStatus,
                        decoration: const InputDecoration(labelText: 'Estado de pago'),
                        items: const [
                          DropdownMenuItem(value: 'pending', child: Text('Pendiente')),
                          DropdownMenuItem(value: 'partial', child: Text('Parcial')),
                          DropdownMenuItem(value: 'paid', child: Text('Pagado')),
                        ],
                        onChanged: (v) => setState(() => _paymentStatus = v ?? 'paid'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    if (_paymentStatus == 'partial')
                      Expanded(
                        child: TextFormField(
                          controller: _paidAmountController,
                          keyboardType: const TextInputType.numberWithOptions(
                            decimal: true,
                          ),
                          decoration: const InputDecoration(
                            labelText: 'Monto pagado ahora',
                            helperText: 'El resto queda como cuenta por pagar',
                          ),
                        ),
                      )
                    else
                      Expanded(
                        child: TextFormField(
                          readOnly: true,
                          decoration: InputDecoration(
                            labelText: 'Fecha esperada (opcional)',
                          hintText: _expectedAt == null ? 'Sin fecha' : formatDate(_expectedAt!),
                          suffixIcon: IconButton(
                            onPressed: _pickExpectedDate,
                            icon: const Icon(Icons.calendar_month_outlined),
                          ),
                        ),
                        controller: TextEditingController(
                          text: _expectedAt == null ? '' : formatDate(_expectedAt!),
                        ),
                      ),
                    ),
                  ],
                ),
                if (_paymentStatus != 'paid') ...[
                  const SizedBox(height: 10),
                  TextFormField(
                    readOnly: true,
                    decoration: InputDecoration(
                      labelText: 'Vence el (opcional)',
                      helperText:
                          'Si lo dejas vacío, el saldo queda sin fecha de vencimiento',
                      hintText:
                          _dueDate == null ? 'Sin fecha' : formatDate(_dueDate!),
                      suffixIcon: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (_dueDate != null)
                            IconButton(
                              tooltip: 'Quitar fecha',
                              onPressed: () => setState(() => _dueDate = null),
                              icon: const Icon(Icons.close, size: 18),
                            ),
                          IconButton(
                            onPressed: _pickDueDate,
                            icon: const Icon(Icons.calendar_month_outlined),
                          ),
                        ],
                      ),
                    ),
                    controller: TextEditingController(
                      text: _dueDate == null ? '' : formatDate(_dueDate!),
                    ),
                  ),
                ],
                const SizedBox(height: 10),
                TextFormField(
                  controller: _categoryController,
                  decoration: const InputDecoration(
                    labelText: 'Categoría (opcional)',
                    hintText: 'Ej: mercancía, suministros, servicios',
                  ),
                ),
                const SizedBox(height: 10),
                TextFormField(
                  controller: _notesController,
                  decoration: const InputDecoration(labelText: 'Notas'),
                ),
                const SizedBox(height: 16),
                if (widget.onCreateProduct != null)
                  _createButton(
                    label: 'Agregar item',
                    icon: Icons.add,
                    onPressed: _createProduct,
                  )
                else
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      'Agregar item',
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                const SizedBox(height: 10),
                if (dialogMobile)
                  Column(
                    children: [
                      _productPicker(),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: TextFormField(
                              controller: _qtyController,
                              keyboardType:
                                  const TextInputType.numberWithOptions(
                                    decimal: true,
                                  ),
                              decoration: const InputDecoration(
                                labelText: 'Cantidad',
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: TextFormField(
                              controller: _costController,
                              keyboardType:
                                  const TextInputType.numberWithOptions(
                                    decimal: true,
                                  ),
                              decoration: const InputDecoration(
                                labelText: 'Costo unitario',
                              ),
                              onChanged: (_) => _onCostChanged(),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: TextFormField(
                              controller: _marginController,
                              keyboardType:
                                  const TextInputType.numberWithOptions(
                                    decimal: true,
                                  ),
                              decoration: const InputDecoration(
                                labelText: 'Margen %',
                                hintText: 'Ej: 20',
                              ),
                              onChanged: (_) => _syncPriceFromMargin(),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: TextFormField(
                              controller: _taxController,
                              keyboardType:
                                  const TextInputType.numberWithOptions(
                                    decimal: true,
                                  ),
                              decoration: const InputDecoration(
                                labelText: 'ITBIS %',
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      TextFormField(
                        controller: _priceController,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        decoration: const InputDecoration(
                          labelText: 'Precio venta',
                        ),
                        onChanged: (_) => _syncMarginFromPrice(),
                      ),
                      const SizedBox(height: 10),
                      Align(
                        alignment: Alignment.centerRight,
                        child: FilledButton(
                          onPressed: _addLine,
                          child: const Text('Agregar'),
                        ),
                      ),
                    ],
                  )
                else ...[
                  // El buscador va solo en su fila: compartiendo fila con los
                  // seis campos numéricos le quedaban ~200 px y la lista de
                  // productos salía igual de estrecha.
                  _productPicker(),
                  const SizedBox(height: 10),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: TextFormField(
                          controller: _qtyController,
                          keyboardType: const TextInputType.numberWithOptions(
                            decimal: true,
                          ),
                          decoration: const InputDecoration(
                            labelText: 'Cantidad',
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: TextFormField(
                          controller: _costController,
                          keyboardType: const TextInputType.numberWithOptions(
                            decimal: true,
                          ),
                          decoration: const InputDecoration(
                            labelText: 'Costo unitario',
                          ),
                          onChanged: (_) => _onCostChanged(),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: TextFormField(
                          controller: _marginController,
                          keyboardType: const TextInputType.numberWithOptions(
                            decimal: true,
                          ),
                          decoration: const InputDecoration(
                            labelText: 'Margen %',
                            hintText: 'Ej: 20',
                          ),
                          onChanged: (_) => _syncPriceFromMargin(),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: TextFormField(
                          controller: _taxController,
                          keyboardType: const TextInputType.numberWithOptions(
                            decimal: true,
                          ),
                          decoration: const InputDecoration(
                            labelText: 'ITBIS %',
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: TextFormField(
                          controller: _priceController,
                          keyboardType: const TextInputType.numberWithOptions(
                            decimal: true,
                          ),
                          decoration: const InputDecoration(
                            labelText: 'Precio venta',
                          ),
                          onChanged: (_) => _syncMarginFromPrice(),
                        ),
                      ),
                      const SizedBox(width: 10),
                      FilledButton(
                        onPressed: _addLine,
                        child: const Text('Agregar'),
                      ),
                    ],
                  ),
                ],
                const SizedBox(height: 10),
                if (_lines.isEmpty)
                  const Align(
                    alignment: Alignment.centerLeft,
                    child: Text('No hay items agregados.'),
                  )
                else
                  Column(
                    children: _lines
                        .asMap()
                        .entries
                        .map((entry) {
                          final index = entry.key;
                          final line = entry.value;
                          return _PurchaseLineTile(
                            key: ValueKey(
                                '${line.product.id}-$index'),
                            line: line,
                            mobile: dialogMobile,
                            onChanged: () => setState(() {}),
                            onRemove: () => _removeLine(index),
                          );
                        })
                        .toList(growable: false),
                  ),
                const Divider(height: 20),
                _totalRow('Subtotal', money(subtotal)),
                const SizedBox(height: 4),
                _totalRow('ITBIS', money(taxAmount)),
                const SizedBox(height: 4),
                _totalRow('Total', money(total), emphasized: true),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancelar'),
        ),
        FilledButton(
          onPressed: _submit,
          child: Text(_isEditing ? 'Guardar cambios' : 'Registrar compra'),
        ),
      ],
    );
  }

  Widget _totalRow(String label, String value, {bool emphasized = false}) {
    final style = emphasized
        ? Theme.of(
            context,
          ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)
        : Theme.of(context).textTheme.bodyMedium;

    return Row(
      children: [
        Expanded(child: Text(label, style: style)),
        Text(value, style: style),
      ],
    );
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _purchaseDate,
      firstDate: DateTime(2020),
      lastDate: DateTime(2100),
    );
    if (picked == null) return;
    setState(() => _purchaseDate = picked);
  }

  Future<void> _pickExpectedDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _expectedAt ?? DateTime.now().add(const Duration(days: 7)),
      firstDate: DateTime(2020),
      lastDate: DateTime(2100),
    );
    if (picked == null) return;
    setState(() => _expectedAt = picked);
  }

  Future<void> _pickDueDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _dueDate ?? _purchaseDate.add(const Duration(days: 30)),
      firstDate: DateTime(2020),
      lastDate: DateTime(2100),
    );
    if (picked == null) return;
    setState(() => _dueDate = picked);
  }

  /// Cambió el costo: el precio de venta se queda fijo (es el que ya tiene
  /// el producto) y el margen se ajusta a él. Pedido de los clientes (28 dic
  /// 2026): antes se reescribía el precio. Solo si todavía no hay precio,
  /// sale del margen.
  void _onCostChanged() {
    final price = double.tryParse(_priceController.text.trim()) ?? 0;
    if (price > 0) {
      _syncMarginFromPrice();
    } else {
      _syncPriceFromMargin();
    }
  }

  /// Se escribió el margen → se reescribe el precio de venta
  /// (costo + costo × %). Con el margen vacío, el precio se respeta tal cual.
  void _syncPriceFromMargin() {
    final marginText = _marginController.text.trim();
    if (marginText.isEmpty) return;
    final margin = double.tryParse(marginText);
    final cost = double.tryParse(_costController.text.trim());
    if (margin == null || cost == null) return;
    _priceController.text = priceFromMargin(cost, margin).toStringAsFixed(2);
  }

  /// Buscador de producto de la fila "Agregar item".
  Widget _productPicker() {
    return _ProductAutocomplete(
      key: ValueKey('product-$_productFieldVersion'),
      products: _products,
      selectedId: _lineProductId,
      onSelected: _selectLineProduct,
    );
  }

  /// Botón ancho de alta rápida (proveedor o producto) que abre el
  /// formulario completo y deja elegido lo que se cree.
  Widget _createButton({
    required String label,
    required IconData icon,
    required VoidCallback onPressed,
  }) {
    return SizedBox(
      width: double.infinity,
      child: FilledButton.icon(
        onPressed: onPressed,
        icon: Icon(icon),
        label: Text(label),
      ),
    );
  }

  void _selectLineProduct(PurchaseProduct product) {
    setState(() {
      _lineProductId = product.id;
      _costController.text = product.cost.toStringAsFixed(2);
      _priceController.text = product.price.toStringAsFixed(2);
      _syncMarginFromPrice();
    });
  }

  Future<void> _createSupplier() async {
    final supplier = await widget.onCreateSupplier?.call();
    if (supplier == null || !mounted) return;
    setState(() {
      _suppliers
        ..removeWhere((s) => s.id == supplier.id)
        ..add(supplier)
        ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      _supplierId = supplier.id;
      _supplierFieldVersion++;
    });
  }

  /// Crea el producto y lo deja listo en "Agregar item" con su costo y precio;
  /// falta solo la cantidad y "Agregar".
  Future<void> _createProduct() async {
    final product = await widget.onCreateProduct?.call();
    if (product == null || !mounted) return;
    setState(() {
      _products
        ..removeWhere((p) => p.id == product.id)
        ..add(product);
      _productFieldVersion++;
    });
    _selectLineProduct(product);
  }

  /// El precio de venta se escribió a mano → el margen se ajusta a ese precio.
  void _syncMarginFromPrice() {
    final cost = double.tryParse(_costController.text.trim()) ?? 0;
    final price = double.tryParse(_priceController.text.trim());
    if (price == null) return;
    final margin = marginFromPrice(cost, price);
    _marginController.text = margin == null ? '' : formatMargin(margin);
  }

  Future<void> _addLine() async {
    final productId = _lineProductId;
    if (productId == null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Selecciona un producto.')));
      return;
    }

    final qty = double.tryParse(_qtyController.text);
    final cost = double.tryParse(_costController.text);
    final tax = double.tryParse(_taxController.text);
    final price = double.tryParse(_priceController.text) ?? 0;

    if (qty == null || qty <= 0 || cost == null || cost < 0 || tax == null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Datos de ítem inválidos.')));
      return;
    }

    final product = _products.firstWhere((item) => item.id == productId);

    // Producto con "Agregar IMEI en la compra": se piden los equipos que
    // entran y la cantidad de la línea pasa a ser la cantidad de IMEIs.
    var quantity = qty;
    var imeis = const <String>[];
    if (product.imeiOnPurchase) {
      final captured = await showDialog<List<String>>(
        context: context,
        builder: (_) => _ImeiCaptureDialog(
          productName: product.name,
          initialBoxes: qty.round().clamp(1, 200),
        ),
      );
      if (captured == null || !mounted) return;
      if (captured.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Escribe al menos un IMEI.')),
        );
        return;
      }
      imeis = captured;
      quantity = captured.length.toDouble();
    }

    setState(() {
      _lines.add(
        PurchaseLineInput(
          product: product,
          quantity: quantity,
          unitCost: cost,
          taxRate: tax,
          salePrice: price < 0 ? 0 : price,
          imeis: List<String>.from(imeis),
        ),
      );

      _qtyController.text = '1';
    });
  }

  void _removeLine(int index) {
    setState(() => _lines.removeAt(index));
  }

  void _submit() {
    if (!_formKey.currentState!.validate()) return;

    if (_lines.isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Agrega al menos un item.')));
      return;
    }

    final supplierId = _supplierId;
    if (supplierId == null || supplierId.isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Selecciona proveedor.')));
      return;
    }

    Navigator.of(context).pop(
      PurchaseCreateInput(
        supplierId: supplierId,
        purchaseDate: _purchaseDate,
        items: List<PurchaseLineInput>.from(_lines),
        invoiceNumber: _invoiceController.text,
        ncf: _assignNcf ? _ncfController.text.trim() : null,
        notes: _notesController.text,
        paymentStatus: _paymentStatus,
        paidAmount: double.tryParse(_paidAmountController.text.trim()),
        purchaseCategory: _categoryController.text,
        expectedAt: _expectedAt,
        dueDate: _paymentStatus == 'paid' ? null : _dueDate,
      ),
    );
  }
}

/// Fila editable de un item ya agregado a la compra. Permite cambiar
/// cantidad, costo, ITBIS y precio de venta en línea, y muestra la foto del
/// producto (igual que en ventas).
class _PurchaseLineTile extends StatefulWidget {
  const _PurchaseLineTile({
    super.key,
    required this.line,
    required this.mobile,
    required this.onChanged,
    required this.onRemove,
  });

  final PurchaseLineInput line;
  final bool mobile;
  final VoidCallback onChanged;
  final VoidCallback onRemove;

  @override
  State<_PurchaseLineTile> createState() => _PurchaseLineTileState();
}

class _PurchaseLineTileState extends State<_PurchaseLineTile> {
  late final TextEditingController _qty;
  late final TextEditingController _cost;
  late final TextEditingController _tax;
  late final TextEditingController _price;

  @override
  void initState() {
    super.initState();
    _qty = TextEditingController(text: _fmt(widget.line.quantity));
    _cost = TextEditingController(text: _fmt(widget.line.unitCost));
    _tax = TextEditingController(text: _fmt(widget.line.taxRate));
    _price = TextEditingController(text: _fmt(widget.line.salePrice));
  }

  @override
  void dispose() {
    _qty.dispose();
    _cost.dispose();
    _tax.dispose();
    _price.dispose();
    super.dispose();
  }

  String _fmt(double v) => v.toStringAsFixed(2);

  void _apply() {
    final line = widget.line;
    line.quantity = double.tryParse(_qty.text) ?? line.quantity;
    line.unitCost = double.tryParse(_cost.text) ?? line.unitCost;
    line.taxRate = double.tryParse(_tax.text) ?? line.taxRate;
    line.salePrice = double.tryParse(_price.text) ?? line.salePrice;
    widget.onChanged();
    setState(() {});
  }

  Widget _numField(
    TextEditingController c,
    String label, {
    bool enabled = true,
  }) {
    return TextFormField(
      controller: c,
      enabled: enabled,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      decoration: InputDecoration(labelText: label, isDense: true),
      onChanged: (_) => _apply(),
    );
  }

  /// Reabre el cuadro de IMEIs de una línea ya agregada. La cantidad queda
  /// clavada a la cantidad de equipos: un IMEI, una unidad.
  Future<void> _editImeis() async {
    final line = widget.line;
    final captured = await showDialog<List<String>>(
      context: context,
      builder: (_) => _ImeiCaptureDialog(
        productName: line.product.name,
        initialBoxes: line.quantity.round().clamp(1, 200),
        initialImeis: line.imeis,
      ),
    );
    if (captured == null || !mounted) return;
    line.imeis
      ..clear()
      ..addAll(captured);
    line.quantity = captured.length.toDouble();
    _qty.text = _fmt(line.quantity);
    widget.onChanged();
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final line = widget.line;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _ProductThumb(
                imageUrl: line.product.imageUrl,
                name: line.product.name,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  line.product.name,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
              Text(
                money(line.lineTotal),
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              IconButton(
                onPressed: widget.onRemove,
                icon: const Icon(Icons.delete_outline),
              ),
            ],
          ),
          const SizedBox(height: 6),
          if (widget.mobile) ...[
            Row(
              children: [
                Expanded(
                  child: _numField(
                    _qty,
                    'Cantidad',
                    enabled: line.imeis.isEmpty,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(child: _numField(_cost, 'Costo')),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(child: _numField(_tax, 'ITBIS %')),
                const SizedBox(width: 8),
                Expanded(child: _numField(_price, 'Precio venta')),
              ],
            ),
          ] else
            Row(
              children: [
                Expanded(
                  child: _numField(
                    _qty,
                    'Cantidad',
                    enabled: line.imeis.isEmpty,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(child: _numField(_cost, 'Costo')),
                const SizedBox(width: 8),
                Expanded(child: _numField(_tax, 'ITBIS %')),
                const SizedBox(width: 8),
                Expanded(child: _numField(_price, 'Precio venta')),
              ],
            ),
          if (line.product.imeiOnPurchase || line.imeis.isNotEmpty) ...[
            const SizedBox(height: 8),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: line.imeis.isEmpty
                      ? const Text(
                          'Sin IMEIs asignados',
                          style: TextStyle(
                            fontSize: 12,
                            color: AppTokens.textMuted,
                          ),
                        )
                      : Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            for (final imei in line.imeis)
                              Chip(
                                label: Text(
                                  imei,
                                  style: const TextStyle(fontSize: 11),
                                ),
                                materialTapTargetSize:
                                    MaterialTapTargetSize.shrinkWrap,
                                visualDensity: VisualDensity.compact,
                              ),
                          ],
                        ),
                ),
                TextButton.icon(
                  onPressed: _editImeis,
                  icon: const Icon(Icons.qr_code_2, size: 18),
                  label: Text('IMEI (${line.imeis.length})'),
                ),
              ],
            ),
          ],
          const Divider(height: 16),
        ],
      ),
    );
  }
}

/// Cuadro para escribir los IMEIs que entran por la compra. Arranca con una
/// casilla por cada unidad de la cantidad escrita y el botón `+` agrega otra,
/// para ir metiendo tantos equipos como haga falta.
class _ImeiCaptureDialog extends StatefulWidget {
  const _ImeiCaptureDialog({
    required this.productName,
    this.initialBoxes = 1,
    this.initialImeis = const <String>[],
  });

  final String productName;

  /// Casillas vacías con las que abre el cuadro (la cantidad de la línea).
  final int initialBoxes;

  /// IMEIs ya capturados, al reabrir el cuadro para corregirlos.
  final List<String> initialImeis;

  @override
  State<_ImeiCaptureDialog> createState() => _ImeiCaptureDialogState();
}

class _ImeiCaptureDialogState extends State<_ImeiCaptureDialog> {
  late final List<TextEditingController> _controllers;

  @override
  void initState() {
    super.initState();
    final initial = widget.initialImeis;
    final count = initial.isNotEmpty
        ? initial.length
        : (widget.initialBoxes < 1 ? 1 : widget.initialBoxes);
    _controllers = List.generate(
      count,
      (i) => TextEditingController(text: i < initial.length ? initial[i] : ''),
    );
  }

  @override
  void dispose() {
    for (final controller in _controllers) {
      controller.dispose();
    }
    super.dispose();
  }

  void _addBox() {
    setState(() => _controllers.add(TextEditingController()));
  }

  void _removeBox(int index) {
    if (_controllers.length == 1) {
      _controllers.first.clear();
      setState(() {});
      return;
    }
    setState(() => _controllers.removeAt(index).dispose());
  }

  /// IMEIs escritos, sin vacíos ni repetidos (el orden se respeta).
  List<String> _collect() {
    final result = <String>[];
    for (final controller in _controllers) {
      final value = controller.text.trim();
      if (value.isEmpty || result.contains(value)) continue;
      result.add(value);
    }
    return result;
  }

  @override
  Widget build(BuildContext context) {
    final filled = _collect().length;
    return AlertDialog(
      title: const Text('IMEI de los equipos'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                widget.productName,
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 4),
              const Text(
                'Escribe un IMEI por casilla. El botón + agrega otra casilla; '
                'la cantidad de la línea será la cantidad de IMEIs.',
                style: TextStyle(fontSize: 12, color: AppTokens.textMuted),
              ),
              const SizedBox(height: 12),
              for (var i = 0; i < _controllers.length; i++)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _controllers[i],
                          autofocus: i == 0,
                          textInputAction: TextInputAction.next,
                          onChanged: (_) => setState(() {}),
                          onSubmitted: (_) {
                            if (i == _controllers.length - 1) _addBox();
                          },
                          decoration: InputDecoration(
                            labelText: 'IMEI ${i + 1}',
                            isDense: true,
                            border: const OutlineInputBorder(),
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Quitar',
                        onPressed: () => _removeBox(i),
                        icon: const Icon(Icons.close, size: 18),
                      ),
                    ],
                  ),
                ),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: _addBox,
                  icon: const Icon(Icons.add_circle, color: AppTokens.primary),
                  label: const Text('Agregar IMEI'),
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '$filled IMEI${filled == 1 ? '' : 's'} escrito'
                '${filled == 1 ? '' : 's'}',
                style: const TextStyle(
                  fontSize: 12,
                  color: AppTokens.textMuted,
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
          onPressed: filled == 0
              ? null
              : () => Navigator.of(context).pop(_collect()),
          child: const Text('Guardar'),
        ),
      ],
    );
  }
}

/// Miniatura cuadrada de la foto del producto, con inicial como respaldo.
class _ProductThumb extends StatelessWidget {
  const _ProductThumb({required this.imageUrl, required this.name});

  final String? imageUrl;
  final String name;

  @override
  Widget build(BuildContext context) {
    final trimmed = name.trim();
    final initial = trimmed.isNotEmpty ? trimmed[0].toUpperCase() : '?';
    final hasImage = imageUrl != null && imageUrl!.trim().isNotEmpty;
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: Container(
        width: 42,
        height: 42,
        color: const Color(0xFFF1F5F9),
        child: hasImage
            ? Image.network(
                imageUrl!,
                fit: BoxFit.cover,
                cacheWidth: 120,
                cacheHeight: 120,
                filterQuality: FilterQuality.medium,
                errorBuilder: (_, _, _) => _fallback(initial),
              )
            : _fallback(initial),
      ),
    );
  }

  Widget _fallback(String initial) => Center(
        child: Text(
          initial,
          style: const TextStyle(
            fontWeight: FontWeight.w700,
            color: Color(0xFF64748B),
          ),
        ),
      );
}

/// Diálogo de solo lectura para ver el detalle de una compra (el "ojito").
/// Abre el detalle de una compra desde otra pantalla — por ejemplo el
/// historial del producto en Inventario.
Future<void> showPurchaseDetailDialog(
  BuildContext context,
  WidgetRef ref,
  String purchaseId,
) async {
  final PurchaseDetail? detail;
  try {
    detail =
        await ref.read(purchasesRepositoryProvider).fetchPurchaseDetail(purchaseId);
  } catch (error) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(loadErrorMessage('No se pudo cargar la compra', error))),
    );
    return;
  }
  if (detail == null || !context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (_) =>
        _PurchaseDetailDialog(purchaseId: purchaseId, detail: detail!),
  );
}

class _PurchaseDetailDialog extends ConsumerWidget {
  const _PurchaseDetailDialog({required this.purchaseId, required this.detail});

  final String purchaseId;
  final PurchaseDetail detail;

  Future<void> _print(BuildContext context, WidgetRef ref) async {
    try {
      final job = await ref
          .read(purchasesRepositoryProvider)
          .preparePurchasePrintJob(purchaseId);
      if (!context.mounted) return;
      if (job == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('No se pudo preparar la impresión.')),
        );
        return;
      }
      await PrintReceiptDialog.show(context, job);
    } catch (error) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('No se pudo imprimir: $error')),
      );
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return AlertDialog(
      title: Text('Compra ${detail.purchaseNumber ?? ''}'.trim()),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _kv('Proveedor', detail.supplierName),
              _kv('Fecha', formatDate(detail.purchaseDate)),
              if (detail.invoiceNumber != null &&
                  detail.invoiceNumber!.isNotEmpty)
                _kv('Factura', detail.invoiceNumber!),
              if (detail.ncf != null && detail.ncf!.isNotEmpty)
                _kv('NCF', detail.ncf!),
              if (detail.purchaseCategory != null &&
                  detail.purchaseCategory!.isNotEmpty)
                _kv('Categoría', detail.purchaseCategory!),
              if (detail.notes != null && detail.notes!.isNotEmpty)
                _kv('Notas', detail.notes!),
              const Divider(height: 24),
              Row(
                children: const [
                  Expanded(flex: 4, child: _DetailHead('Producto')),
                  Expanded(child: _DetailHead('Cant.', right: true)),
                  Expanded(flex: 2, child: _DetailHead('Costo', right: true)),
                  Expanded(flex: 2, child: _DetailHead('Total', right: true)),
                ],
              ),
              const SizedBox(height: 4),
              ...detail.items.map(
                (it) => Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: Row(
                    children: [
                      Expanded(flex: 4, child: Text(it.description)),
                      Expanded(
                        child: Text(qty(it.quantity),
                            textAlign: TextAlign.right),
                      ),
                      Expanded(
                        flex: 2,
                        child: Text(money(it.unitCost),
                            textAlign: TextAlign.right),
                      ),
                      Expanded(
                        flex: 2,
                        child: Text(
                          money(it.lineTotal),
                          textAlign: TextAlign.right,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const Divider(height: 24),
              _totalLine('Subtotal', money(detail.subtotal)),
              _totalLine('ITBIS', money(detail.taxAmount)),
              _totalLine('Total', money(detail.totalAmount), emphasized: true),
            ],
          ),
        ),
      ),
      actions: [
        TextButton.icon(
          onPressed: () => _print(context, ref),
          icon: const Icon(Icons.print_outlined, size: 18),
          label: const Text('Imprimir'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cerrar'),
        ),
      ],
    );
  }

  Widget _kv(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 110,
            child: Text(
              label,
              style: const TextStyle(
                color: AppTokens.mutedForeground,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          Expanded(child: Text(value)),
        ],
      ),
    );
  }

  Widget _totalLine(String label, String value, {bool emphasized = false}) {
    final style = TextStyle(
      fontWeight: emphasized ? FontWeight.w800 : FontWeight.w500,
      fontSize: emphasized ? 16 : 14,
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          Expanded(child: Text(label, style: style)),
          Text(value, style: style),
        ],
      ),
    );
  }
}

class _DetailHead extends StatelessWidget {
  const _DetailHead(this.text, {this.right = false});

  final String text;
  final bool right;

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      textAlign: right ? TextAlign.right : TextAlign.left,
      style: const TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w700,
        color: AppTokens.mutedForeground,
      ),
    );
  }
}

/// Header de la tabla virtualizada de compras (fijo arriba del ListView).
class _PurchaseRowHeader extends StatelessWidget {
  const _PurchaseRowHeader();

  @override
  Widget build(BuildContext context) {
    return Container(
      color: AppTokens.background,
      padding: const EdgeInsets.symmetric(
          horizontal: AppTokens.s16, vertical: AppTokens.s10),
      child: const Row(
        children: [
          Expanded(flex: 2, child: _ColumnLabel('Fecha')),
          Expanded(flex: 2, child: _ColumnLabel('Compra')),
          Expanded(flex: 2, child: _ColumnLabel('Factura')),
          Expanded(flex: 3, child: _ColumnLabel('Proveedor')),
          Expanded(flex: 2, child: _ColumnLabel('Estado')),
          Expanded(flex: 2, child: _ColumnLabel('Pago')),
          Expanded(flex: 2, child: _ColumnLabel('Recepción')),
          Expanded(
              flex: 2,
              child: _ColumnLabel('Total', align: TextAlign.right)),
          SizedBox(
            width: 156,
            child: _ColumnLabel('Acciones', align: TextAlign.center),
          ),
        ],
      ),
    );
  }
}

class _ColumnLabel extends StatelessWidget {
  const _ColumnLabel(this.text, {this.align = TextAlign.left});

  final String text;
  final TextAlign align;

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      textAlign: align,
      style: const TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w700,
        color: AppTokens.mutedForeground,
        letterSpacing: 0.3,
      ),
    );
  }
}

/// Fila virtualizada de la tabla de compras. Con
/// `ListView.builder(itemExtent: 56)`.
class _PurchaseRow extends StatelessWidget {
  const _PurchaseRow({
    super.key,
    required this.purchase,
    required this.onView,
    required this.onEdit,
    required this.onPrint,
    required this.onDelete,
  });

  final PurchaseSummary purchase;
  final VoidCallback onView;
  final VoidCallback onEdit;
  final VoidCallback onPrint;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: AppTokens.border)),
      ),
      padding: const EdgeInsets.symmetric(horizontal: AppTokens.s16),
      child: Row(
        children: [
          Expanded(
            flex: 2,
            child: Text(
              formatDate(purchase.purchaseDate),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 13),
            ),
          ),
          Expanded(
            flex: 2,
            child: Text(
              purchase.purchaseNumber ?? '-',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 13),
            ),
          ),
          Expanded(
            flex: 2,
            child: Text(
              purchase.invoiceNumber ?? '-',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 13),
            ),
          ),
          Expanded(
            flex: 3,
            child: Text(
              purchase.supplierName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          Expanded(
            flex: 2,
            child: StatusBadge(
              label: _pretty(purchase.status),
              status: purchase.status,
            ),
          ),
          Expanded(
            flex: 2,
            child: StatusBadge(
              label: _prettyPayment(purchase.paymentStatus),
              status: _paymentStatusKey(purchase.paymentStatus),
            ),
          ),
          Expanded(
            flex: 2,
            child: _ReceiptProgress(purchase: purchase),
          ),
          Expanded(
            flex: 2,
            child: Text(
              money(purchase.totalAmount),
              textAlign: TextAlign.right,
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          SizedBox(
            width: 156,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                IconButton(
                  tooltip: 'Ver',
                  icon: const Icon(Icons.visibility_outlined, size: 18),
                  onPressed: onView,
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                ),
                IconButton(
                  tooltip: 'Editar',
                  icon: const Icon(Icons.edit_outlined, size: 18),
                  onPressed: onEdit,
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                ),
                IconButton(
                  tooltip: 'Imprimir',
                  icon: const Icon(Icons.print_outlined, size: 18),
                  onPressed: onPrint,
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                ),
                IconButton(
                  tooltip: 'Eliminar',
                  icon: const Icon(Icons.delete_outline,
                      size: 18, color: AppTokens.error),
                  onPressed: onDelete,
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _KpisGrid extends StatelessWidget {
  const _KpisGrid({required this.count, required this.total});

  final int count;
  final double total;

  @override
  Widget build(BuildContext context) {
    final cards = [
      KPICard(
        label: 'Transacciones',
        value: count.toString(),
        icon: Icons.shopping_bag_outlined,
        trend: 'Compras registradas',
      ),
      KPICard(
        label: 'Total listado',
        value: money(total),
        icon: Icons.attach_money_rounded,
        trend: 'Monto total',
      ),
    ];

    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < AppTokens.breakpointCompact) {
          return Column(
            children: [cards[0], const SizedBox(height: AppTokens.s12), cards[1]],
          );
        }
        return Row(
          children: [
            Expanded(child: cards[0]),
            const SizedBox(width: AppTokens.s12),
            Expanded(child: cards[1]),
          ],
        );
      },
    );
  }
}

String _pretty(String value) {
  if (value.isEmpty) return '-';
  return value
      .split('_')
      .map(
        (part) => part.isEmpty
            ? part
            : '${part[0].toUpperCase()}${part.substring(1)}',
      )
      .join(' ');
}

String _prettyPayment(String value) {
  switch (value) {
    case 'pending':
      return 'Pendiente';
    case 'partial':
      return 'Parcial';
    case 'paid':
      return 'Pagado';
    default:
      return _pretty(value);
  }
}

String _paymentStatusKey(String value) {
  switch (value) {
    case 'paid':
      return 'active';
    case 'partial':
      return 'partial';
    case 'pending':
    default:
      return 'inactive';
  }
}

double _round2(double value) => (value * 100).roundToDouble() / 100;

/// Valida el formato de un NCF físico dominicano. Debe coincidir con el
/// `is_valid_ncf` de la base de datos (regex `^[BAE][0-9]{2}-?[0-9]{8,10}$`)
/// para que lo que pasa la validación local también sirva en el reporte 606.
final _ncfPattern = RegExp(r'^[BAE][0-9]{2}-?[0-9]{8,10}$');

bool _isValidNcf(String value) => _ncfPattern.hasMatch(value.trim());

class _ReceiptProgress extends StatelessWidget {
  const _ReceiptProgress({required this.purchase});

  final PurchaseSummary purchase;

  @override
  Widget build(BuildContext context) {
    if (purchase.linesCount == 0) {
      return const Text('-', style: TextStyle(color: AppTokens.mutedForeground));
    }

    final pct = purchase.receiptProgress;
    final label =
        '${purchase.receivedQuantity.toStringAsFixed(0)}/${purchase.itemsQuantity.toStringAsFixed(0)}';

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          width: 48,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(AppTokens.radiusS),
            child: LinearProgressIndicator(
              value: pct,
              minHeight: 6,
              color: pct >= 1 ? AppTokens.success : AppTokens.warning,
            ),
          ),
        ),
        const SizedBox(width: 6),
        Text(label, style: const TextStyle(fontSize: 12)),
      ],
    );
  }
}

/// Campo de selección de producto con búsqueda por nombre.
/// Reemplaza al Dropdown para que el usuario pueda tipear y filtrar.
class _ProductAutocomplete extends StatefulWidget {
  const _ProductAutocomplete({
    super.key,
    required this.products,
    required this.selectedId,
    required this.onSelected,
  });

  final List<PurchaseProduct> products;
  final String? selectedId;
  final ValueChanged<PurchaseProduct> onSelected;

  @override
  State<_ProductAutocomplete> createState() => _ProductAutocompleteState();
}

class _ProductAutocompleteState extends State<_ProductAutocomplete> {
  @override
  Widget build(BuildContext context) {
    return Autocomplete<PurchaseProduct>(
      initialValue: widget.selectedId == null
          ? const TextEditingValue()
          : TextEditingValue(
              text: widget.products
                  .firstWhere(
                    (p) => p.id == widget.selectedId,
                    orElse: () => widget.products.first,
                  )
                  .name,
            ),
      displayStringForOption: (product) => product.name,
      // Sin texto se listan TODOS los productos (la lista es perezosa, así
      // que miles de filas no pesan). Antes solo salían los primeros 20.
      optionsBuilder: (textEditingValue) {
        final query = textEditingValue.text.trim().toLowerCase();
        if (query.isEmpty) return widget.products;
        return widget.products.where(
          (product) =>
              product.name.toLowerCase().contains(query) ||
              (product.sku ?? '').toLowerCase().contains(query) ||
              (product.barcode ?? '').toLowerCase().contains(query),
        );
      },
      onSelected: widget.onSelected,
      fieldViewBuilder: (
        context,
        controller,
        focusNode,
        onFieldSubmitted,
      ) {
        return TextFormField(
          controller: controller,
          focusNode: focusNode,
          decoration: InputDecoration(
            labelText: 'Producto',
            hintText: 'Busca por nombre, SKU o código de barras',
            suffixIcon: controller.text.isEmpty
                ? const Icon(Icons.search, size: 18)
                : IconButton(
                    icon: const Icon(Icons.clear, size: 18),
                    onPressed: () {
                      controller.clear();
                      focusNode.requestFocus();
                    },
                  ),
          ),
          onFieldSubmitted: (_) => onFieldSubmitted(),
        );
      },
      optionsViewBuilder: (context, onSelected, options) {
        return Align(
          alignment: Alignment.topLeft,
          child: Material(
            elevation: 4,
            borderRadius: BorderRadius.circular(8),
            clipBehavior: Clip.antiAlias,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 420),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
                    child: Text(
                      '${qty(options.length)} producto'
                      '${options.length == 1 ? '' : 's'}',
                      style: const TextStyle(
                        fontSize: 11,
                        color: AppTokens.mutedForeground,
                      ),
                    ),
                  ),
                  const Divider(height: 1),
                  Flexible(
                    child: ListView.builder(
                      padding: EdgeInsets.zero,
                      shrinkWrap: true,
                      itemCount: options.length,
                      itemBuilder: (context, index) {
                        final product = options.elementAt(index);
                        final code = product.sku ?? product.barcode;
                        return InkWell(
                          onTap: () => onSelected(product),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 8,
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        product.name,
                                        style: const TextStyle(
                                          fontWeight: FontWeight.w500,
                                        ),
                                      ),
                                      Text(
                                        [
                                          if (code != null && code.isNotEmpty)
                                            code,
                                          'Stock: ${qty(product.stock)}',
                                        ].join(' · '),
                                        style: const TextStyle(
                                          fontSize: 11,
                                          color: AppTokens.mutedForeground,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  money(product.cost),
                                  style: const TextStyle(
                                    fontSize: 12,
                                    color: AppTokens.mutedForeground,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
