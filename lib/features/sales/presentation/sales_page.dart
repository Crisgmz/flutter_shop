import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/tokens.dart';
import '../../../shared/formatters/formatters.dart';
import '../../../shared/responsive/responsive_layout.dart';
import '../../../shared/widgets/app_snackbar.dart';
import '../../../shared/widgets/ncf_stock_banner.dart';
import '../../../shared/widgets/print_receipt_dialog.dart';
import '../../../shared/widgets/role_gate.dart';
import '../../auth/presentation/auth_providers.dart' show supabaseClientProvider;
import '../../cash_register/presentation/cash_register_providers.dart';
import '../../dashboard/presentation/dashboard_providers.dart'
    show dashboardSalesProviders;
import '../../clients/data/clients_repository.dart';
import '../../clients/presentation/client_form_dialog.dart';
import '../../clients/presentation/clients_providers.dart';
import '../../fiscal_documents/data/fiscal_labels.dart' show fiscalReceiptCode;
import '../../inventory/data/inventory_repository.dart';
import '../../inventory/presentation/inventory_providers.dart';
import '../../inventory/presentation/product_form_dialog.dart';
import '../../printing/data/printing.dart';
import '../../settings/presentation/app_settings_providers.dart';
import '../../settings/presentation/settings_providers.dart'
    show companyEcfSettingsProvider;
import '../data/sales_repository.dart';
import '../domain/payment_rules.dart';
import '../domain/sale_checkout_service.dart'
    show
        CardSurcharge,
        CreditSplit,
        fromCents,
        kProformaReceiptType,
        receiptTypeNeedsFiscalClient,
        toCents;
import 'credit_note_rules.dart' show returnCarriesB04;
import 'pos_scan_listener.dart';
import 'sale_invoice_details_fields.dart';
import 'sales_history_providers.dart';
import 'sales_providers.dart';
import 'seller_picker.dart';
import '../../../shared/widgets/empty_state.dart';

class SalesPage extends ConsumerStatefulWidget {
  const SalesPage({super.key});

  @override
  ConsumerState<SalesPage> createState() => _SalesPageState();
}

/// Qué hacer cuando el cliente que se está creando ya parece existir.
enum _DuplicateClientChoice { useExisting, createAnyway }

/// Formas de reembolso de una devolución (solo dos, pedido del 6 oct 2026;
/// nombres del 21 dic: "consumir" va con la nota de crédito):
///   · `cash`: sale de la gaveta y baja el esperado en caja; se le entrega al
///     cliente.
///   · `credit_note`: no sale dinero; queda como saldo a favor del cliente
///     (migración 98) y el POS se lo descuenta cuando consume, ahora mismo o
///     en otra compra.
const _refundMethods = <MapEntry<String, String>>[
  MapEntry('cash', 'Efectivo'),
  MapEntry('credit_note', 'Nota de crédito o consumir'),
];

class _SalesPageState extends ConsumerState<SalesPage> {
  final _searchController = TextEditingController();
  final _notesController = TextEditingController();
  final _saleNumberController = TextEditingController();

  // Factura A4 clásica: solo se muestran si la empresa usa ese formato.
  final _projectController = TextEditingController();
  final _locationController = TextEditingController();
  final _conceptController = TextEditingController();

  SaleInvoiceDetails get _invoiceDetails => SaleInvoiceDetails(
        project: _projectController.text,
        location: _locationController.text,
        concept: _conceptController.text,
      );

  /// Foco del buscador. La pistola de código de barras "teclea" donde esté el
  /// foco: lo devolvemos al buscador después de agregar al carrito para que el
  /// siguiente escaneo no se pierda. Solo en escritorio — en móvil reenfocar
  /// abriría el teclado virtual sobre la grilla.
  final _searchFocus = FocusNode();

  final List<SaleCartItem> _cart = [];

  bool _isSubmitting = false;
  bool _showCart = false;
  String _receiptType = 'consumer_final';
  // Método "primario" — se usa para el draft. El detalle del pago (mixto) se
  // arma en la página 2 (_PaymentDialog) al completar la venta.
  String _paymentMethod = 'cash';
  String? _clientId;

  /// Vendedor elegido a mano. Null = el de "Vendedor por defecto" (ver
  /// [_effectiveSellerId]).
  String? _sellerId;

  /// Descontar el saldo a favor del cliente en esta venta. Se puede apagar
  /// para guardarlo o para venderle a crédito.
  bool _useCredit = true;

  /// Nivel de precio elegido A MANO para esta venta ('tier_1'..'tier_10', o
  /// 'retail' para el precio base). Null = seguir el nivel del cliente.
  ///
  /// Existe porque la mayoría de las ventas de mostrador van con "Cliente
  /// General": sin esto no había forma de cobrar precio mayorista sin cambiar
  /// el cliente o corregir cada precio a mano.
  String? _priceTierOverride;

  /// Id de la cuenta GUARDADA (venta `pending`) reabierta en este carrito. Si
  /// no es null, al completar/guardar el POS descarta esa pendiente para
  /// devolver su stock reservado y no duplicarla. Viaja en el draft.
  String? _reopenedHeldSaleId;

  /// Venta original cargada en modo devolución. Sin esto la devolución nunca
  /// se enlaza a la venta y el backend no puede ajustar el saldo del cliente
  /// a crédito ni inferir los IMEIs devueltos.
  String? _returnOriginalSaleId;
  String? _returnOriginalSaleNumber;
  String? _returnOriginalNcf;

  /// IMEIs que traía cada línea de la venta original cargada para devolver
  /// (product_id → IMEIs vendidos). Es el catálogo del selector: permite que
  /// el cajero desmarque un equipo y vuelva a marcarlo sin recargar la venta.
  final Map<String, List<String>> _returnOriginalImeis = {};

  int get _cartLines => _cart.length;

  // Los totales se suman en CENTAVOS ENTEROS, igual que el RPC suma numeric:
  // sumar doubles de dos decimales acumula error y el total que ve el cajero
  // es el mismo que se manda como pagos. Un centavo de diferencia contra el
  // backend rebota el pago dividido o descuadra la caja.
  double get _cartSubtotal => fromCents(
        _cart.fold<double>(0, (sum, item) => sum + item.lineSubtotalCents),
      );
  double get _cartTax => fromCents(
        _cart.fold<double>(0, (sum, item) => sum + item.lineTaxCents),
      );
  double get _cartTotal => fromCents(
        _cart.fold<double>(0, (sum, item) => sum + item.lineTotalCents),
      );

  /// Saldo a favor (notas de crédito) del cliente elegido. 0 sin cliente, en
  /// devolución o sin la migración 98. Lo suscribe [_buildCartPanel].
  double get _creditAvailable {
    final id = _clientId;
    if (id == null || ref.read(posModeProvider) == PosMode.returnMode) {
      return 0;
    }
    return ref.read(clientCreditBalanceProvider(id)).valueOrNull ?? 0;
  }

  /// Reparto de la venta con el saldo a favor (ver [CreditSplit]).
  CreditSplit get _creditSplit => CreditSplit.of(
        total: _cartTotal,
        available: _useCredit ? _creditAvailable : 0,
      );

  /// Lo que se descuenta del saldo a favor: hasta cubrir el total. Nota de
  /// 1,000 y compra de 800 → se usan 800 y le quedan 200.
  double get _creditApplied => _creditSplit.applied;

  /// Lo que el cliente paga con otros métodos después del saldo a favor.
  double get _amountDue => _creditSplit.due;

  @override
  void initState() {
    super.initState();
    // Restaurar el carrito en curso si el cajero venía armando una venta y
    // navegó a otra sección. Ver [saleDraftProvider].
    _hydrateFromDraft();
  }

  /// Carga el carrito + cabecera desde [saleDraftProvider]. Se usa en
  /// `initState` y cuando otra pantalla pide recargar el draft con el POS ya
  /// montado (ver [saleDraftReloadTickProvider]).
  void _hydrateFromDraft() {
    final draft = ref.read(saleDraftProvider);
    _cart
      ..clear()
      ..addAll(draft.items);
    _receiptType = draft.receiptType;
    // El método primario SIEMPRE arranca en Efectivo; solo es a crédito si el
    // cajero elige "Crédito" como método.
    _paymentMethod = 'cash';
    _clientId = draft.clientId;
    _notesController.text = draft.notes;
    _projectController.text = draft.invoiceDetails.project;
    _locationController.text = draft.invoiceDetails.location;
    _conceptController.text = draft.invoiceDetails.concept;
    _reopenedHeldSaleId = draft.heldSaleId;
    _returnOriginalSaleId = draft.returnOriginalSaleId;
    _returnOriginalSaleNumber = draft.returnOriginalSaleNumber;
    _returnOriginalNcf = draft.returnOriginalNcf;
    _sellerId = draft.sellerId;
  }

  @override
  void dispose() {
    _searchController.dispose();
    _notesController.dispose();
    _projectController.dispose();
    _locationController.dispose();
    _conceptController.dispose();
    _saleNumberController.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  /// Guarda un snapshot del carrito + cabecera en [saleDraftProvider]. Se
  /// llama tras cada cambio (no solo al salir) para que la venta en curso
  /// sobreviva la navegación a otra sección. Guardar en `dispose` no es
  /// confiable: escribir un provider mientras el widget se desmonta puede
  /// no propagarse.
  void _persistDraft() {
    final draft = SaleDraft(
      items: List<SaleCartItem>.from(_cart),
      receiptType: _receiptType,
      paymentMethod: _paymentMethod,
      clientId: _clientId,
      notes: _notesController.text,
      invoiceDetails: _invoiceDetails,
      heldSaleId: _reopenedHeldSaleId,
      returnOriginalSaleId: _returnOriginalSaleId,
      returnOriginalSaleNumber: _returnOriginalSaleNumber,
      returnOriginalNcf: _returnOriginalNcf,
      sellerId: _sellerId,
    );
    ref.read(saleDraftProvider.notifier).state = draft;
    // Persistir también a localStorage (web) para sobrevivir recargas.
    saveSaleDraftToStore(draft);
  }

  @override
  Widget build(BuildContext context) {
    // La pistola agrega al carrito aunque el foco no esté en el buscador.
    return PosScanListener(
      onScan: _onBackgroundScan,
      onTyped: _moveToSearch,
      child: _buildPos(context),
    );
  }

  Widget _buildPos(BuildContext context) {
    // Re-hidratar cuando otra pantalla escribió el draft con el POS ya
    // montado (p. ej. "Reabrir" una cuenta guardada desde el historial: el
    // POS vive debajo en el stack del shell y su initState no vuelve a
    // correr al regresar).
    ref.listen<int>(saleDraftReloadTickProvider, (previous, next) {
      if (previous != next) {
        setState(_hydrateFromDraft);
      }
    });

    final productsAsync = ref.watch(salesProductsProvider);
    final categoriesAsync = ref.watch(salesCategoriesProvider);
    final clientsAsync = ref.watch(salesClientsProvider);
    final selectedCategoryId = ref.watch(salesSelectedCategoryProvider);
    final posMode = ref.watch(posModeProvider);
    final isMobile = ResponsiveLayout.isMobile(context);
    final padding = adaptivePadding(context);

    if (isMobile && _showCart) {
      return Scaffold(
        appBar: AppBar(
          title: Text(
            posMode == PosMode.sale
                ? 'Carrito de Venta'
                : 'Carrito de Devolución',
          ),
          leading: IconButton(
            icon: const Icon(Icons.arrow_back),
            onPressed: () => setState(() => _showCart = false),
          ),
        ),
        body: _buildCartPanel(clientsAsync),
      );
    }

    // Encabezado: título + Caja debajo, y el toggle Venta/Devolución a la
    // derecha (en su lugar de siempre). Vive sobre la columna de productos.
    final header = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: const [
                  Text(
                    'Punto de Venta',
                    style: TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w900,
                      color: Color(0xFF1E293B),
                    ),
                  ),
                  SizedBox(height: 6),
                  _ActiveCashRegisterChip(),
                ],
              ),
            ),
            const SizedBox(width: AppTokens.s12),
            if (!isMobile)
              _PosModeToggle(mode: posMode, onChange: _changePosMode),
            if (isMobile && _cartLines > 0)
              Padding(
                padding: const EdgeInsets.only(left: 8),
                child: Badge(
                  label: Text('$_cartLines'),
                  child: IconButton(
                    icon: const Icon(Icons.shopping_cart_outlined),
                    onPressed: () => setState(() => _showCart = true),
                  ),
                ),
              ),
          ],
        ),
        if (isMobile) ...[
          const SizedBox(height: AppTokens.s8),
          _PosModeToggle(mode: posMode, onChange: _changePosMode),
        ],
        const SizedBox(height: AppTokens.s10),
        const NcfStockBanner(),
        if (posMode == PosMode.returnMode)
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              // Las devoluciones ahora viven dentro del historial de ventas
              // (filtro "Devoluciones"), no en una pantalla aparte.
              onPressed: () => context.go('/ventas/historial'),
              icon: const Icon(Icons.history_rounded, size: 18),
              label: const Text('Historial'),
            ),
          ),
        const SizedBox(height: AppTokens.s12),
      ],
    );

    // Columna izquierda: header + buscador + grilla de productos.
    final leftColumn = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        header,
        _buildSearchBar(categoriesAsync, selectedCategoryId),
        const SizedBox(height: AppTokens.s12),
        Expanded(child: _buildProductGrid(productsAsync)),
      ],
    );

    return Padding(
      padding: padding,
      child: isMobile
          ? leftColumn
          // Desktop: el carrito sube hasta arriba (toda la altura) al lado de
          // los productos.
          : Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(flex: 5, child: leftColumn),
                const SizedBox(width: AppTokens.s24),
                Expanded(flex: 3, child: _buildCartPanel(clientsAsync)),
              ],
            ),
    );
  }

  Widget _buildSearchBar(
    AsyncValue<List<SalesCategory>> categoriesAsync,
    String? selectedCategoryId,
  ) {
    return Row(
      children: [
        Expanded(
          child: Container(
            height: 48,
            padding: const EdgeInsets.symmetric(horizontal: AppTokens.s16),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(AppTokens.radius),
              border: Border.all(color: const Color(0xFFE2E8F0)),
            ),
            child: Row(
              children: [
                const Icon(
                  Icons.search_rounded,
                  color: Color(0xFF94A3B8),
                  size: 20,
                ),
                const SizedBox(width: AppTokens.s12),
                Expanded(
                  child: TextField(
                    controller: _searchController,
                    focusNode: _searchFocus,
                    onChanged: (v) =>
                        ref.read(salesSearchProvider.notifier).state = v,
                    // La pistola de código de barras "escribe" el código y
                    // manda Enter → lo agregamos directo al carrito.
                    onSubmitted: _onScanSubmitted,
                    textInputAction: TextInputAction.search,
                    decoration: const InputDecoration(
                      hintText: 'Buscar o escanear producto o IMEI...',
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                      isDense: true,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(width: AppTokens.s10),
        categoriesAsync.when(
          data: (categories) => Container(
            height: 48,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: const Color(0xFFE2E8F0)),
            ),
            child: DropdownButtonHideUnderline(
              child: DropdownButton<String?>(
                value: selectedCategoryId,
                hint: const Text('Categoría', style: TextStyle(fontSize: 13)),
                items: [
                  const DropdownMenuItem(value: null, child: Text('Todas')),
                  ...categories.map(
                    (c) => DropdownMenuItem(value: c.id, child: Text(c.name)),
                  ),
                ],
                onChanged: (v) =>
                    ref.read(salesSelectedCategoryProvider.notifier).state = v,
              ),
            ),
          ),
          loading: () => const SizedBox(
            width: 48,
            height: 48,
            child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
          ),
          error: (_, _) => const SizedBox.shrink(),
        ),
        const SizedBox(width: AppTokens.s10),
        // Alta de producto sin salir de la venta (igual que el "+" de
        // cliente): abre el MISMO formulario completo de Inventario.
        Tooltip(
          message: 'Nuevo producto',
          child: InkWell(
            onTap: _onCreateProductInline,
            borderRadius: BorderRadius.circular(8),
            child: Container(
              height: 48,
              width: 48,
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: const Color(0xFFE2E8F0)),
              ),
              child: const Icon(
                Icons.add_box_outlined,
                color: AppTokens.primary,
                size: 22,
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildProductGrid(AsyncValue<List<SalesProduct>> productsAsync) {
    return productsAsync.when(
      data: (_) {
        // El filtrado vive en salesFilteredProductsProvider — memoizado
        // por (productsAsync × search × categoryId). Evita recalcular en
        // cada keystroke / rebuild.
        final filtered = ref.watch(salesFilteredProductsProvider);
        if (filtered.isEmpty) {
          return const Center(child: Text('No hay productos.'));
        }

        return LayoutBuilder(
          builder: (context, constraints) {
            final columns = (constraints.maxWidth / 150).floor().clamp(2, 8);
            // mainAxisExtent fijo (vs childAspectRatio) permite a Flutter
            // saltar a cualquier fila sin medir las anteriores — mucho
            // más rápido en grids con muchos productos.
            final tileSize =
                ((constraints.maxWidth - (columns - 1) * 12) / columns).clamp(
                  110.0,
                  220.0,
                );
            return GridView.builder(
              padding: const EdgeInsets.only(bottom: 20),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: columns,
                mainAxisSpacing: 12,
                crossAxisSpacing: 12,
                mainAxisExtent: tileSize,
              ),
              itemCount: filtered.length,
              itemBuilder: (context, index) => _ProductCard(
                key: ValueKey(filtered[index].id),
                product: filtered[index],
                onTap: () => _addProductToCart(filtered[index]),
              ),
            );
          },
        );
      },
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (e, _) => Center(child: Text('Error: $e')),
    );
  }

  Widget _buildCartPanel(AsyncValue<List<SalesClient>> clientsAsync) {
    final isReturnMode = ref.watch(posModeProvider) == PosMode.returnMode;
    final settings = ref.watch(appSettingsProvider).valueOrNull;
    final picksSeller = settings?.empPickSellerDuringSale ?? false;
    // Suscribe el saldo a favor del cliente elegido; los getters lo leen.
    final clientId = _clientId;
    final creditAvailable = clientId == null || isReturnMode
        ? 0.0
        : ref.watch(clientCreditBalanceProvider(clientId)).valueOrNull ?? 0.0;
    return Card(
      elevation: 0,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: Color(0xFFE2E8F0)),
      ),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(AppTokens.s16),
            child: Column(
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      'Carrito ($_cartLines)',
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 16,
                      ),
                    ),
                    // Elegir el nivel a mano es un permiso: sin él, el cajero
                    // vende al precio base o al nivel asignado al cliente.
                    if (ref.watch(canChooseSalePriceTierProvider))
                      _PriceTierSelector(
                        tiers: _namedPriceTiers(),
                        selected: _priceTierOverride,
                        clientTierLabel: _clientTierLabel(),
                        onChanged: _onPriceTierChanged,
                      ),
                    // En devolución no se elige comprobante: lo decide la
                    // venta original (B04 si tenía NCF de papel).
                    if (isReturnMode)
                      _ReturnReceiptLabel(
                        originalNcf: _returnOriginalNcf,
                        hasOriginalSale: _returnOriginalSaleId != null,
                      )
                    else
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      height: 32,
                      decoration: BoxDecoration(
                        color: const Color(0xFFF1F5F9),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: DropdownButtonHideUnderline(
                        child: DropdownButton<String>(
                          value: _receiptType,
                          icon: const Icon(
                            Icons.keyboard_arrow_down_rounded,
                            size: 18,
                          ),
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: Color(0xFF475569),
                          ),
                          items: _receiptTypeItems(),
                          onChanged: (v) {
                            setState(() => _receiptType = v!);
                            _persistDraft();
                          },
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                clientsAsync.when(
                  data: (clients) => Row(
                    children: [
                      Expanded(
                        child: _ClientSearchField(
                          currentId: _clientId,
                          clients: clients,
                          onChanged: _onClientChanged,
                        ),
                      ),
                      const SizedBox(width: 6),
                      IconButton(
                        tooltip: 'Nuevo cliente',
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(
                          Icons.person_add_alt_1,
                          color: AppTokens.primary,
                        ),
                        onPressed: _onCreateClientInline,
                      ),
                    ],
                  ),
                  loading: () => const LinearProgressIndicator(),
                  error: (_, _) => const Text('Error al cargar clientes'),
                ),
                if (!isReturnMode && picksSeller) ...[
                  const SizedBox(height: 8),
                  ref.watch(branchSellersProvider).when(
                        data: (sellers) => SellerPicker(
                          sellers: sellers,
                          selectedId: _effectiveSellerId(),
                          isRequired: settings?.empSellerRequired ?? false,
                          onChanged: (id) {
                            setState(() => _sellerId = id);
                            _persistDraft();
                          },
                        ),
                        loading: () => const LinearProgressIndicator(),
                        error: (_, _) =>
                            const Text('Error al cargar los vendedores'),
                      ),
                ],
                if (creditAvailable > 0) ...[
                  const SizedBox(height: 8),
                  _CreditBalanceBar(
                    available: creditAvailable,
                    useCredit: _useCredit,
                    onChanged: (v) => setState(() => _useCredit = v),
                  ),
                ],
                if (isReturnMode) ...[
                  const SizedBox(height: 12),
                  _SaleNumberSearch(
                    controller: _saleNumberController,
                    isLoading: _isSubmitting,
                    onSearch: _loadSaleIntoReturn,
                  ),
                ],
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: _cart.isEmpty
                ? const Center(
                    child: Text(
                      'Carrito vacío',
                      style: TextStyle(color: Color(0xFF94A3B8)),
                    ),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.all(AppTokens.s12),
                    itemCount: _cart.length,
                    itemBuilder: (context, i) => _CartLineTile(
                      key: ValueKey(_cart[i].product.id),
                      item: _cart[i],
                      onRemove: () => _removeItem(i),
                      onPriceChanged: (value) => _setUnitPrice(i, value),
                      onQuantityChanged: (value) => _setQty(i, value),
                      onDiscountChanged: (value) => _setDiscountPct(i, value),
                      onPickImeis: () => _editLineImeis(i),
                      onImeiRemoved: (imei) => _removeImeiFromLine(i, imei),
                    ),
                  ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AppTokens.s16,
              vertical: 8,
            ),
            child: TextField(
              controller: _notesController,
              onChanged: (_) => _persistDraft(),
              decoration: InputDecoration(
                hintText: 'Notas de venta...',
                hintStyle: const TextStyle(fontSize: 12),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                filled: true,
                fillColor: const Color(0xFFF8FAFC),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
          ),
          if (ref.watch(appSettingsProvider).valueOrNull?.invoiceA4Classic ??
              false)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppTokens.s16),
              child: SaleInvoiceDetailsPanel(
                // La key lo rearma al vaciar o reabrir una cuenta, para que
                // se abra solo cuando trae datos.
                key: ValueKey(_reopenedHeldSaleId ?? 'nueva-${_cart.isEmpty}'),
                project: _projectController,
                location: _locationController,
                concept: _conceptController,
                onChanged: _persistDraft,
              ),
            ),
          Container(
            padding: const EdgeInsets.symmetric(
              horizontal: AppTokens.s16,
              vertical: AppTokens.s12,
            ),
            decoration: const BoxDecoration(
              color: Colors.white,
              border: Border(top: BorderSide(color: Color(0xFFE2E8F0))),
            ),
            child: Column(
              children: [
                _totalLine('Subtotal', money(_cartSubtotal)),
                const SizedBox(height: 2),
                _totalLine('ITBIS (18%)', money(_cartTax)),
                const SizedBox(height: 8),
                Builder(
                  builder: (context) {
                    final isReturn =
                        ref.watch(posModeProvider) == PosMode.returnMode;
                    final credit = isReturn ? 0.0 : _creditApplied;
                    // Con saldo a favor el número que importa es "Total a
                    // pagar": el total de la venta queda en negro.
                    final totalColor = isReturn
                        ? const Color(0xFFEF4444)
                        : credit > 0
                            ? const Color(0xFF1E293B)
                            : const Color(0xFF2563EB);
                    final totalLabel = isReturn
                        ? '- ${money(_cartTotal)}'
                        : money(_cartTotal);
                    final totalRow = Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text(
                          'Total',
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w800,
                            color: Color(0xFF1E293B),
                          ),
                        ),
                        Text(
                          totalLabel,
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w900,
                            color: totalColor,
                          ),
                        ),
                      ],
                    );
                    if (credit <= 0) return totalRow;
                    final remaining = _creditSplit.remaining;
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        totalRow,
                        const SizedBox(height: 4),
                        _totalLine(
                          'Saldo a favor aplicado',
                          '- ${money(credit)}',
                          valueColor: AppTokens.success,
                        ),
                        const SizedBox(height: 6),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            const Text(
                              'Total a pagar',
                              style: TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.w800,
                                color: Color(0xFF1E293B),
                              ),
                            ),
                            Text(
                              money(_amountDue),
                              style: const TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.w900,
                                color: Color(0xFF2563EB),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Le quedan ${money(remaining)} a favor',
                          textAlign: TextAlign.right,
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: AppTokens.success,
                          ),
                        ),
                      ],
                    );
                  },
                ),
                const SizedBox(height: 14),
                Builder(
                  builder: (context) {
                    final isReturn =
                        ref.watch(posModeProvider) == PosMode.returnMode;
                    final enabled = !_isSubmitting && _cart.isNotEmpty;
                    // Página 1: solo la venta. El botón muestra el total y, al
                    // tocarlo (en venta), abre la página 2 de cobro.
                    return Row(
                      children: [
                        Expanded(
                          child: SizedBox(
                            height: 50,
                            child: FilledButton.icon(
                              style: FilledButton.styleFrom(
                                backgroundColor: !enabled
                                    ? const Color(0xFF94A3B8)
                                    : (isReturn
                                          ? const Color(0xFFEF4444)
                                          : const Color(0xFF22C55E)),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(8),
                                ),
                              ),
                              onPressed: !enabled
                                  ? null
                                  : () => isReturn
                                        ? _processReturn()
                                        : _onCompletePressed(),
                              icon: _isSubmitting
                                  ? const SizedBox(
                                      width: 18,
                                      height: 18,
                                      child: CircularProgressIndicator(
                                        color: Colors.white,
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : Icon(
                                      isReturn
                                          ? Icons.assignment_return_outlined
                                          : Icons.check_circle_outline,
                                      size: 18,
                                    ),
                              label: Text(
                                isReturn
                                    ? 'PROCESAR DEVOLUCIÓN'
                                    : 'COMPLETAR VENTA · ${money(_amountDue)}',
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ),
                        ),
                        // Guardar la cuenta como pendiente (cuenta abierta): la
                        // manda al historial en gris y libera el POS para el
                        // siguiente cliente. Solo en modo venta.
                        if (!isReturn) ...[
                          const SizedBox(width: 8),
                          SizedBox(
                            height: 50,
                            child: FilledButton.icon(
                              style: FilledButton.styleFrom(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                ),
                                backgroundColor: AppTokens.primary,
                                foregroundColor: AppTokens.primaryForeground,
                                // Mismo gris deshabilitado que COMPLETAR VENTA.
                                disabledBackgroundColor: const Color(
                                  0xFF94A3B8,
                                ),
                                disabledForegroundColor: Colors.white,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(8),
                                ),
                              ),
                              onPressed: !enabled ? null : _holdSale,
                              icon: const Icon(Icons.save_outlined, size: 18),
                              label: const Text(
                                'Guardar',
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ),
                        ],
                        const SizedBox(width: 8),
                        SizedBox(
                          height: 50,
                          child: OutlinedButton(
                            style: OutlinedButton.styleFrom(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                              ),
                              foregroundColor: const Color(0xFFEF4444),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(8),
                                side: const BorderSide(
                                  color: Color(0xFFFECACA),
                                ),
                              ),
                            ),
                            onPressed: _isSubmitting ? null : _clearCart,
                            child: const Text(
                              'Cancelar',
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _totalLine(String label, String value, {Color? valueColor}) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(
          label,
          style: const TextStyle(
            color: Color(0xFF64748B),
            fontSize: 13,
            fontWeight: FontWeight.w500,
          ),
        ),
        Text(
          value,
          style: TextStyle(
            color: valueColor ?? const Color(0xFF1E293B),
            fontSize: 13,
            fontWeight: FontWeight.w700,
          ),
        ),
      ],
    );
  }

  /// Tier de precio del cliente actualmente seleccionado. Null si no hay
  /// cliente o si la lista de clientes aún no se cargó.
  String? _currentClientTier() {
    if (_clientId == null) return null;
    return ref.read(salesClientsByIdProvider)[_clientId!]?.priceTier;
  }

  /// Nivel de precio que rige el carrito: manda el elegido a mano y, si no hay
  /// ninguno, el del cliente. Es lo que hace que el selector funcione igual
  /// con "Cliente General" que con un mayorista registrado.
  String? _effectiveTier() => _priceTierOverride ?? _currentClientTier();

  /// Niveles con nombre configurado en `app_settings.sale_price_types`,
  /// como pares (tier_N, etiqueta). Los slots sin nombre no se ofrecen.
  List<MapEntry<String, String>> _namedPriceTiers() {
    final types =
        ref.watch(appSettingsProvider).valueOrNull?.salePriceTypes ?? const [];
    final entries = <MapEntry<String, String>>[];
    for (var i = 0; i < types.length && i < 10; i++) {
      final label = types[i].toString().trim();
      if (label.isEmpty) continue;
      entries.add(MapEntry('tier_${i + 1}', label));
    }
    return entries;
  }

  /// Etiqueta del nivel que trae el cliente seleccionado, para que la opción
  /// "por defecto" diga a qué precio va a cobrar realmente.
  String? _clientTierLabel() {
    final tier = _currentClientTier();
    if (tier == null || tier.isEmpty || tier == 'retail') return null;
    for (final entry in _namedPriceTiers()) {
      if (entry.key == tier) return entry.value;
    }
    return null;
  }

  /// Cambia el nivel de precio de la venta y reprecia todo el carrito.
  void _onPriceTierChanged(String? tier) {
    setState(() {
      _priceTierOverride = tier;
      final effective = tier ?? _currentClientTier();
      for (var i = 0; i < _cart.length; i++) {
        final item = _cart[i];
        _cart[i] = SaleCartItem(
          product: item.product,
          quantity: item.quantity,
          unitPrice: item.product.priceFor(effective),
          discountPct: item.discountPct,
          imeis: item.imeis,
        );
      }
    });
    _persistDraft();
  }

  /// Si el setting global "No permitir venta sin stock" está apagado, el
  /// cliente NO bloquea ventas por falta de stock — deja que el RPC lo
  /// valide (o lo permita). Si está prendido, refuerza la validación en UI
  /// para evitar viajes innecesarios al servidor.
  bool get _stockEnforced =>
      ref.read(appSettingsProvider).valueOrNull?.invDisallowNoStock ?? false;

  /// app_settings.inv_disallow_below_cost — si está prendido, no se permite
  /// vender ningún producto por debajo de su costo. Lo decide el dueño con el
  /// toggle de Ajustes › Inventario.
  bool get _belowCostEnforced =>
      ref.read(appSettingsProvider).valueOrNull?.invDisallowBelowCost ?? false;

  /// Sin el permiso `sales.below_min_price`, ninguna línea puede quedar (ya
  /// descontada) por debajo del precio mínimo del producto.
  bool get _minPriceEnforced => !ref.read(canSellBelowMinPriceProvider);

  /// Precio neto unitario (con descuento) por debajo del mínimo del producto.
  bool _isBelowMinimum(SalesProduct product, double unitPrice, double pct) {
    final net = unitPrice * (1 - pct / 100);
    return net < product.minimumPrice - 0.005;
  }

  void _showBelowMinimum(SalesProduct product) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        backgroundColor: Colors.red,
        content: Text(
          'No puedes vender ${product.name} por debajo de '
          '${money(product.minimumPrice)} (su precio más bajo). '
          'Pide el permiso a un supervisor.',
        ),
      ),
    );
  }

  bool get _imeiModeEnabled =>
      ref.read(appSettingsProvider).valueOrNull?.invImeiMode ?? false;

  void _addProductToCart(SalesProduct product) {
    // Modo IMEI: si el producto maneja IMEIs y el toggle está activo, hay que
    // elegir cuáles equipos salen (cada IMEI = 1 unidad).
    if (_imeiModeEnabled && product.hasImeis) {
      _pickImeisAndAdd(product);
      return;
    }
    final index = _cart.indexWhere((item) => item.product.id == product.id);
    // Si la línea ya lleva IMEIs, subir la cantidad a ciegas dejaría unidades
    // sin equipo asignado: se elige por el selector.
    if (index != -1 && _cart[index].imeis.isNotEmpty) {
      _editLineImeis(index);
      return;
    }
    // Los servicios no controlan existencias: se venden sin tope de stock.
    if (_stockEnforced &&
        product.tracksStock &&
        index != -1 &&
        _cart[index].quantity + 1 > product.stock) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Sin stock suficiente')));
      return;
    }
    final price = product.priceFor(_effectiveTier());
    setState(() {
      if (index == -1) {
        _cart.add(
          SaleCartItem(product: product, quantity: 1, unitPrice: price),
        );
      } else {
        final current = _cart[index];
        _cart[index] = SaleCartItem(
          product: current.product,
          quantity: current.quantity + 1,
          unitPrice: current.unitPrice,
          discountPct: current.discountPct,
          imeis: current.imeis,
        );
      }
    });
    _persistDraft();
    _refocusScanner();
  }

  void _clearSearch() {
    _searchController.clear();
    ref.read(salesSearchProvider.notifier).state = '';
    _refocusScanner();
  }

  /// Devuelve el foco al buscador para que el siguiente escaneo de la pistola
  /// caiga ahí. Solo en escritorio: en móvil abriría el teclado virtual.
  void _refocusScanner() {
    if (!mounted || ResponsiveLayout.isMobile(context)) return;
    _searchFocus.requestFocus();
  }

  /// Normaliza un código escaneado: la pistola suele meter espacios o guiones
  /// que no están en la base (IMEI "35 1234-56", código con guiones, etc.).
  static String _normalizeCode(String raw) =>
      raw.replaceAll(RegExp(r'[\s\-]'), '').toUpperCase();

  /// La pistola escaneó un código (o el cajero presionó Enter). Si coincide con
  /// un IMEI → agrega ese equipo directo. Si coincide con código de barras/SKU
  /// → agrega el producto. Si no, deja el texto como filtro de búsqueda.
  /// Devuelve true si el código encontró producto.
  bool _onScanSubmitted(String raw) {
    final code = raw.trim();
    if (code.isEmpty) return false;
    final normalized = _normalizeCode(code);
    if (normalized.isEmpty) return false;
    final products = ref.read(salesProductsProvider).valueOrNull ?? const [];

    // 1) ¿Es un IMEI? → agrega ese equipo directo (sin diálogo).
    for (final p in products) {
      for (final imei in p.imeis) {
        if (_normalizeCode(imei) != normalized) continue;
        if (_selectedImeisFor(p.id).contains(imei)) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Ese IMEI ya está en el carrito.')),
          );
        } else {
          _addImeiToCart(p, [imei]);
        }
        _clearSearch();
        return true;
      }
    }

    // 2) ¿Código de barras o SKU exacto? → agrega el producto.
    for (final p in products) {
      final barcode = p.barcode;
      final sku = p.sku;
      if ((barcode != null && _normalizeCode(barcode) == normalized) ||
          (sku != null && _normalizeCode(sku) == normalized)) {
        _addProductToCart(p);
        _clearSearch();
        return true;
      }
    }
    // 3) Sin coincidencia exacta: se queda como filtro de búsqueda normal.
    _refocusScanner();
    return false;
  }

  /// Código que llegó de la pistola con el foco fuera del buscador (ver
  /// [PosScanListener]). Mismo trato que escanear en el buscador; sin
  /// coincidencia, el código queda ahí como filtro.
  void _onBackgroundScan(String code) {
    if (!_onScanSubmitted(code)) _moveToSearch(code);
  }

  /// Deja [text] en el buscador como filtro (y le da el foco en escritorio).
  void _moveToSearch(String text) {
    if (!mounted) return;
    final value = text.trim();
    _searchController.value = TextEditingValue(
      text: value,
      selection: TextSelection.collapsed(offset: value.length),
    );
    ref.read(salesSearchProvider.notifier).state = value;
    _refocusScanner();
  }

  /// IMEIs que ya están en el carrito para este producto.
  Set<String> _selectedImeisFor(String productId) {
    for (final it in _cart) {
      if (it.product.id == productId) return it.imeis.toSet();
    }
    return const {};
  }

  /// Abre el selector de IMEIs (los que aún no están en el carrito) y agrega
  /// los elegidos. Cada IMEI suma 1 a la cantidad de la línea.
  Future<void> _pickImeisAndAdd(SalesProduct product) async {
    final already = _selectedImeisFor(product.id);
    final available = product.imeis
        .where((i) => !already.contains(i))
        .toList(growable: false);
    if (available.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Todos los IMEIs de este producto ya están en el carrito.',
          ),
        ),
      );
      return;
    }
    final selected = await showDialog<List<String>>(
      context: context,
      builder: (_) =>
          _ImeiPickerDialog(productName: product.name, imeis: available),
    );
    if (selected == null || selected.isEmpty || !mounted) return;
    _addImeiToCart(product, selected);
  }

  /// Agrega (o mezcla) una línea de producto con IMEIs seleccionados.
  void _addImeiToCart(SalesProduct product, List<String> imeis) {
    final price = product.priceFor(_effectiveTier());
    setState(() {
      final index = _cart.indexWhere((it) => it.product.id == product.id);
      if (index == -1) {
        _cart.add(
          SaleCartItem(
            product: product,
            quantity: imeis.length.toDouble(),
            unitPrice: price,
            imeis: List<String>.from(imeis),
          ),
        );
      } else {
        final cur = _cart[index];
        final merged = [...cur.imeis, ...imeis];
        _cart[index] = SaleCartItem(
          product: cur.product,
          quantity: merged.length.toDouble(),
          unitPrice: cur.unitPrice,
          discountPct: cur.discountPct,
          imeis: merged,
        );
      }
    });
    _persistDraft();
    _refocusScanner();
  }

  /// Modo devolución activo.
  bool get _isReturnMode => ref.read(posModeProvider) == PosMode.returnMode;

  /// Catálogo de IMEIs que puede tener la línea `index`:
  /// - devolución → los que traía la venta original (o los que quedan en la
  ///   línea si el draft se rehidrató sin ese dato);
  /// - venta → los que el producto tiene disponibles, más los ya elegidos.
  List<String> _imeiCatalogFor(int index) {
    final item = _cart[index];
    final result = <String>[];
    final source = _isReturnMode
        ? (_returnOriginalImeis[item.product.id] ?? item.imeis)
        : [...item.imeis, ...item.product.imeis];
    for (final imei in source) {
      if (!result.contains(imei)) result.add(imei);
    }
    for (final imei in item.imeis) {
      if (!result.contains(imei)) result.add(imei);
    }
    return result;
  }

  /// Reemplaza los IMEIs de una línea y ata la cantidad a ellos
  /// (invariante de [SaleCartItem]: quantity == imeis.length).
  void _applyLineImeis(int index, List<String> imeis) {
    if (imeis.isEmpty) {
      _removeItem(index);
      return;
    }
    final item = _cart[index];
    setState(
      () => _cart[index] = SaleCartItem(
        product: item.product,
        quantity: imeis.length.toDouble(),
        unitPrice: item.unitPrice,
        discountPct: item.discountPct,
        imeis: List<String>.from(imeis),
      ),
    );
    _persistDraft();
  }

  /// Abre el selector para decidir CUÁLES equipos lleva la línea. En modo
  /// devolución es la única forma de bajar la cantidad: hay que decir qué
  /// celular físico entró de vuelta, si no se reintegrarían al inventario
  /// equipos que siguen en manos del comprador.
  Future<void> _editLineImeis(int index) async {
    if (index < 0 || index >= _cart.length) return;
    final item = _cart[index];
    final catalog = _imeiCatalogFor(index);
    if (catalog.isEmpty) return;
    final isReturn = _isReturnMode;
    final selected = await showDialog<List<String>>(
      context: context,
      builder: (_) => _ImeiPickerDialog(
        productName: item.product.name,
        imeis: catalog,
        initialSelected: item.imeis,
        prompt: isReturn
            ? 'Marca los equipos que el cliente devuelve:'
            : 'Selecciona los equipos que salen a la venta:',
      ),
    );
    if (selected == null || !mounted) return;
    _applyLineImeis(index, selected);
  }

  /// Quita un IMEI puntual de la línea (chip pulsable del carrito).
  void _removeImeiFromLine(int index, String imei) {
    if (index < 0 || index >= _cart.length) return;
    final remaining = _cart[index]
        .imeis
        .where((e) => e != imei)
        .toList(growable: false);
    _applyLineImeis(index, remaining);
  }

  /// Setea la cantidad a un valor específico (desde el input del cart line).
  /// Si es <= 0 elimina el item.
  void _setQty(int index, double value) {
    if (value <= 0) {
      _removeItem(index);
      return;
    }
    final item = _cart[index];
    // Línea serializada: la cantidad no se edita a mano, la mandan los IMEIs.
    // Subirla inventaría unidades sin equipo y bajarla dejando la lista
    // intacta devolvería al inventario celulares que el cliente no entregó.
    if (item.imeis.isNotEmpty) {
      final target = value.round();
      if (target == item.imeis.length) return;
      if (target < item.imeis.length) {
        // Recorte consistente: nos quedamos con los primeros N IMEIs.
        _applyLineImeis(index, item.imeis.take(target).toList());
      }
      // Subirla no tiene recorte posible: el cajero debe elegir qué equipos
      // entran desde el selector.
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Esta línea lleva IMEIs: elige los equipos en el selector de IMEI.',
          ),
        ),
      );
      return;
    }
    if (_stockEnforced &&
        item.product.tracksStock &&
        value > item.product.stock) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Sin stock suficiente')));
      return;
    }
    setState(
      () => _cart[index] = SaleCartItem(
        product: item.product,
        quantity: value,
        unitPrice: item.unitPrice,
        discountPct: item.discountPct,
        imeis: item.imeis,
      ),
    );
    _persistDraft();
  }

  /// Setea el precio unitario de una línea (override manual).
  void _setUnitPrice(int index, double value) {
    if (value < 0) return;
    final item = _cart[index];
    if (_minPriceEnforced &&
        _isBelowMinimum(item.product, value, item.discountPct)) {
      _showBelowMinimum(item.product);
      return;
    }
    if (_belowCostEnforced && value < item.product.cost) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Precio por debajo del costo (${money(item.product.cost)}).',
          ),
        ),
      );
    }
    setState(
      () => _cart[index] = SaleCartItem(
        product: item.product,
        quantity: item.quantity,
        unitPrice: value,
        discountPct: item.discountPct,
        imeis: item.imeis,
      ),
    );
    _persistDraft();
  }

  /// Setea el descuento porcentual de una línea (0-100).
  void _setDiscountPct(int index, double value) {
    final clamped = value.clamp(0, 100).toDouble();
    final item = _cart[index];
    if (_minPriceEnforced &&
        _isBelowMinimum(item.product, item.unitPrice, clamped)) {
      _showBelowMinimum(item.product);
      return;
    }
    setState(
      () => _cart[index] = SaleCartItem(
        product: item.product,
        quantity: item.quantity,
        unitPrice: item.unitPrice,
        discountPct: clamped,
        imeis: item.imeis,
      ),
    );
    _persistDraft();
  }

  /// Cuando cambia el cliente, re-precia las líneas del carrito según el
  /// nuevo tier. Si el nuevo cliente es null o "retail", vuelve al precio
  /// base de cada producto.
  ///
  /// Un nivel elegido a mano en el selector le gana al del cliente: si el
  /// cajero puso "mayorista", cambiar de cliente no debe devolver los precios.
  void _onClientChanged(String? newId) {
    setState(() {
      _clientId = newId;
      if (_cart.isEmpty) return;
      final tier = _priceTierOverride ??
          (newId == null
              ? null
              : ref.read(salesClientsByIdProvider)[newId]?.priceTier);
      for (var i = 0; i < _cart.length; i++) {
        final item = _cart[i];
        _cart[i] = SaleCartItem(
          product: item.product,
          quantity: item.quantity,
          unitPrice: item.product.priceFor(tier),
          discountPct: item.discountPct,
          imeis: item.imeis,
        );
      }
    });
    _persistDraft();
  }

  /// Crea un cliente sin salir de la venta y lo selecciona. Usa el MISMO
  /// formulario completo de la pantalla Clientes (incluye búsqueda DGII,
  /// dirección, tier de precio, límite de crédito, etc.).
  Future<void> _onCreateClientInline() async {
    final input = await ClientFormDialog.show(context);
    if (input == null || !mounted) return;

    // Aviso de posible duplicado (mismo documento o mismo nombre). No bloquea:
    // el cajero decide si usa el existente o crea uno nuevo igual.
    List<ClientEntity> existing;
    try {
      existing = await ref.read(clientsListProvider.future);
    } catch (_) {
      existing = const <ClientEntity>[];
    }
    if (!mounted) return;
    final duplicate = findDuplicateClient(existing, input);
    if (duplicate != null) {
      final choice = await _askDuplicateClientAction(duplicate);
      if (choice == null || !mounted) return;
      if (choice == _DuplicateClientChoice.useExisting) {
        // Ya existe: lo seleccionamos y re-preciamos el carrito con su tier.
        ref.invalidate(salesClientsProvider);
        try {
          await ref.read(salesClientsProvider.future);
        } catch (_) {
          // Si la recarga falla, igual seleccionamos: el tier cae al precio base.
        }
        if (!mounted) return;
        _onClientChanged(duplicate.id);
        return;
      }
    }

    try {
      final id = await ref.read(clientsRepositoryProvider).saveClient(input);
      ref.invalidate(clientsListProvider);
      ref.invalidate(salesClientsProvider);
      // El re-precio del carrito lee `salesClientsByIdProvider`: hay que
      // esperar a que la lista se recargue ANTES de seleccionar, si no el
      // tier del cliente recién creado no se aplica.
      await ref.read(salesClientsProvider.future);
      if (!mounted) return;
      _onClientChanged(id);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Cliente creado y seleccionado.')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('No se pudo crear el cliente: $e')),
      );
    }
  }

  /// Crea un producto sin salir de la venta y lo mete al carrito. Usa el
  /// MISMO formulario completo de Inventario (costo, margen, ITBIS, imagen,
  /// precios por nivel, IMEI…), igual que el alta rápida de cliente.
  Future<void> _onCreateProductInline() async {
    List<InventoryCategory> categories;
    try {
      categories = await ref.read(inventoryCategoriesProvider.future);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(loadErrorMessage('No se pudieron cargar las categorías', e))),
      );
      return;
    }
    if (!mounted) return;

    final input = await showDialog<InventoryProductInput>(
      context: context,
      builder: (_) => ProductFormDialog(categories: categories),
    );
    if (input == null || !mounted) return;

    try {
      final id = await ref.read(inventoryRepositoryProvider).saveProduct(input);
      ref.invalidate(inventoryProductsProvider);
      ref.invalidate(salesProductsProvider);
      // Hay que esperar la recarga: el carrito trabaja con el SalesProduct de
      // la lista, no con el input del formulario.
      final products = await ref.read(salesProductsProvider.future);
      if (!mounted) return;
      final created = products.where((p) => p.id == id).firstOrNull;
      if (created != null) {
        _addProductToCart(created);
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            created == null
                ? 'Producto creado.'
                : 'Producto creado y agregado a la venta.',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('No se pudo crear el producto: $e')),
      );
    }
  }

  /// Pregunta qué hacer ante un cliente que parece duplicado. Devuelve null si
  /// el cajero cancela.
  Future<_DuplicateClientChoice?> _askDuplicateClientAction(
    ClientEntity duplicate,
  ) {
    final doc = duplicate.documentNumber?.trim();
    return showDialog<_DuplicateClientChoice>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Posible cliente duplicado'),
        content: Text(
          'Ya existe el cliente "${duplicate.fullName}"'
          '${doc != null && doc.isNotEmpty ? ' (Doc. $doc)' : ''}.\n\n'
          '¿Quieres usar el que ya existe o crear uno nuevo de todas formas?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancelar'),
          ),
          TextButton(
            onPressed: () =>
                Navigator.pop(ctx, _DuplicateClientChoice.createAnyway),
            child: const Text('Crear de todas formas'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.pop(ctx, _DuplicateClientChoice.useExisting),
            child: const Text('Usar el existente'),
          ),
        ],
      ),
    );
  }

  void _removeItem(int index) {
    setState(() => _cart.removeAt(index));
    _persistDraft();
  }

  void _clearCart() {
    setState(() {
      _cart.clear();
      _notesController.clear();
      _projectController.clear();
      _locationController.clear();
      _conceptController.clear();
      _clientId = null;
      _useCredit = true;
      _paymentMethod = 'cash';
      _priceTierOverride = null;
      _reopenedHeldSaleId = null;
      _returnOriginalSaleId = null;
      _returnOriginalSaleNumber = null;
      _returnOriginalNcf = null;
      _returnOriginalImeis.clear();
      _sellerId = null;
      _saleNumberController.clear();
      _searchController.clear();
      ref.read(salesSearchProvider.notifier).state = '';
    });
    _persistDraft();
  }

  /// Vendedor de la venta en curso: el elegido a mano o, si no se tocó, el
  /// de "Vendedor por defecto". Null si el negocio no elige vendedores
  /// (`emp_pick_seller_during_sale` apagado): la venta queda del cajero.
  String? _effectiveSellerId() {
    final settings = ref.read(appSettingsProvider).valueOrNull;
    if (settings == null || !settings.empPickSellerDuringSale) return null;
    if (_sellerId != null) return _sellerId;
    return defaultSellerId(
      mode: settings.empDefaultSeller,
      sellers: ref.read(branchSellersProvider).valueOrNull ?? const [],
      currentUserId: ref.read(supabaseClientProvider).auth.currentUser?.id,
      lastUsedId: readLastSeller(),
    );
  }

  /// "El vendedor es requerido en la venta": sin vendedor no se cobra.
  bool _assertSeller() {
    final settings = ref.read(appSettingsProvider).valueOrNull;
    if (settings == null ||
        !settings.empPickSellerDuringSale ||
        !settings.empSellerRequired ||
        _effectiveSellerId() != null) {
      return true;
    }
    AppSnackBar.error(context, 'Elige el vendedor de la venta.');
    return false;
  }

  /// Guarda el carrito como una cuenta PENDIENTE (cuenta abierta). Reserva el
  /// stock, la deja en el historial en gris y limpia el POS para atender al
  /// siguiente cliente. No cobra ni entra al cierre de caja hasta completarla.
  Future<void> _holdSale() async {
    if (_cart.isEmpty) return;
    setState(() => _isSubmitting = true);
    try {
      final repo = ref.read(salesRepositoryProvider);
      final settings = ref.read(appSettingsProvider).valueOrNull;
      // Si esta cuenta venía reabierta, el backend reemplaza la pendiente
      // anterior conservando su MISMO número y liberando su stock, en una sola
      // operación. Así una cuenta abierta mantiene su número aunque se le sigan
      // agregando productos. _clearCart() limpia _reopenedHeldSaleId en éxito.
      final result = await repo.holdSale(
        HeldSaleInput(
          items: List.from(_cart),
          receiptType: _receiptType,
          clientId: _clientId,
          notes: _notesController.text.trim(),
          disallowNoStock: settings?.invDisallowNoStock ?? false,
          customerRequiredForSale: settings?.customerRequiredForSale ?? false,
          replaceHoldSaleId: _reopenedHeldSaleId,
          invoiceDetails: _invoiceDetails,
        ),
      );
      ref.invalidate(salesProductsProvider);
      if (!mounted) return;
      _clearCart();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor: const Color(0xFF16A34A),
          content: Text(
            'Cuenta guardada como pendiente (${result.saleNumber}).',
          ),
        ),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor: Colors.red,
          content: Text('No se pudo guardar la cuenta: $error'),
        ),
      );
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  /// Opciones del selector de comprobante. El código mostrado depende de la
  /// modalidad e-CF de la empresa: física → serie B (B02…), electrónica o
  /// híbrida → serie E (E32…), que es la que `assign_next_ncf` consumirá.
  List<DropdownMenuItem<String>> _receiptTypeItems() {
    final ecf = ref.watch(companyEcfSettingsProvider).valueOrNull;
    final electronic = ecf?.electronicEnabled ?? false;
    const labels = <String, String>{
      'consumer_final': 'Consumidor Final',
      'fiscal_credit': 'Crédito Fiscal',
      'governmental': 'Gubernamental',
      'special': 'Régimen Especial',
      'export': 'Exportación',
    };
    return [
      ...labels.entries.map(
        (entry) => DropdownMenuItem(
          value: entry.key,
          child: Text(
            '${entry.value} '
            '(${fiscalReceiptCode(entry.key, electronic: electronic)})',
          ),
        ),
      ),
      // Venta completa sin NCF (migración 110); el dueño la puede convertir
      // en comprobante después, desde el historial de ventas.
      const DropdownMenuItem(
        value: kProformaReceiptType,
        child: Text('Proforma (sin NCF)'),
      ),
    ];
  }

  /// Abre la página 2 (diálogo de cobro con métodos divididos). Según el
  /// resultado, finaliza la venta normal o la manda a crédito.
  /// Pre-chequeo fiscal: un comprobante ≠ consumidor final (Crédito Fiscal,
  /// Gubernamental, Especial, Exportación) exige un cliente con RNC/cédula.
  /// La proforma no: no lleva NCF. Espeja la regla del trigger SQL
  /// `tg_sales_assert_fiscal_client` para avisar ANTES de abrir el cobro, en
  /// vez de fallar al confirmar.
  bool _assertFiscalClient() {
    if (!receiptTypeNeedsFiscalClient(_receiptType)) return true;
    final client = _clientId == null
        ? null
        : ref.read(salesClientsByIdProvider)[_clientId!];
    if (client != null && client.hasFiscalData) return true;
    AppSnackBar.error(
      context,
      client == null
          ? 'Para un comprobante fiscal debe seleccionar un cliente con RNC/cédula.'
          : 'El cliente "${client.fullName}" no tiene RNC/cédula. Edítalo o usa Consumidor Final.',
    );
    return false;
  }

  Future<void> _onCompletePressed() async {
    if (_cart.isEmpty) return;
    if (!_assertFiscalClient()) return;
    if (!_assertSeller()) return;
    // El cobro de contado se resuelve entero dentro del cuadro: cobra y ahí
    // mismo muestra la factura para imprimir. Solo el crédito sale de vuelta,
    // porque antes de registrarlo hay que preguntar el plazo.
    final settings = ref.read(appSettingsProvider).valueOrNull;
    final printAfterSale = settings?.receiptPrintAfterSale ?? true;
    final result = await showDialog<_PaymentResult>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _PaymentDialog(
        total: _cartTotal,
        creditApplied: _creditApplied,
        cardSurchargeRate: settings?.cardSurchargeRate ?? 0,
        defaultMethod: settings?.paymentMethodDefault ?? 'cash',
        draftFor: printAfterSale ? _draftPrintJob : null,
        onCheckout: (payments, cardSurcharge) => _checkout(
          asCredit: false,
          payments: payments,
          cardSurcharge: cardSurcharge,
        ),
      ),
    );
    if (result == null || !mounted) return;
    if (result.asCredit) await _confirmCreditCheckout();
  }

  /// Factura en borrador del carrito actual (más el recargo por tarjeta, si
  /// lo hay) para verla mientras se cobra. Un error aquí no frena la venta:
  /// el cuadro muestra el aviso y se cobra igual.
  Future<PreparedPrintJobData?> _draftPrintJob(double cardSurcharge) async {
    final settings = ref.read(appSettingsProvider).valueOrNull;
    final repo = ref.read(salesRepositoryProvider);
    try {
      return await repo.prepareDraftSalePrintJob(
        items: await _saleItems(
          cardSurcharge,
          settings?.cardSurchargeRate ?? 0,
        ),
        receiptType: _receiptType,
        clientId: _clientId,
        notes: _notesController.text.trim(),
        cashSessionId: ref.read(activeCashSessionIdProvider),
        invoiceDetails: _invoiceDetails,
        sellerId: _effectiveSellerId(),
      );
    } catch (_) {
      return null;
    }
  }

  /// Las líneas de la venta: el carrito y, si se cobra recargo por tarjeta,
  /// su línea al final (ver [SalesRepository.cardSurchargeLine]).
  Future<List<SaleCartItem>> _saleItems(
    double cardSurcharge,
    double rate,
  ) async {
    final items = List<SaleCartItem>.of(_cart);
    if (cardSurcharge > 0) {
      items.add(
        await ref
            .read(salesRepositoryProvider)
            .cardSurchargeLine(amount: cardSurcharge, rate: rate),
      );
    }
    return items;
  }

  /// Abre un diálogo que pide los días de plazo (default desde settings) y
  /// luego ejecuta el checkout a crédito.
  Future<void> _confirmCreditCheckout() async {
    if (_cart.isEmpty) return;
    if (_clientId == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Para ventas a crédito debe seleccionar un cliente.'),
        ),
      );
      return;
    }
    final settings = ref.read(appSettingsProvider).valueOrNull;
    final defaultDays = settings?.creditDefaultDays ?? 30;
    final controller = TextEditingController(text: defaultDays.toString());
    final today = DateTime.now();

    int parseDays() {
      final raw = int.tryParse(controller.text.trim()) ?? defaultDays;
      return raw.clamp(1, 365);
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) {
          final days = parseDays();
          final due = today.add(Duration(days: days));
          return AlertDialog(
            title: const Text('Venta a crédito'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Total: ${money(_cartTotal)}',
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: controller,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  decoration: const InputDecoration(
                    labelText: 'Días de plazo',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                  onChanged: (_) => setLocal(() {}),
                ),
                const SizedBox(height: 8),
                Text(
                  'Vence: ${due.day.toString().padLeft(2, '0')}/'
                  '${due.month.toString().padLeft(2, '0')}/${due.year}',
                  style: TextStyle(
                    fontSize: 12,
                    color: AppTokens.mutedForeground,
                  ),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancelar'),
              ),
              FilledButton.icon(
                onPressed: () => Navigator.pop(ctx, true),
                icon: const Icon(Icons.check, size: 18),
                label: const Text('Confirmar'),
              ),
            ],
          );
        },
      ),
    );

    if (confirmed == true) {
      final job = await _checkout(asCredit: true, creditDueDays: parseDays());
      // La venta a crédito no pasa por el cuadro de cobro, así que la factura
      // se muestra acá.
      if (job != null && mounted) {
        await PrintReceiptDialog.show(context, job);
      }
    }
    controller.dispose();
  }

  /// Registra la venta y devuelve el comprobante listo para imprimir, ya con
  /// NCF y número asignados por el backend. Devuelve null si la venta falló
  /// (el error se le muestra al usuario acá mismo) o si el negocio tiene
  /// apagada la impresión automática: en ambos casos no hay nada que mostrar.
  Future<PreparedPrintJobData?> _checkout({
    required bool asCredit,
    int? creditDueDays,
    List<SalePaymentLine> payments = const [],
    double cardSurcharge = 0,
  }) async {
    if (_cart.isEmpty) return null;
    if (asCredit && _clientId == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Para ventas a crédito debe seleccionar un cliente.'),
        ),
      );
      return null;
    }

    // Precio mínimo (el nivel más bajo del producto): solo con permiso se
    // vende por debajo. Cubre cualquier camino que haya dejado una línea abajo.
    if (_minPriceEnforced) {
      for (final item in _cart) {
        if (_isBelowMinimum(item.product, item.unitPrice, item.discountPct)) {
          _showBelowMinimum(item.product);
          return null;
        }
      }
    }

    // app_settings.inv_disallow_below_cost — bloquea registrar la venta si
    // algún producto se está vendiendo por debajo de su costo (precio neto,
    // ya descontado). Solo aplica cuando el dueño activa el flag.
    if (_belowCostEnforced) {
      for (final item in _cart) {
        final netUnit = item.unitPrice * (1 - item.discountPct / 100);
        if (netUnit < item.product.cost) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              backgroundColor: Colors.red,
              content: Text(
                'No puedes vender ${item.product.name} por debajo del costo '
                '(${money(item.product.cost)}).',
              ),
            ),
          );
          return null;
        }
      }
    }

    setState(() => _isSubmitting = true);
    try {
      final repo = ref.read(salesRepositoryProvider);
      final settings = ref.read(appSettingsProvider).valueOrNull;
      final pays = asCredit ? const <SalePaymentLine>[] : payments;
      // Para pago único, el método representativo es el de la línea efectiva.
      final repMethod = pays.isNotEmpty ? pays.first.method : 'cash';
      // Sobrepago = lo que el cliente pagó de más. Ese exceso se devuelve en
      // efectivo (sale de la caja), sin importar el método facturado, así que
      // lo mandamos para que el backend lo registre como cambio.
      // El recargo por tarjeta entra como una línea más: sube el total y la
      // tarjeta ya lo trae sumado en su pago.
      final items = await _saleItems(
        asCredit ? 0 : cardSurcharge,
        settings?.cardSurchargeRate ?? 0,
      );
      final saleTotal = fromCents(
        items.fold<double>(0, (sum, item) => sum + item.lineTotalCents),
      );
      final paySum = pays.fold<double>(0, (s, p) => s + p.amount);
      final change = paySum - saleTotal;
      final saleClientId = _clientId;
      final sellerId = _effectiveSellerId();
      final result = await repo.checkoutSale(
        SaleCheckoutInput(
          items: items,
          receiptType: _receiptType,
          asCredit: asCredit,
          paymentMethod: asCredit ? null : repMethod,
          payments: pays,
          changeAmount: change > 0.005 ? change : 0,
          clientId: _clientId,
          notes: _notesController.text.trim(),
          disallowNoStock: settings?.invDisallowNoStock ?? false,
          customerRequiredForSale: settings?.customerRequiredForSale ?? false,
          creditAllowSales: settings?.creditAllowSales ?? true,
          creditDueDays: creditDueDays,
          cashSessionId: ref.read(activeCashSessionIdProvider),
          // Si esta venta viene de una cuenta GUARDADA reabierta, el backend la
          // absorbe: conserva su mismo número y libera su stock reservado. En
          // éxito, _clearCart() limpia _reopenedHeldSaleId.
          holdSaleIdToComplete: _reopenedHeldSaleId,
          invoiceDetails: _invoiceDetails,
          sellerId: sellerId,
        ),
      );

      if (sellerId != null) rememberLastSeller(sellerId);
      _clearCart();
      ref.invalidate(salesProductsProvider);
      // Panel, caja e historial al día en esta misma pestaña aunque el
      // realtime no llegue (red lenta, pestaña dormida).
      dashboardSalesProviders.forEach(ref.invalidate);
      ref.invalidate(cashRegisterDataProvider);
      ref.invalidate(salesHistoryPageProvider);
      // Si pagó con saldo a favor, la próxima vez debe salir lo que le queda.
      if (saleClientId != null) {
        ref.invalidate(clientCreditBalanceProvider(saleClientId));
        ref.invalidate(clientCreditBalancesProvider);
      }

      if (!mounted) return null;

      // La confirmación es el propio toast: el diálogo "¡Venta exitosa!" era
      // un clic más entre venta y venta sin decir nada que no diga el aviso.
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor: AppTokens.success,
          content: Text(
            result.ncf != null
                ? 'Venta #${result.saleNumber} registrada. NCF: ${result.ncf}'
                : 'Venta #${result.saleNumber} registrada.',
            style: const TextStyle(color: AppTokens.successForeground),
          ),
        ),
      );

      // app_settings.receipt_print_after_sale apagado = el negocio no imprime
      // al vender; sin comprobante que mostrar, no hay fase de impresión.
      final printAfterSale = settings?.receiptPrintAfterSale ?? true;
      return printAfterSale ? result.preparedPrintJob : null;
    } catch (e) {
      if (mounted) {
        AppSnackBar.error(context, 'No se pudo procesar la venta', e);
      }
      return null;
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  /// Cambia entre modo Venta y Devolución.
  /// Si el carrito tiene items, pide confirmación antes de descartarlo.
  Future<void> _changePosMode(PosMode next) async {
    final current = ref.read(posModeProvider);
    if (current == next) return;

    if (_cart.isNotEmpty) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Descartar carrito'),
          content: Text(
            'Tienes $_cartLines artículo(s) en el carrito. '
            'Cambiar de modo descartará el carrito actual. ¿Continuar?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancelar'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Descartar'),
            ),
          ],
        ),
      );
      if (confirmed != true) return;
      _clearCart();
    }

    // Aunque el carrito estuviera vacío, el enlace a la venta original no debe
    // sobrevivir al cambio de modo.
    setState(() {
      _returnOriginalSaleId = null;
      _returnOriginalSaleNumber = null;
      _returnOriginalNcf = null;
      _returnOriginalImeis.clear();
      _saleNumberController.clear();
    });

    ref.read(posModeProvider.notifier).state = next;
  }

  /// Busca la venta original (por número, NCF o IMEI) y precarga sus items en
  /// el carrito para devolverlos.
  Future<void> _loadSaleIntoReturn(String saleNumber) async {
    final cleaned = saleNumber.trim();
    if (cleaned.isEmpty) return;

    setState(() => _isSubmitting = true);
    try {
      final repo = ref.read(salesRepositoryProvider);
      final result = await repo.fetchSaleForReturn(cleaned);
      if (!mounted) return;

      if (result == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'No se encontró la venta "$cleaned" en esta sucursal.',
            ),
            backgroundColor: const Color(0xFFEF4444),
          ),
        );
        return;
      }
      // Una venta anulada ya devolvió su stock y su dinero al anularse:
      // devolverla otra vez lo haría por partida doble. Hasta la migración 88
      // el caso se caía solo (anular borraba las líneas, así que no había nada
      // que cargar); ahora que la factura anulada conserva su detalle, el
      // rechazo es explícito — aquí y en el RPC `process_return`.
      if (result.status == 'voided') {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'La venta ${result.saleNumber} está anulada: su stock y su '
              'dinero ya se devolvieron al anularla.',
            ),
            backgroundColor: const Color(0xFFEF4444),
          ),
        );
        return;
      }
      if (result.items.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'La venta no tiene items recuperables '
              '(¿productos inactivos o eliminados?).',
            ),
          ),
        );
        return;
      }

      setState(() {
        _cart
          ..clear()
          ..addAll(result.items);
        // Catálogo de equipos vendidos por línea: es lo que ofrece el selector
        // cuando el cliente devuelve solo una parte de la línea.
        _returnOriginalImeis.clear();
        for (final item in result.items) {
          if (item.imeis.isNotEmpty) {
            _returnOriginalImeis[item.product.id] = List<String>.from(
              item.imeis,
            );
          }
        }
        // Enlace a la venta original: sin esto el backend no ajusta el saldo
        // del cliente a crédito ni sabe de qué venta salieron los IMEIs.
        _returnOriginalSaleId = result.saleId;
        _returnOriginalSaleNumber = result.saleNumber;
        _returnOriginalNcf = result.ncf;
        // Cliente original si aplica
        if (result.clientId != null && result.clientId!.isNotEmpty) {
          _clientId = result.clientId;
        }
        // Notas con referencia a la venta original
        _notesController.text = 'Devolución de venta ${result.saleNumber}';
        _saleNumberController.clear();
      });
      _persistDraft();

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor: const Color(0xFF22C55E),
          content: Text(
            'Venta ${result.saleNumber} cargada · '
            '${result.items.length} línea(s).',
            style: const TextStyle(color: Colors.white),
          ),
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(loadErrorMessage('Error al cargar la venta', e))));
      }
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  /// Procesa una devolución a partir del carrito actual. Antes pide confirmar
  /// el método de reembolso: solo "Efectivo" saca dinero de la gaveta y baja
  /// el esperado en caja.
  Future<void> _processReturn() async {
    if (_cart.isEmpty) return;
    // El permiso pudo quitarse con el modo ya abierto.
    if (!ref.read(canProcessReturnProvider)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('No tienes permiso para hacer devoluciones.'),
        ),
      );
      return;
    }

    // Una línea en precio 0 no reembolsa nada pero SÍ devuelve la mercancía
    // al inventario (caso NC-00001: lo que el cliente no trajo se puso en 0
    // en vez de quitarlo y entró stock fantasma).
    final zeroPriced = _cart.where((item) => item.unitPrice <= 0).toList();
    if (zeroPriced.isNotEmpty) {
      final names = zeroPriced.map((i) => '"${i.product.name}"').join(', ');
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor: AppTokens.destructive,
          duration: const Duration(seconds: 8),
          content: Text(
            'No se puede devolver en precio 0: $names. Si el cliente no lo '
            'devolvió, quita la línea; si lo devolvió, ponle su precio.',
            style: const TextStyle(color: Colors.white),
          ),
        ),
      );
      return;
    }

    // Última defensa antes de tocar el backend: si una línea trae más IMEIs
    // que unidades devueltas, el RPC reintegraría al inventario equipos que
    // el cliente NO entregó y quedarían disponibles para venderse de nuevo.
    for (final item in _cart) {
      if (item.imeis.length > item.quantity) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            backgroundColor: AppTokens.destructive,
            content: Text(
              '"${item.product.name}": ${item.imeis.length} IMEI(s) para '
              '${item.quantity.toStringAsFixed(0)} unidad(es). Usa el '
              'selector de IMEI y deja marcados solo los equipos devueltos.',
              style: const TextStyle(color: Colors.white),
            ),
          ),
        );
        return;
      }
    }

    // Con venta original enlazada, `_clientId` ya es el cliente de esa venta
    // (el backend usa ese de todos modos).
    final returnClientId = _clientId;
    final clientName = returnClientId == null
        ? null
        : ref.read(salesClientsByIdProvider)[returnClientId]?.fullName;
    final creditReady = await ref
        .read(creditNotesReadyProvider.future)
        .catchError((Object _) => false);
    if (!mounted) return;
    final refundMethod = await showDialog<String>(
      context: context,
      builder: (_) => _RefundMethodDialog(
        total: _cartTotal,
        originalSaleNumber: _returnOriginalSaleNumber,
        clientName: clientName,
        creditNotesReady: creditReady,
      ),
    );
    if (refundMethod == null || !mounted) return;

    // Devolución registrada: se imprime después, fuera del try, para que un
    // fallo al preparar el papel no parezca un fallo de la devolución.
    String? processedReturnId;
    setState(() => _isSubmitting = true);
    try {
      final repo = ref.read(salesRepositoryProvider);
      final result = await repo.processReturn(
        ReturnInput(
          items: List.from(_cart),
          clientId: _clientId,
          originalSaleId: _returnOriginalSaleId,
          notes: _notesController.text.trim(),
          // Misma sesión de caja que usa el checkout: es lo que hace que el
          // reembolso en efectivo baje el "Esperado en caja".
          cashSessionId: ref.read(activeCashSessionIdProvider),
          refundMethod: refundMethod,
        ),
      );

      if (result.returnId.isNotEmpty) processedReturnId = result.returnId;
      _clearCart();
      ref.invalidate(salesProductsProvider);
      // El esperado en caja cambió: refrescar la pantalla de caja.
      ref.invalidate(cashRegisterDataProvider);
      // La devolución vive ahora dentro del historial de ventas.
      ref.invalidate(salesHistoryPageProvider);
      dashboardSalesProviders.forEach(ref.invalidate);
      final isCreditNote = refundMethod == 'credit_note';
      if (isCreditNote && returnClientId != null) {
        ref.invalidate(clientCreditBalanceProvider(returnClientId));
        ref.invalidate(clientCreditBalancesProvider);
      }

      if (!mounted) return;
      // Con nota de crédito se dice cuánto le quedó a favor: si la venta
      // original tenía deuda, primero se rebajó de ahí.
      final favor = isCreditNote && result.cashRefundAmount > 0.005
          ? ' · ${money(result.cashRefundAmount)} a favor de '
              '${clientName ?? 'el cliente'}'
          : '';
      // Venta con comprobante: la devolución lleva Nota de Crédito B04
      // (migración 124). Sin secuencia B04 queda sin NCF y se avisa.
      final b04 = result.creditNoteNcf == null
          ? ''
          : ' · Nota de crédito ${result.creditNoteNcf}';
      final missingB04 = result.missingCreditNoteNcf;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor:
              missingB04 ? AppTokens.warning : const Color(0xFFEF4444),
          duration: missingB04
              ? const Duration(seconds: 12)
              : const Duration(seconds: 4),
          content: Text(
            'Devolución #${result.returnNumber} registrada · '
            '${result.itemsCount} artículo(s)'
            '${result.creditBalanceAdjusted ? " · deuda del cliente rebajada" : ""}'
            '$favor$b04.'
            '${missingB04 ? '\nLa factura tenía NCF ${result.modifiedNcf}, '
                'pero no hay secuencia B04 disponible: la nota de crédito '
                'quedó sin NCF. Agrégala en Configuración › NCF.' : ''}',
            style: TextStyle(
              color: missingB04
                  ? AppTokens.warningForeground
                  : Colors.white,
            ),
          ),
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Error al procesar devolución: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }

    // El comprobante de la devolución, como la factura al vender: con su
    // B04 y el NCF que modifica si la factura tenía NCF de papel. Respeta
    // "Imprimir al vender" y la impresión directa.
    final printAfterSale = ref
            .read(appSettingsProvider)
            .valueOrNull
            ?.receiptPrintAfterSale ??
        true;
    if (processedReturnId == null || !printAfterSale || !mounted) return;
    try {
      final job = await ref
          .read(salesRepositoryProvider)
          .prepareReturnPrintJob(returnId: processedReturnId);
      if (job != null && mounted) await PrintReceiptDialog.show(context, job);
    } catch (e) {
      if (mounted) {
        AppSnackBar.error(
          context,
          'La devolución quedó registrada, pero no se pudo preparar su '
          'comprobante. Imprímelo desde el historial',
          e,
        );
      }
    }
  }
}

/// Confirmación de devolución: elige cómo se le reembolsa al cliente.
/// Devuelve el código del método (`cash` | `credit_note`) o null.
class _RefundMethodDialog extends StatefulWidget {
  const _RefundMethodDialog({
    required this.total,
    this.originalSaleNumber,
    this.clientName,
    this.creditNotesReady = false,
  });

  final double total;
  final String? originalSaleNumber;

  /// Cliente de la devolución. Sin cliente no hay a quién dejarle el saldo,
  /// así que la nota de crédito queda deshabilitada.
  final String? clientName;

  /// La base ya tiene el saldo a favor (migración 98).
  final bool creditNotesReady;

  @override
  State<_RefundMethodDialog> createState() => _RefundMethodDialogState();
}

class _RefundMethodDialogState extends State<_RefundMethodDialog> {
  String _method = 'cash';

  /// Por qué no se puede dar nota de crédito, o null si se puede.
  String? get _creditNoteBlockedReason {
    if (widget.clientName == null) {
      return 'Selecciona el cliente (o carga su venta) para darle nota de '
          'crédito.';
    }
    if (!widget.creditNotesReady) {
      return 'Falta correr la migración 98 (saldo a favor) en la base.';
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final blocked = _creditNoteBlockedReason;
    return AlertDialog(
      title: const Text('Procesar devolución'),
      content: SizedBox(
        width: 380,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text(
                  'Total a devolver',
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
                ),
                Text(
                  money(widget.total),
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w900,
                    color: AppTokens.destructive,
                  ),
                ),
              ],
            ),
            if (widget.originalSaleNumber != null) ...[
              const SizedBox(height: 4),
              Text(
                'Venta original: ${widget.originalSaleNumber}',
                style: const TextStyle(
                  fontSize: 12,
                  color: AppTokens.mutedForeground,
                ),
              ),
            ] else ...[
              const SizedBox(height: 4),
              const Text(
                'Sin venta original enlazada: no se ajustará el saldo del '
                'cliente a crédito.',
                style: TextStyle(fontSize: 12, color: AppTokens.warning),
              ),
            ],
            const SizedBox(height: 14),
            const Text(
              'Método de reembolso',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 4),
            RadioGroup<String>(
              groupValue: _method,
              onChanged: (v) => setState(() => _method = v ?? 'cash'),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final entry in _refundMethods)
                    RadioListTile<String>(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      value: entry.key,
                      enabled: entry.key != 'credit_note' || blocked == null,
                      title: Text(
                        entry.value,
                        style: const TextStyle(fontSize: 14),
                      ),
                      subtitle: entry.key == 'credit_note' && blocked != null
                          ? Text(
                              blocked,
                              style: const TextStyle(
                                fontSize: 11,
                                color: AppTokens.warning,
                              ),
                            )
                          : null,
                    ),
                ],
              ),
            ),
            Text(
              _method == 'credit_note'
                  ? 'No sale dinero de la caja. Queda como saldo a favor de '
                      '${widget.clientName}: lo consume ahora mismo o en otra '
                      'compra y se le descuenta solo.'
                  : 'Sale efectivo de la gaveta y baja el esperado en caja. '
                      'Se le entrega al cliente.',
              style: const TextStyle(
                fontSize: 12,
                color: AppTokens.mutedForeground,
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
        FilledButton.icon(
          style: FilledButton.styleFrom(
            backgroundColor: AppTokens.destructive,
            foregroundColor: AppTokens.destructiveForeground,
          ),
          onPressed: () => Navigator.pop(context, _method),
          icon: const Icon(Icons.assignment_return_outlined, size: 18),
          label: const Text('Procesar devolución'),
        ),
      ],
    );
  }
}

/// Selector de IMEIs de una línea. Se usa al vender un producto serializado y
/// también en modo devolución para marcar CUÁLES equipos entraron de vuelta.
/// Devuelve la lista de IMEIs marcados, o null si se cancela.
class _ImeiPickerDialog extends StatefulWidget {
  const _ImeiPickerDialog({
    required this.productName,
    required this.imeis,
    this.initialSelected = const <String>[],
    this.prompt = 'Selecciona los equipos que salen a la venta:',
  });

  final String productName;
  final List<String> imeis;

  /// IMEIs ya marcados al abrir (los que la línea trae hoy).
  final List<String> initialSelected;

  /// Texto que explica qué se está eligiendo (venta o devolución).
  final String prompt;

  @override
  State<_ImeiPickerDialog> createState() => _ImeiPickerDialogState();
}

class _ImeiPickerDialogState extends State<_ImeiPickerDialog> {
  late final Set<String> _selected = {...widget.initialSelected};
  final _scanController = TextEditingController();
  String? _scanError;

  @override
  void dispose() {
    _scanController.dispose();
    super.dispose();
  }

  /// Normaliza igual que el buscador del POS: la pistola mete espacios y
  /// guiones que no están guardados en el producto.
  static String _normalize(String raw) =>
      raw.replaceAll(RegExp(r'[\s\-]'), '').toUpperCase();

  /// Marca el IMEI escaneado. Avisa si no pertenece a este producto (o si ya
  /// está en el carrito, en cuyo caso no aparece en la lista disponible).
  void _onScan(String raw) {
    final normalized = _normalize(raw);
    if (normalized.isEmpty) return;
    for (final imei in widget.imeis) {
      if (_normalize(imei) == normalized) {
        setState(() {
          _selected.add(imei);
          _scanError = null;
          _scanController.clear();
        });
        return;
      }
    }
    setState(() => _scanError = 'Ese IMEI no está disponible en este producto.');
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('IMEI · ${widget.productName}'),
      content: SizedBox(
        width: 380,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _scanController,
              autofocus: true,
              textInputAction: TextInputAction.search,
              onSubmitted: _onScan,
              style: const TextStyle(fontFamily: 'monospace'),
              decoration: InputDecoration(
                isDense: true,
                labelText: 'Escanear IMEI',
                hintText: 'Escanea o escribe y presiona Enter',
                hintStyle: const TextStyle(fontSize: 12),
                errorText: _scanError,
                prefixIcon: const Icon(Icons.qr_code_scanner_rounded, size: 18),
                border: const OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            Text(
              widget.prompt,
              style: const TextStyle(fontSize: 13, color: Color(0xFF64748B)),
            ),
            const SizedBox(height: 8),
            Flexible(
              child: SingleChildScrollView(
                child: Column(
                  children: [
                    for (final imei in widget.imeis)
                      CheckboxListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        controlAffinity: ListTileControlAffinity.leading,
                        value: _selected.contains(imei),
                        title: Text(
                          'IMEI  $imei',
                          style: const TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 14,
                          ),
                        ),
                        onChanged: (v) => setState(() {
                          if (v == true) {
                            _selected.add(imei);
                          } else {
                            _selected.remove(imei);
                          }
                        }),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancelar'),
        ),
        FilledButton.icon(
          onPressed: _selected.isEmpty
              ? null
              : () => Navigator.of(context).pop(_selected.toList()),
          icon: const Icon(Icons.check_circle_outline, size: 18),
          label: Text('Confirmar (${_selected.length})'),
        ),
      ],
    );
  }
}

/// Saldo a favor del cliente bajo su nombre en el carrito, con el
/// interruptor para usarlo o guardarlo.
class _CreditBalanceBar extends StatelessWidget {
  const _CreditBalanceBar({
    required this.available,
    required this.useCredit,
    required this.onChanged,
  });

  final double available;
  final bool useCredit;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.only(left: 10, right: 4),
      decoration: BoxDecoration(
        color: AppTokens.success.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppTokens.success.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          const Icon(Icons.savings_outlined, size: 18, color: AppTokens.success),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Saldo a favor: ${money(available)}',
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: AppTokens.success,
              ),
            ),
          ),
          const Text(
            'Usar',
            style: TextStyle(fontSize: 12, color: AppTokens.mutedForeground),
          ),
          Transform.scale(
            scale: 0.8,
            child: Switch(value: useCredit, onChanged: onChanged),
          ),
        ],
      ),
    );
  }
}

/// Una línea de pago en el carrito (pago dividido): método + monto editable.
class _PayLine {
  _PayLine({required this.method}) : amount = TextEditingController();

  String method;
  final TextEditingController amount;

  double get value {
    final raw = amount.text.trim().replaceAll(',', '');
    return double.tryParse(raw) ?? 0;
  }
}

/// Resultado de la página de pago: las líneas de pago (vacío si es crédito) y
/// si la venta debe ir a crédito.
class _PaymentResult {
  const _PaymentResult({required this.payments, required this.asCredit});

  final List<SalePaymentLine> payments;
  final bool asCredit;
}

/// Cuadro de cobro del POS, en dos fases dentro del MISMO diálogo:
///
///   1. Métodos de pago divididos que suman el total.
///   2. La factura ya emitida (con su NCF y número reales) lista para
///      imprimir.
///
/// Antes eran dos diálogos encadenados —cobrar, que se cerrara, que abriera la
/// vista previa— más un tercero de "venta exitosa". En una caja con fila eso
/// es tiempo perdido en cada venta.
///
/// La venta a crédito no pasa por acá: se resuelve con [_PaymentResult] hacia
/// afuera, porque antes hay que preguntar el plazo.
class _PaymentDialog extends StatefulWidget {
  const _PaymentDialog({
    required this.total,
    required this.onCheckout,
    this.creditApplied = 0,
    this.cardSurchargeRate = 0,
    this.draftFor,
    this.defaultMethod = 'cash',
  });

  final double total;

  /// Método con que arranca el primer pago ("Método de pago por defecto" de
  /// Configuración). Uno que el cuadro no ofrece cae a Efectivo.
  final String defaultMethod;

  /// Parte del total que se paga con el saldo a favor del cliente. Viaja como
  /// una línea de pago `credit_note`; los demás métodos cubren el resto.
  final double creditApplied;

  /// % de recargo sobre lo que se paga con tarjeta (ver [CardSurcharge]).
  /// 0 = sin recargo.
  final double cardSurchargeRate;

  /// Arma la vista previa de la factura con el carrito (sin número ni NCF)
  /// más la línea del recargo por tarjeta, si lo hay. Se muestra al lado de
  /// los pagos. Null si el negocio no imprime al vender: entonces el cuadro
  /// es solo el cobro.
  final Future<PreparedPrintJobData?> Function(double cardSurcharge)? draftFor;

  /// Ejecuta el cobro contra la base, con el recargo por tarjeta como una
  /// línea más. Devuelve el trabajo de impresión ya con NCF y número de
  /// factura, o null si la venta falló (el error se le muestra al usuario por
  /// su cuenta) o si el negocio no imprime comprobante.
  final Future<PreparedPrintJobData?> Function(
    List<SalePaymentLine> payments,
    double cardSurcharge,
  )
  onCheckout;

  @override
  State<_PaymentDialog> createState() => _PaymentDialogState();
}

class _PaymentDialogState extends State<_PaymentDialog> {
  final List<_PayLine> _lines = [];
  bool _touched = false;

  /// Fase 2: cobro hecho y factura lista. Null mientras se está cobrando.
  PreparedPrintJobData? _printJob;
  bool _submitting = false;

  /// Ticket o A4: se elige en la vista previa y con ese se imprime al cobrar.
  PrintPaperSize _paperSize = PrintPaperSize.thermal80mm;

  /// Factura en borrador que se ve al lado, y el recargo con que se armó.
  /// Cuando el recargo cambia se vuelve a armar, con una pausa para no
  /// consultar la base en cada tecla.
  Future<PreparedPrintJobData?>? _draft;
  double _draftSurcharge = 0;
  Timer? _redraftTimer;

  static const List<MapEntry<String, String>> _methods = [
    MapEntry('cash', 'Efectivo'),
    MapEntry('transfer', 'Transferencia'),
    MapEntry('card', 'Tarjeta'),
    MapEntry('other', 'Otro'),
    MapEntry('credit', 'Crédito'),
  ];

  @override
  void initState() {
    super.initState();
    final first = _methods.any((m) => m.key == widget.defaultMethod)
        ? widget.defaultMethod
        : 'cash';
    _lines
      ..add(_PayLine(method: first))
      ..add(_PayLine(method: 'cash'));
    _sync();
    _draft = widget.draftFor?.call(0);
  }

  @override
  void dispose() {
    _redraftTimer?.cancel();
    for (final line in _lines) {
      line.amount.dispose();
    }
    super.dispose();
  }

  /// Recargo por lo que se paga con tarjeta. Una venta que va a crédito no
  /// se cobra aquí, así que no lleva recargo.
  CardSurcharge get _surcharge {
    if (_coveredByCredit || _anyCredit) return CardSurcharge.none;
    var card = 0.0;
    var other = 0.0;
    for (final l in _lines) {
      if (l.method == 'card') {
        card += l.value;
      } else {
        other += l.value;
      }
    }
    return CardSurcharge.of(
      due: _due,
      cardPaid: card,
      otherPaid: other,
      rate: widget.cardSurchargeRate,
    );
  }

  /// Vuelve a armar la factura en borrador si el recargo cambió.
  void _scheduleRedraft() {
    final draftFor = widget.draftFor;
    if (draftFor == null) return;
    _redraftTimer?.cancel();
    _redraftTimer = Timer(const Duration(milliseconds: 600), () {
      final amount = _surcharge.amount;
      if (!mounted || amount == _draftSurcharge) return;
      setState(() {
        _draftSurcharge = amount;
        _draft = draftFor(amount);
      });
    });
  }

  /// Lo que cubren los métodos de pago: el total menos el saldo a favor.
  double get _due =>
      fromCents(toCents(widget.total) - toCents(widget.creditApplied));

  /// El saldo a favor paga toda la venta: no hay métodos que llenar.
  bool get _coveredByCredit => widget.creditApplied > 0 && _due <= 0;

  /// Cambio a devolver = lo que paga de más (suma de pagos − lo que se debe).
  double get _change {
    final diff = _sum - _due;
    return diff > 0 ? diff : 0;
  }

  String _fmt(double v) {
    if (v <= 0) return '';
    return v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(2);
  }

  void _sync() {
    final total = _due;
    if (!_touched) _lines.first.amount.text = _fmt(total);
    var sumEditable = 0.0;
    for (var i = 0; i < _lines.length - 1; i++) {
      sumEditable += _lines[i].value;
    }
    final remainder = total - sumEditable;
    _lines.last.amount.text = _fmt(remainder < 0 ? 0 : remainder);
    _scheduleRedraft();
  }

  double get _sum => _lines.fold<double>(0, (s, l) => s + l.value);

  /// Monto que no se puede cobrar: tarjeta por encima del total, o una
  /// devuelta absurda (ver [paymentLinesProblem]).
  String? get _problem => _coveredByCredit || _anyCredit
      ? null
      : paymentLinesProblem(
          due: _due,
          lines: [for (final l in _lines) (method: l.method, amount: l.value)],
        );

  // Válido cuando los pagos cubren el total. Solo el efectivo puede pagar de
  // más (→ cambio).
  bool get _valid =>
      _coveredByCredit ||
      (_due > 0 && _sum + 0.01 >= _due && _problem == null);
  bool get _anyCredit => _lines.any((l) => l.method == 'credit' && l.value > 0);

  /// Los métodos primero (el primero es el representativo de la venta) y el
  /// saldo a favor al final. El recargo por tarjeta va sumado a la primera
  /// línea de tarjeta: es lo que de verdad se pasa por el datáfono, y así los
  /// pagos cubren el total con la línea del recargo.
  List<SalePaymentLine> _payments() {
    var surcharge = _surcharge.amount;
    final payments = <SalePaymentLine>[];
    if (!_coveredByCredit) {
      for (final l in _lines) {
        if (l.value <= 0) continue;
        var amount = l.value;
        if (l.method == 'card' && surcharge > 0) {
          amount = fromCents(toCents(amount) + toCents(surcharge));
          surcharge = 0;
        }
        payments.add(SalePaymentLine(method: l.method, amount: amount));
      }
    }
    if (widget.creditApplied > 0) {
      payments.add(
        SalePaymentLine(method: 'credit_note', amount: widget.creditApplied),
      );
    }
    return payments;
  }

  void _add() => setState(() {
    _lines.add(_PayLine(method: 'cash'));
    _sync();
  });

  void _remove(int i) {
    if (_lines.length <= 2) return;
    setState(() {
      _lines.removeAt(i).amount.dispose();
      _sync();
    });
  }

  void _onAmount() => setState(() {
    _touched = true;
    _sync();
  });

  /// Cobra y manda a imprimir la factura real (ya con NCF y número) en un
  /// solo clic. Si la ventana de impresión no se abre (p. ej. el navegador la
  /// bloqueó por venir después del cobro), el cuadro pasa a la vista previa
  /// con su botón Imprimir. Si el negocio no imprime comprobante, se cierra.
  Future<void> _onConfirm() async {
    _redraftTimer?.cancel();
    setState(() => _submitting = true);
    final job = await widget.onCheckout(_payments(), _surcharge.amount);
    if (!mounted) return;
    if (job == null) {
      // Venta fallida (error ya mostrado) o sin comprobante que imprimir. En
      // ambos casos el POS ya reaccionó por fuera; aquí solo se cierra.
      Navigator.of(context).pop();
      return;
    }
    final printed = await printReceiptDocument(
      context,
      job.document,
      _paperSize,
      quiet: true,
    );
    if (!mounted) return;
    if (printed) {
      Navigator.of(context).pop();
      return;
    }
    setState(() {
      _submitting = false;
      _printJob = job;
    });
  }

  /// Lo que se puso en las líneas de tarjeta, sin el recargo.
  double get _cardSum => _lines
      .where((l) => l.method == 'card')
      .fold<double>(0, (s, l) => s + l.value);

  Widget _surchargeRow(String label, String value, {bool strong = false}) {
    final style = TextStyle(
      fontSize: 13,
      fontWeight: strong ? FontWeight.w800 : FontWeight.w600,
      color: strong ? AppTokens.primary : AppTokens.foreground,
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: style),
          Text(value, style: style),
        ],
      ),
    );
  }

  /// Panel de la factura (borrador) al lado de los pagos.
  Widget _draftPreview(Future<PreparedPrintJobData?> draft) {
    return FutureBuilder<PreparedPrintJobData?>(
      future: draft,
      builder: (context, snap) {
        if (snap.connectionState != ConnectionState.done) {
          return const Center(child: CircularProgressIndicator());
        }
        final data = snap.data;
        if (data == null) {
          return const Center(
            child: Text(
              'No se pudo armar la vista previa.\nLa venta se puede cobrar igual.',
              textAlign: TextAlign.center,
              style: TextStyle(color: AppTokens.mutedForeground),
            ),
          );
        }
        return ReceiptDocumentPreview(
          document: data.document,
          paperSize: _paperSize,
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    // Fase 2: la factura ya existe, solo queda imprimirla. Mismo cuadro.
    final job = _printJob;
    if (job != null) {
      return ReceiptPreviewDialogBody(
        printData: job,
        initialPaperSize: _paperSize,
      );
    }
    final draft = _draft;
    final surcharge = _surcharge;

    const contentPad = EdgeInsets.symmetric(horizontal: 10, vertical: 8);
    OutlineInputBorder border() => OutlineInputBorder(
      borderRadius: BorderRadius.circular(8),
      borderSide: const BorderSide(color: Color(0xFFCBD5E1)),
    );

    // Con saldo a favor no se puede mandar la venta a crédito desde aquí:
    // el crédito se lleva la venta completa y el saldo no se aplicaría.
    final methods = widget.creditApplied > 0
        ? _methods.where((m) => m.key != 'credit').toList(growable: false)
        : _methods;
    final credit = widget.creditApplied;

    final payment = SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (credit > 0) ...[
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text(
                    'Total de la venta',
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                  ),
                  Text(
                    money(widget.total),
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text(
                    'Saldo a favor (nota de crédito)',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: AppTokens.success,
                    ),
                  ),
                  Text(
                    '- ${money(credit)}',
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: AppTokens.success,
                    ),
                  ),
                ],
              ),
              const Divider(height: 16),
            ],
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text(
                  'Total a pagar',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                ),
                Text(
                  money(_due),
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w900,
                    color: Color(0xFF2563EB),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            if (_coveredByCredit)
              const Text(
                'El saldo a favor cubre toda la venta: no hay que cobrar nada.',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: AppTokens.success,
                ),
              ),
            if (!_coveredByCredit)
            for (var i = 0; i < _lines.length; i++)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Row(
                  children: [
                    Expanded(
                      flex: 5,
                      child: SizedBox(
                        height: 40,
                        child: TextField(
                          controller: _lines[i].amount,
                          readOnly: i == _lines.length - 1,
                          style: const TextStyle(fontSize: 14),
                          keyboardType: const TextInputType.numberWithOptions(
                            decimal: true,
                          ),
                          onChanged: (_) => _onAmount(),
                          decoration: InputDecoration(
                            isDense: true,
                            contentPadding: contentPad,
                            hintText: i == _lines.length - 1
                                ? 'Resto'
                                : 'Monto',
                            prefixText: 'RD\$ ',
                            filled: i == _lines.length - 1,
                            fillColor: const Color(0xFFF1F5F9),
                            border: border(),
                            enabledBorder: border(),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      flex: 4,
                      child: SizedBox(
                        height: 40,
                        child: DropdownButtonFormField<String>(
                          initialValue: _lines[i].method,
                          isExpanded: true,
                          style: const TextStyle(
                            fontSize: 14,
                            color: Color(0xFF1E293B),
                          ),
                          decoration: InputDecoration(
                            isDense: true,
                            contentPadding: contentPad,
                            border: border(),
                            enabledBorder: border(),
                          ),
                          items: methods
                              .map(
                                (m) => DropdownMenuItem(
                                  value: m.key,
                                  child: Text(
                                    m.value,
                                    style: const TextStyle(fontSize: 14),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              )
                              .toList(growable: false),
                          onChanged: (v) {
                            setState(() => _lines[i].method = v ?? 'cash');
                            _scheduleRedraft();
                          },
                        ),
                      ),
                    ),
                    SizedBox(
                      width: 32,
                      child: i == _lines.length - 1
                          ? IconButton(
                              padding: EdgeInsets.zero,
                              visualDensity: VisualDensity.compact,
                              tooltip: 'Agregar método',
                              icon: const Icon(
                                Icons.add_circle_outline,
                                size: 22,
                                color: Color(0xFF2563EB),
                              ),
                              onPressed: _add,
                            )
                          : (_lines.length > 2
                                ? IconButton(
                                    padding: EdgeInsets.zero,
                                    visualDensity: VisualDensity.compact,
                                    tooltip: 'Quitar',
                                    icon: const Icon(
                                      Icons.remove_circle_outline,
                                      size: 20,
                                      color: Color(0xFFEF4444),
                                    ),
                                    onPressed: () => _remove(i),
                                  )
                                : null),
                    ),
                  ],
                ),
              ),
            if (surcharge.amount > 0) ...[
              _surchargeRow(
                'Recargo por tarjeta '
                '(${CardSurcharge.rateLabel(widget.cardSurchargeRate)}%)',
                '+ ${money(surcharge.amount)}',
              ),
              _surchargeRow(
                'Total de la factura',
                money(widget.total + surcharge.amount),
              ),
              _surchargeRow(
                'Pasar por tarjeta',
                money(_cardSum + surcharge.amount),
                strong: true,
              ),
              const SizedBox(height: 6),
            ],
            if (_coveredByCredit)
              const SizedBox.shrink()
            else if (_anyCredit)
              const Text(
                'Esta venta irá a crédito (requiere cliente).',
                style: TextStyle(
                  color: Color(0xFF2563EB),
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              )
            else if (_problem != null)
              Text(
                _problem!,
                style: const TextStyle(
                  color: AppTokens.error,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              )
            else if (!_valid && _due > 0)
              Text(
                'Falta ${money(_due - _sum)} para cubrir el total',
                style: const TextStyle(
                  color: Color(0xFFEF4444),
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            // Valor a devolver = lo que pagó de más (cambio en efectivo).
            if (!_anyCredit && !_coveredByCredit) ...[
              const Divider(height: 20),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text(
                    'Valor a devolver (cambio)',
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                  ),
                  Text(
                    money(_change),
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w900,
                      color: _change > 0
                          ? const Color(0xFF2563EB)
                          : const Color(0xFF64748B),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      );

    // Factura y cobro juntos: al lado en pantalla ancha, uno encima del otro
    // en pantalla angosta.
    final wide = MediaQuery.sizeOf(context).width >= 900;
    final isThermal = _paperSize == PrintPaperSize.thermal80mm;
    final Widget content;
    if (draft == null) {
      content = payment;
    } else if (wide) {
      content = Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: isThermal ? 340 : 560,
            height: 480,
            child: _draftPreview(draft),
          ),
          const SizedBox(width: 20),
          payment,
        ],
      );
    } else {
      content = SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(width: 420, height: 300, child: _draftPreview(draft)),
            const SizedBox(height: 16),
            payment,
          ],
        ),
      );
    }

    return AlertDialog(
      title: Row(
        children: [
          const Expanded(child: Text('Completar venta')),
          if (draft != null)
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
              selected: {_paperSize},
              onSelectionChanged: (set) =>
                  setState(() => _paperSize = set.first),
            ),
        ],
      ),
      content: content,
      actions: [
        TextButton(
          onPressed: _submitting ? null : () => Navigator.of(context).pop(),
          child: const Text('Cancelar'),
        ),
        FilledButton.icon(
          style: FilledButton.styleFrom(
            backgroundColor: const Color(0xFF22C55E),
          ),
          onPressed: _submitting || !(_valid || _anyCredit)
              ? null
              : () {
                  // A crédito hay que preguntar el plazo antes de cobrar, y
                  // eso vive en el POS: se devuelve el resultado y el flujo
                  // sigue afuera.
                  if (_anyCredit) {
                    Navigator.of(context).pop(
                      const _PaymentResult(payments: [], asCredit: true),
                    );
                    return;
                  }
                  _onConfirm();
                },
          icon: _submitting
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : Icon(
                  draft != null && !_anyCredit
                      ? Icons.print_rounded
                      : Icons.check_circle_outline,
                  size: 18,
                ),
          label: Text(
            _submitting
                ? 'Cobrando...'
                : (draft != null && !_anyCredit
                      ? 'Cobrar e imprimir'
                      : 'Confirmar venta'),
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
        ),
      ],
    );
  }
}

class _PosModeToggle extends ConsumerWidget {
  const _PosModeToggle({required this.mode, required this.onChange});

  final PosMode mode;
  final Future<void> Function(PosMode next) onChange;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final canReturn = ref.watch(canProcessReturnProvider);
    return Row(
      children: [
        _ModePill(
          label: 'Venta',
          icon: Icons.shopping_cart_outlined,
          color: const Color(0xFF22C55E),
          isActive: mode == PosMode.sale,
          onTap: () => onChange(PosMode.sale),
        ),
        if (canReturn) ...[
          const SizedBox(width: AppTokens.s10),
          _ModePill(
            label: 'Devolución',
            icon: Icons.assignment_return_outlined,
            color: const Color(0xFFEF4444),
            isActive: mode == PosMode.returnMode,
            onTap: () => onChange(PosMode.returnMode),
          ),
        ],
      ],
    );
  }
}

/// En modo devolución, en lugar del selector de comprobante: qué va a
/// emitir la devolución. Factura con NCF de papel → "Nota de crédito (B04)"
/// (o el aviso si la sucursal no tiene secuencia B04); si no, devolución sin
/// NCF.
class _ReturnReceiptLabel extends ConsumerWidget {
  const _ReturnReceiptLabel({
    required this.originalNcf,
    required this.hasOriginalSale,
  });

  final String? originalNcf;
  final bool hasOriginalSale;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ncf = originalNcf?.trim() ?? '';
    final String text;
    final String tooltip;
    final Color color;
    if (returnCarriesB04(ncf)) {
      final available =
          ref.watch(b04SequenceAvailableProvider).valueOrNull ?? true;
      if (available) {
        text = 'Nota de crédito (B04)';
        tooltip = 'La devolución lleva un B04 que modifica el $ncf.';
        color = AppTokens.destructive;
      } else {
        text = 'Sin B04: falta secuencia';
        tooltip = 'La factura tiene el NCF $ncf, pero no hay secuencia B04 '
            'disponible: la devolución quedará sin nota de crédito. '
            'Agrégala en Configuración › NCF.';
        color = AppTokens.warning;
      }
    } else {
      text = 'Devolución (sin NCF)';
      tooltip = !hasOriginalSale
          ? 'Busca la venta original: si tiene NCF B01/B02, la devolución '
              'lleva nota de crédito B04.'
          : ncf.toUpperCase().startsWith('E')
              ? 'Factura electrónica: la devolución no lleva B04.'
              : 'La venta original no tiene comprobante fiscal.';
      color = AppTokens.mutedForeground;
    }
    return Tooltip(
      message: tooltip,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10),
        height: 32,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Text(
          text,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w700,
            color: color,
          ),
        ),
      ),
    );
  }
}

class _SaleNumberSearch extends StatelessWidget {
  const _SaleNumberSearch({
    required this.controller,
    required this.isLoading,
    required this.onSearch,
  });

  final TextEditingController controller;
  final bool isLoading;
  final Future<void> Function(String saleNumber) onSearch;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: const Color(0xFFFEF2F2),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: const Color(0xFFFCA5A5)),
      ),
      child: Row(
        children: [
          const Icon(
            Icons.assignment_return_outlined,
            size: 18,
            color: Color(0xFFEF4444),
          ),
          const SizedBox(width: AppTokens.s8),
          Expanded(
            child: TextField(
              controller: controller,
              enabled: !isLoading,
              textInputAction: TextInputAction.search,
              onSubmitted: onSearch,
              decoration: const InputDecoration(
                isDense: true,
                border: InputBorder.none,
                hintText: 'Venta original: número, NCF o IMEI',
                hintStyle: TextStyle(fontSize: 13),
              ),
            ),
          ),
          IconButton(
            icon: const Icon(
              Icons.search_rounded,
              color: Color(0xFFEF4444),
              size: 20,
            ),
            tooltip: 'Cargar items de la venta',
            onPressed: isLoading ? null : () => onSearch(controller.text),
            visualDensity: VisualDensity.compact,
          ),
        ],
      ),
    );
  }
}

class _ModePill extends StatelessWidget {
  const _ModePill({
    required this.label,
    required this.icon,
    required this.color,
    required this.isActive,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final Color color;
  final bool isActive;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: isActive ? color : color.withValues(alpha: 0.18),
      borderRadius: BorderRadius.circular(24),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AppTokens.s16,
            vertical: AppTokens.s10,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 18, color: isActive ? Colors.white : color),
              const SizedBox(width: AppTokens.s8),
              Text(
                label,
                style: TextStyle(
                  color: isActive ? Colors.white : color,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ProductCard extends StatelessWidget {
  const _ProductCard({super.key, required this.product, required this.onTap});
  final SalesProduct product;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final initial = product.name.isNotEmpty
        ? product.name[0].toUpperCase()
        : '?';
    // Un servicio no tiene existencia: nunca se marca como bajo stock ni
    // muestra el badge de cantidad (saldría siempre en 0/rojo).
    final showsStock = product.tracksStock;
    final isLowStock = showsStock && product.stock <= 5;

    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      // Stack para superponer el badge de stock en la esquina superior
      // derecha sin alterar el layout interior de la tarjeta.
      child: Stack(
        fit: StackFit.expand,
        children: [
          // Tarjeta plana: borde gris visible, fondo blanco, contenido
          // centrado (inicial grande, nombre y precio).
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Colors.white,
              border: Border.all(color: const Color(0xFFCBD5E1), width: 1),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Imagen ocupa la mayor parte de la tarjeta: usa
                // AspectRatio para mantenerse cuadrada y Expanded para
                // adaptarse al alto disponible según las columnas.
                Expanded(
                  child: Center(
                    child: AspectRatio(
                      aspectRatio: 1,
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(10),
                        child: Container(
                          color: const Color(0xFFF1F5F9),
                          child:
                              product.imageUrl != null &&
                                  product.imageUrl!.trim().isNotEmpty
                              ? Image.network(
                                  product.imageUrl!,
                                  fit: BoxFit.cover,
                                  // Decodificar a tamaño de pantalla (2x
                                  // para retina). Evita gastar memoria
                                  // decodificando una imagen de 2MB para
                                  // un tile de 165 px.
                                  cacheWidth: 360,
                                  cacheHeight: 360,
                                  filterQuality: FilterQuality.medium,
                                  errorBuilder: (_, _, _) => Center(
                                    child: Text(
                                      initial,
                                      style: const TextStyle(
                                        color: Color(0xFF2563EB),
                                        fontWeight: FontWeight.w800,
                                        fontSize: 32,
                                      ),
                                    ),
                                  ),
                                )
                              : Center(
                                  child: Text(
                                    initial,
                                    style: const TextStyle(
                                      color: Color(0xFF2563EB),
                                      fontWeight: FontWeight.w800,
                                      fontSize: 32,
                                    ),
                                  ),
                                ),
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  product.name,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: Color(0xFF334155),
                    height: 1.2,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  money(product.price),
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                    color: Color(0xFF2563EB),
                  ),
                ),
                if (isLowStock) ...[
                  const SizedBox(height: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFEE2E2),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: const Text(
                      'Bajo stock',
                      style: TextStyle(
                        fontSize: 9,
                        color: Color(0xFFB91C1C),
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (showsStock)
            Positioned(
              top: 8,
              right: 8,
              child: _StockBadge(stock: product.stock),
            ),
        ],
      ),
    );
  }
}

/// Badge circular con la cantidad en existencia. Color según nivel:
///   - rojo si 0
///   - ámbar si ≤ 5
///   - verde si > 5
class _StockBadge extends StatelessWidget {
  const _StockBadge({required this.stock});

  final double stock;

  @override
  Widget build(BuildContext context) {
    final (bg, fg) = switch (stock) {
      <= 0 => (const Color(0xFFDC2626), Colors.white),
      <= 5 => (const Color(0xFFF59E0B), Colors.white),
      _ => (const Color(0xFF16A34A), Colors.white),
    };
    // Formato: entero si es redondo, una decimal si no.
    final label = stock == stock.roundToDouble()
        ? stock.toInt().toString()
        : stock.toStringAsFixed(1);

    return Container(
      constraints: const BoxConstraints(minWidth: 22, minHeight: 22),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: Colors.white, width: 1.5),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.15),
            blurRadius: 3,
            offset: const Offset(0, 1),
          ),
        ],
      ),
      child: Center(
        child: Text(
          label,
          style: TextStyle(
            color: fg,
            fontSize: 11,
            fontWeight: FontWeight.w800,
            height: 1,
          ),
        ),
      ),
    );
  }
}

/// Línea del carrito con campos editables: Precio, Cantidad, Descuento y
/// Total calculado. Cada campo es un mini-TextField. Total se actualiza al
/// salir del foco de cualquiera de los inputs.
class _CartLineTile extends ConsumerStatefulWidget {
  const _CartLineTile({
    super.key,
    required this.item,
    required this.onRemove,
    required this.onPriceChanged,
    required this.onQuantityChanged,
    required this.onDiscountChanged,
    required this.onPickImeis,
    required this.onImeiRemoved,
  });

  final SaleCartItem item;
  final VoidCallback onRemove;
  final ValueChanged<double> onPriceChanged;
  final ValueChanged<double> onQuantityChanged;
  final ValueChanged<double> onDiscountChanged;

  /// Abre el selector de IMEIs de la línea (única forma de cambiar la
  /// cantidad cuando la línea lleva equipos serializados).
  final VoidCallback onPickImeis;

  /// Quita un IMEI puntual desde su chip.
  final ValueChanged<String> onImeiRemoved;

  @override
  ConsumerState<_CartLineTile> createState() => _CartLineTileState();
}

class _CartLineTileState extends ConsumerState<_CartLineTile> {
  late final TextEditingController _priceCtrl;
  late final TextEditingController _qtyCtrl;
  late final TextEditingController _discountCtrl;

  @override
  void initState() {
    super.initState();
    _priceCtrl = TextEditingController(text: _fmtNum(widget.item.unitPrice));
    _qtyCtrl = TextEditingController(text: _fmtNum(widget.item.quantity));
    _discountCtrl = TextEditingController(
      text: _fmtNum(widget.item.discountPct),
    );
  }

  @override
  void didUpdateWidget(covariant _CartLineTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Sincronizamos los controllers cuando el padre cambia el item desde
    // afuera (ej. tier-change re-pricia, suma de cantidad por re-add, etc.).
    if (oldWidget.item.unitPrice != widget.item.unitPrice) {
      _priceCtrl.text = _fmtNum(widget.item.unitPrice);
    }
    if (oldWidget.item.quantity != widget.item.quantity) {
      _qtyCtrl.text = _fmtNum(widget.item.quantity);
    }
    if (oldWidget.item.discountPct != widget.item.discountPct) {
      _discountCtrl.text = _fmtNum(widget.item.discountPct);
    }
  }

  @override
  void dispose() {
    _priceCtrl.dispose();
    _qtyCtrl.dispose();
    _discountCtrl.dispose();
    super.dispose();
  }

  static String _fmtNum(double v) {
    if (v == v.roundToDouble()) return v.toInt().toString();
    return v.toStringAsFixed(2);
  }

  /// Devuelve el número tecleado a la cantidad real de la línea cuando el POS
  /// rechazó el cambio (p. ej. "Sin stock suficiente"): si no, el carrito
  /// muestra una cantidad que no es la que se va a facturar.
  void _resyncQty() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final actual = _fmtNum(widget.item.quantity);
      if (_qtyCtrl.text != actual) _qtyCtrl.text = actual;
    });
  }

  /// Igual que [_resyncQty] para precio y descuento: si el POS rechazó el
  /// cambio (p. ej. debajo del precio mínimo), el campo vuelve al real.
  void _resyncPriceAndDiscount() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final price = _fmtNum(widget.item.unitPrice);
      if (_priceCtrl.text != price) _priceCtrl.text = price;
      final discount = _fmtNum(widget.item.discountPct);
      if (_discountCtrl.text != discount) _discountCtrl.text = discount;
    });
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final isReturn = ref.watch(posModeProvider) == PosMode.returnMode;
    final canEditPrice = ref.watch(canEditSalePriceProvider);
    final bgColor = isReturn
        ? const Color(0xFFFEF2F2)
        : const Color(0xFFF8FAFC);

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ── Fila superior: nombre + botón quitar ──
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.product.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 13,
                        color: Color(0xFF1E293B),
                      ),
                    ),
                    Text(
                      // Un servicio no lleva existencia: en vez de "Inventario:
                      // 0" se rotula como servicio.
                      '${item.product.tracksStock ? 'Inventario: ${_fmtNum(item.product.stock)}' : 'Servicio'}'
                      '${item.product.sku != null ? '  ·  SKU: ${item.product.sku}' : ''}',
                      style: const TextStyle(
                        fontSize: 10,
                        color: Color(0xFF94A3B8),
                      ),
                    ),
                    if (item.imeis.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Wrap(
                          spacing: 4,
                          runSpacing: 4,
                          children: [
                            for (final imei in item.imeis)
                              // En devolución el chip es pulsable: quitarlo
                              // saca ese equipo de la devolución y baja la
                              // cantidad (los demás siguen con el comprador).
                              InkWell(
                                onTap: isReturn
                                    ? () => widget.onImeiRemoved(imei)
                                    : null,
                                borderRadius: BorderRadius.circular(4),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFFEFF6FF),
                                    borderRadius: BorderRadius.circular(4),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        'IMEI $imei',
                                        style: const TextStyle(
                                          fontFamily: 'monospace',
                                          fontSize: 10,
                                          color: Color(0xFF2563EB),
                                        ),
                                      ),
                                      if (isReturn) ...[
                                        const SizedBox(width: 4),
                                        const Icon(
                                          Icons.close_rounded,
                                          size: 11,
                                          color: Color(0xFF2563EB),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
              IconButton(
                onPressed: widget.onRemove,
                icon: const Icon(
                  Icons.close_rounded,
                  size: 18,
                  color: Color(0xFFF87171),
                ),
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(),
              ),
            ],
          ),
          const SizedBox(height: 8),
          // ── Fila inferior: 4 campos (Precio, Cant, Desc, Total) ──
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: _CartField(
                  label: 'Precio',
                  controller: _priceCtrl,
                  suffix: r'$',
                  // Sin `sales.edit_price` el cajero vende al precio del
                  // catálogo: ve el precio pero no lo puede sobrescribir.
                  enabled: canEditPrice,
                  onSubmit: (raw) {
                    final v = double.tryParse(raw) ?? item.unitPrice;
                    widget.onPriceChanged(v);
                    _resyncPriceAndDiscount();
                  },
                ),
              ),
              const SizedBox(width: 6),
              // Línea con IMEIs: la cantidad es igual a los equipos
              // elegidos, así que no se teclea — se abre el selector.
              if (item.imeis.isNotEmpty)
                Expanded(
                  child: _QuantityByImeiField(
                    quantity: item.quantity,
                    onTap: widget.onPickImeis,
                  ),
                )
              else
                _CartQtyStepper(
                  controller: _qtyCtrl,
                  onDecrease: () =>
                      widget.onQuantityChanged(item.quantity - 1),
                  onIncrease: () =>
                      widget.onQuantityChanged(item.quantity + 1),
                  onSubmit: (raw) {
                    final v = double.tryParse(raw) ?? item.quantity;
                    widget.onQuantityChanged(v);
                    _resyncQty();
                  },
                ),
              const SizedBox(width: 6),
              Expanded(
                child: _CartField(
                  label: 'Descuento',
                  controller: _discountCtrl,
                  suffix: '%',
                  onSubmit: (raw) {
                    final v = double.tryParse(raw) ?? item.discountPct;
                    widget.onDiscountChanged(v);
                    _resyncPriceAndDiscount();
                  },
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Total',
                      style: TextStyle(
                        fontSize: 10,
                        color: Color(0xFF64748B),
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Text(
                        money(item.lineTotal),
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w800,
                          color: isReturn
                              ? const Color(0xFFEF4444)
                              : const Color(0xFF2563EB),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Cantidad de una línea serializada: no es editable, la manda la cantidad de
/// IMEIs elegidos. Al pulsar abre el selector de equipos.
class _QuantityByImeiField extends StatelessWidget {
  const _QuantityByImeiField({required this.quantity, required this.onTap});

  final double quantity;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final label = quantity == quantity.roundToDouble()
        ? quantity.toInt().toString()
        : quantity.toStringAsFixed(2);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Cantidad',
          style: TextStyle(
            fontSize: 10,
            color: Color(0xFF64748B),
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 2),
        InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(6),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 9),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: const Color(0xFFE2E8F0)),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  label,
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const Spacer(),
                const Icon(
                  Icons.qr_code_scanner_rounded,
                  size: 14,
                  color: Color(0xFF94A3B8),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// Mini-input usado dentro de la línea del carrito (Precio / Cant / Desc).
/// Tiene label arriba y commitea el valor al perder el foco o al presionar
/// enter para que setState del padre se dispare una sola vez por edición.
class _CartField extends StatefulWidget {
  const _CartField({
    required this.label,
    required this.controller,
    required this.onSubmit,
    this.suffix,
    this.enabled = true,
  });

  final String label;
  final TextEditingController controller;
  final ValueChanged<String> onSubmit;
  final String? suffix;

  /// `false` deja el valor a la vista pero no editable (falta de permiso).
  final bool enabled;

  @override
  State<_CartField> createState() => _CartFieldState();
}

class _CartFieldState extends State<_CartField> {
  late final FocusNode _focus;

  @override
  void initState() {
    super.initState();
    _focus = FocusNode();
    _focus.addListener(_onFocus);
  }

  void _onFocus() {
    if (!_focus.hasFocus) widget.onSubmit(widget.controller.text);
  }

  @override
  void dispose() {
    _focus.removeListener(_onFocus);
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          widget.label,
          style: const TextStyle(
            fontSize: 10,
            color: Color(0xFF64748B),
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 2),
        TextField(
          controller: widget.controller,
          focusNode: _focus,
          enabled: widget.enabled,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          textAlignVertical: TextAlignVertical.center,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: widget.enabled ? null : const Color(0xFF64748B),
          ),
          onSubmitted: widget.onSubmit,
          decoration: InputDecoration(
            isDense: true,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 6,
              vertical: 8,
            ),
            suffixText: widget.suffix,
            suffixStyle: const TextStyle(
              fontSize: 11,
              color: Color(0xFF94A3B8),
            ),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(6),
              borderSide: const BorderSide(color: Color(0xFFE2E8F0)),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(6),
              borderSide: const BorderSide(color: Color(0xFFE2E8F0)),
            ),
            disabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(6),
              borderSide: const BorderSide(color: Color(0xFFE2E8F0)),
            ),
            filled: true,
            fillColor: widget.enabled ? Colors.white : const Color(0xFFF1F5F9),
          ),
        ),
      ],
    );
  }
}

/// Cantidad de una línea del carrito: botones − / + con el número al centro,
/// igual que en cotizaciones. El número también se puede teclear, que es lo
/// único práctico cuando se venden decenas de unidades de un mismo artículo.
class _CartQtyStepper extends StatefulWidget {
  const _CartQtyStepper({
    required this.controller,
    required this.onDecrease,
    required this.onIncrease,
    required this.onSubmit,
  });

  final TextEditingController controller;
  final VoidCallback onDecrease;
  final VoidCallback onIncrease;
  final ValueChanged<String> onSubmit;

  @override
  State<_CartQtyStepper> createState() => _CartQtyStepperState();
}

class _CartQtyStepperState extends State<_CartQtyStepper> {
  late final FocusNode _focus;

  @override
  void initState() {
    super.initState();
    _focus = FocusNode();
    _focus.addListener(_onFocus);
  }

  void _onFocus() {
    if (_focus.hasFocus) {
      // Entrar al campo selecciona el valor: teclear reemplaza en vez de
      // quedar "112" al escribir un 12 sobre un 1.
      widget.controller.selection = TextSelection(
        baseOffset: 0,
        extentOffset: widget.controller.text.length,
      );
    } else {
      widget.onSubmit(widget.controller.text);
    }
  }

  @override
  void dispose() {
    _focus.removeListener(_onFocus);
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Cantidad',
          style: TextStyle(
            fontSize: 10,
            color: Color(0xFF64748B),
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 2),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _QtyStepBtn(icon: Icons.remove, onTap: widget.onDecrease),
            SizedBox(
              width: 38,
              child: TextField(
                controller: widget.controller,
                focusNode: _focus,
                textAlign: TextAlign.center,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.bold,
                ),
                onSubmitted: widget.onSubmit,
                decoration: const InputDecoration(
                  isDense: true,
                  contentPadding: EdgeInsets.symmetric(vertical: 6),
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                ),
              ),
            ),
            _QtyStepBtn(icon: Icons.add, onTap: widget.onIncrease),
          ],
        ),
      ],
    );
  }
}

/// Botón cuadrado de − / + del stepper de cantidad.
class _QtyStepBtn extends StatelessWidget {
  const _QtyStepBtn({required this.icon, required this.onTap});

  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(6),
      child: Container(
        width: 26,
        height: 30,
        decoration: BoxDecoration(
          color: Colors.white,
          border: Border.all(color: const Color(0xFFE2E8F0)),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Icon(icon, size: 15, color: const Color(0xFF64748B)),
      ),
    );
  }
}

/// Chip mostrando la caja sobre la que el cajero está vendiendo y un botón
/// para cerrarla. Se oculta si todavía no hay sesión / caja resueltas
/// (provider en loading o sin caja asociada — p.ej. sesiones legacy).
class _ActiveCashRegisterChip extends ConsumerWidget {
  const _ActiveCashRegisterChip();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final nameAsync = ref.watch(currentOpenCashRegisterNameProvider);
    final name = nameAsync.valueOrNull;
    if (name == null || name.isEmpty) return const SizedBox.shrink();

    return Container(
      margin: const EdgeInsets.only(left: 12),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: const Color(0xFFEFF6FF),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: const Color(0xFFBFDBFE)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.point_of_sale, size: 16, color: Color(0xFF1D4ED8)),
          const SizedBox(width: 6),
          Text(
            'Caja: $name',
            style: const TextStyle(
              fontWeight: FontWeight.w700,
              fontSize: 13,
              color: Color(0xFF1D4ED8),
            ),
          ),
          const SizedBox(width: 10),
          // Cambiar de caja (volver al picker sin cerrar).
          InkWell(
            onTap: () {
              ref.read(activeCashSessionIdProvider.notifier).state = null;
              ref.invalidate(myOpenCashSessionsProvider);
            },
            borderRadius: BorderRadius.circular(999),
            child: const Padding(
              padding: EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.arrow_back_rounded,
                    size: 16,
                    color: Color(0xFF1D4ED8),
                  ),
                  SizedBox(width: 4),
                  Text(
                    'Cambiar',
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 12,
                      color: Color(0xFF1D4ED8),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Buscador de cliente que combina input por nombre + dropdown completo.
/// Cuando el campo está vacío o muestra el cliente actual, al hacer focus
/// se abre la lista completa (incluyendo "Cliente General"). Al escribir,
/// filtra in-memory por subcadena en el nombre.
class _ClientSearchField extends StatefulWidget {
  const _ClientSearchField({
    required this.currentId,
    required this.clients,
    required this.onChanged,
  });

  final String? currentId;
  final List<SalesClient> clients;
  final ValueChanged<String?> onChanged;

  @override
  State<_ClientSearchField> createState() => _ClientSearchFieldState();
}

class _ClientSearchFieldState extends State<_ClientSearchField> {
  static const _generalLabel = 'Cliente General (Contado)';

  final _textController = TextEditingController();
  final _focusNode = FocusNode();

  @override
  void initState() {
    super.initState();
    _textController.text = _labelForId(widget.currentId);
  }

  @override
  void didUpdateWidget(_ClientSearchField old) {
    super.didUpdateWidget(old);
    // Si el clientId cambió por código externo (ej. limpiar carrito,
    // cargar venta para devolución), sincronizar el texto — pero solo
    // si el campo no está enfocado para no pisar lo que el usuario
    // está escribiendo.
    if (old.currentId != widget.currentId && !_focusNode.hasFocus) {
      _textController.text = _labelForId(widget.currentId);
    }
  }

  @override
  void dispose() {
    _textController.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  String _labelForId(String? id) {
    if (id == null) return _generalLabel;
    for (final c in widget.clients) {
      if (c.id == id) return c.fullName;
    }
    return _generalLabel;
  }

  @override
  Widget build(BuildContext context) {
    return RawAutocomplete<_ClientOption>(
      textEditingController: _textController,
      focusNode: _focusNode,
      displayStringForOption: (o) => o.label,
      optionsBuilder: (textValue) {
        final all = <_ClientOption>[
          const _ClientOption(id: null, label: _generalLabel),
          for (final c in widget.clients)
            _ClientOption(id: c.id, label: c.fullName),
        ];
        final q = textValue.text.trim().toLowerCase();
        // Si el campo está vacío o todavía muestra el label actual,
        // mostramos todos los clientes (modo "dropdown").
        if (q.isEmpty || q == _labelForId(widget.currentId).toLowerCase()) {
          return all;
        }
        return all
            .where((o) => o.label.toLowerCase().contains(q))
            .toList(growable: false);
      },
      onSelected: (option) {
        widget.onChanged(option.id);
        _textController.text = option.label;
        _focusNode.unfocus();
      },
      fieldViewBuilder: (context, controller, focusNode, onSubmitted) {
        return Container(
          decoration: BoxDecoration(
            color: const Color(0xFFF8FAFC),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: const Color(0xFFE2E8F0)),
          ),
          child: TextField(
            controller: controller,
            focusNode: focusNode,
            style: const TextStyle(fontSize: 13),
            onTap: () => controller.selection = TextSelection(
              baseOffset: 0,
              extentOffset: controller.text.length,
            ),
            decoration: InputDecoration(
              isDense: true,
              hintText: 'Buscar cliente por nombre',
              hintStyle: const TextStyle(
                fontSize: 13,
                color: Color(0xFF94A3B8),
              ),
              prefixIcon: const Icon(
                Icons.person_search_rounded,
                size: 18,
                color: Color(0xFF64748B),
              ),
              suffixIcon: widget.currentId != null
                  ? IconButton(
                      icon: const Icon(Icons.close, size: 16),
                      tooltip: 'Volver a Cliente General',
                      splashRadius: 14,
                      onPressed: () {
                        widget.onChanged(null);
                        _textController.text = _generalLabel;
                        _focusNode.unfocus();
                      },
                    )
                  : const Icon(Icons.arrow_drop_down, color: Color(0xFF64748B)),
              border: InputBorder.none,
              contentPadding: const EdgeInsets.symmetric(vertical: 12),
            ),
          ),
        );
      },
      optionsViewBuilder: (context, onSelected, options) {
        return Align(
          alignment: Alignment.topLeft,
          child: Material(
            elevation: 4,
            borderRadius: BorderRadius.circular(8),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 280, maxWidth: 420),
              child: ListView.builder(
                shrinkWrap: true,
                padding: EdgeInsets.zero,
                itemCount: options.length,
                itemBuilder: (ctx, i) {
                  final o = options.elementAt(i);
                  final selected = o.id == widget.currentId;
                  return ListTile(
                    dense: true,
                    visualDensity: VisualDensity.compact,
                    selected: selected,
                    selectedTileColor: const Color(0xFFEFF6FF),
                    leading: Icon(
                      o.id == null
                          ? Icons.person_outline
                          : Icons.person_rounded,
                      size: 18,
                      color: selected
                          ? const Color(0xFF1D4ED8)
                          : const Color(0xFF64748B),
                    ),
                    title: Text(
                      o.label,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: selected
                            ? FontWeight.w700
                            : FontWeight.w500,
                      ),
                    ),
                    trailing: selected
                        ? const Icon(
                            Icons.check_rounded,
                            size: 16,
                            color: Color(0xFF1D4ED8),
                          )
                        : null,
                    onTap: () => onSelected(o),
                  );
                },
              ),
            ),
          ),
        );
      },
    );
  }
}

class _ClientOption {
  const _ClientOption({required this.id, required this.label});
  final String? id;
  final String label;
}

/// Selector de nivel de precio del POS. Lista los niveles con nombre en
/// `app_settings.sale_price_types` ("mayorista", "menorista", …) más la opción
/// por defecto. Al elegir uno, el carrito se reprecia con el precio de ese
/// nivel del producto, sin importar qué cliente esté seleccionado.
///
/// Si el catálogo no tiene ningún nivel configurado no se muestra nada: sería
/// un desplegable con una sola opción.
class _PriceTierSelector extends StatelessWidget {
  const _PriceTierSelector({
    required this.tiers,
    required this.selected,
    required this.clientTierLabel,
    required this.onChanged,
  });

  final List<MapEntry<String, String>> tiers;

  /// Nivel elegido a mano. Null = "por defecto" (el del cliente, o el precio
  /// base si el cliente no tiene ninguno).
  final String? selected;

  /// Nivel que trae el cliente, para rotular la opción por defecto.
  final String? clientTierLabel;

  final ValueChanged<String?> onChanged;

  @override
  Widget build(BuildContext context) {
    if (tiers.isEmpty) return const SizedBox.shrink();

    final defaultLabel = clientTierLabel == null
        ? 'Precio: por defecto'
        : 'Precio: $clientTierLabel (cliente)';

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10),
      height: 32,
      margin: const EdgeInsets.only(left: 8),
      decoration: BoxDecoration(
        color: selected == null
            ? const Color(0xFFF1F5F9)
            : AppTokens.primary.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(8),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String?>(
          value: selected,
          isDense: true,
          icon: const Icon(Icons.keyboard_arrow_down_rounded, size: 18),
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: selected == null
                ? const Color(0xFF475569)
                : AppTokens.primary,
          ),
          items: [
            DropdownMenuItem<String?>(
              value: null,
              child: Text(defaultLabel),
            ),
            for (final tier in tiers)
              DropdownMenuItem<String?>(
                value: tier.key,
                child: Text('Precio: ${tier.value}'),
              ),
          ],
          onChanged: onChanged,
        ),
      ),
    );
  }
}
