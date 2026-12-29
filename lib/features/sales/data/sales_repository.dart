import 'dart:io' show HttpClient;

import 'package:flutter/foundation.dart' show debugPrint, kIsWeb;
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/supabase/incremental_rows.dart';
import '../../../shared/services/staff_names.dart';
import '../../../shared/tax/itbis_mode.dart';
import '../../fiscal_documents/data/fiscal_documents_repository.dart';
import '../../printing/data/printing.dart';
import '../domain/sale_checkout_service.dart';

/// SKU del producto que lleva el recargo por pago con tarjeta (migración 114).
/// El POS lo agrega solo al cobrar; no se ofrece en el catálogo.
const kCardSurchargeSku = 'RECARGO-TARJETA';

class SalesProduct {
  SalesProduct({
    required this.id,
    required this.name,
    required this.price,
    required this.cost,
    required this.taxRate,
    required this.stock,
    required this.isActive,
    this.sku,
    this.barcode,
    this.categoryId,
    this.categoryName,
    this.priceTier1,
    this.priceTier2,
    this.priceTier3,
    this.priceTier4,
    this.priceTier5,
    this.priceTier6,
    this.priceTier7,
    this.priceTier8,
    this.priceTier9,
    this.priceTier10,
    this.imageUrl,
    this.priceIncludesTax = false,
    this.isService = false,
    this.trackInventory = true,
    this.isTaxExempt = false,
    this.imeis = const <String>[],
    this.itbisMode = ItbisMode.regular,
    this.unitName,
  });

  /// Unidad de venta (`products.sale_unit`): columna "Unidad" de la factura.
  final String? unitName;

  final String id;
  final String name;
  final String? sku;
  final String? barcode;
  final String? categoryId;
  final String? categoryName;
  final double price;
  final double cost;

  /// En norma 07-2007 es la tasa efectiva (1.8): la que cobra el RPC.
  final double taxRate;

  /// `products.itbis_mode`; solo para rotular la factura.
  final String itbisMode;

  bool get isItbisNorma0707 => itbisMode == ItbisMode.norma0707;
  final double stock;
  final bool isActive;

  /// Si true, `price` YA trae el ITBIS adentro: al vender, el total de línea
  /// es exacto (precio × cantidad) y el impuesto se EXTRAE con
  /// `total × tasa/(100+tasa)`. Si false (histórico), el impuesto va encima.
  final bool priceIncludesTax;
  final double? priceTier1;
  final double? priceTier2;
  final double? priceTier3;
  final double? priceTier4;
  final double? priceTier5;
  final double? priceTier6;
  final double? priceTier7;
  final double? priceTier8;
  final double? priceTier9;
  final double? priceTier10;
  final String? imageUrl;

  /// Producto de servicio (mano de obra, instalación): no es una existencia
  /// física, así que no mueve inventario ni se muestra con existencia.
  final bool isService;

  /// Si el producto controla existencias. Default true; la migración 68 lo
  /// apaga para todos los servicios.
  final bool trackInventory;

  /// Verdadero solo cuando el producto realmente controla existencias. Es la
  /// condición que debe usarse en el POS para validar/mostrar stock.
  bool get tracksStock => !isService && trackInventory;

  /// Espeja `products.is_tax_exempt`. Manda sobre `taxRate`: el formulario de
  /// inventario deja marcar "Exento de ITBIS" sin poner la tasa en 0.
  final bool isTaxExempt;

  /// Tasa de ITBIS que realmente se cobra. Es la MISMA regla del RPC
  /// (`case when p.is_tax_exempt then 0 else p.tax_rate end`): usarla en el
  /// POS es lo que evita que la pantalla cobre un impuesto que el backend no
  /// guarda.
  double get effectiveTaxRate => isTaxExempt ? 0 : taxRate;

  /// IMEIs disponibles del producto (celulares/dispositivos serializados).
  final List<String> imeis;

  /// Si el producto maneja IMEI (tiene al menos uno registrado).
  bool get hasImeis => imeis.isNotEmpty;

  /// Devuelve el precio efectivo según el tier del cliente.
  /// `tier`: 'retail' | 'tier_1'..'tier_10' | null.
  /// Si el tier no tiene precio configurado, cae al precio base.
  /// Precio más bajo al que se puede vender sin permiso especial: el menor
  /// entre el precio base y los niveles cargados (ignora los vacíos o en 0).
  /// Ej.: base 600, nivel 1 550, nivel 2 500 → 500.
  double get minimumPrice {
    var min = price;
    for (final tier in [
      priceTier1, priceTier2, priceTier3, priceTier4, priceTier5,
      priceTier6, priceTier7, priceTier8, priceTier9, priceTier10,
    ]) {
      if (tier != null && tier > 0 && tier < min) min = tier;
    }
    return min;
  }

  double priceFor(String? tier) {
    switch ((tier ?? 'retail').toLowerCase()) {
      case 'tier_1':
        return priceTier1 ?? price;
      case 'tier_2':
        return priceTier2 ?? price;
      case 'tier_3':
        return priceTier3 ?? price;
      case 'tier_4':
        return priceTier4 ?? price;
      case 'tier_5':
        return priceTier5 ?? price;
      case 'tier_6':
        return priceTier6 ?? price;
      case 'tier_7':
        return priceTier7 ?? price;
      case 'tier_8':
        return priceTier8 ?? price;
      case 'tier_9':
        return priceTier9 ?? price;
      case 'tier_10':
        return priceTier10 ?? price;
      default:
        return price;
    }
  }

  factory SalesProduct.fromMap(
    Map<String, dynamic> map,
    Map<String, String> categoryNames,
  ) {
    final categoryId = map['category_id']?.toString();

    double? optionalDouble(dynamic v) {
      if (v == null) return null;
      if (v is double) return v;
      if (v is int) return v.toDouble();
      return double.tryParse(v.toString());
    }

    return SalesProduct(
      id: (map['id'] ?? '').toString(),
      name: (map['name'] ?? '').toString(),
      sku: map['sku']?.toString(),
      barcode: map['barcode']?.toString(),
      categoryId: categoryId,
      categoryName: categoryId == null ? null : categoryNames[categoryId],
      price: _toDouble(map['price']),
      cost: _toDouble(map['cost']),
      taxRate: _toDouble(map['tax_rate']),
      stock: _toDouble(map['stock']),
      isActive: map['is_active'] == true,
      priceTier1: optionalDouble(map['price_tier_1']),
      priceTier2: optionalDouble(map['price_tier_2']),
      priceTier3: optionalDouble(map['price_tier_3']),
      priceTier4: optionalDouble(map['price_tier_4']),
      priceTier5: optionalDouble(map['price_tier_5']),
      priceTier6: optionalDouble(map['price_tier_6']),
      priceTier7: optionalDouble(map['price_tier_7']),
      priceTier8: optionalDouble(map['price_tier_8']),
      priceTier9: optionalDouble(map['price_tier_9']),
      priceTier10: optionalDouble(map['price_tier_10']),
      imageUrl: map['image_url']?.toString(),
      priceIncludesTax: map['price_includes_tax'] == true,
      isTaxExempt: map['is_tax_exempt'] == true,
      isService: map['is_service'] == true,
      // Default true: si la columna no viene (o es null) el producto controla
      // existencias como siempre.
      trackInventory: map['track_inventory'] != false,
      itbisMode: normalizeItbisMode(map['itbis_mode']?.toString()),
      unitName: _nullIfEmpty((map['sale_unit'] ?? map['unit'])?.toString()),
      imeis: map['imeis'] is List
          ? (map['imeis'] as List)
              .map((e) => e.toString())
              .where((e) => e.trim().isNotEmpty)
              .toList(growable: false)
          : const <String>[],
    );
  }
}

class SalesCategory {
  SalesCategory({required this.id, required this.name});

  final String id;
  final String name;

  factory SalesCategory.fromMap(Map<String, dynamic> map) {
    return SalesCategory(
      id: (map['id'] ?? '').toString(),
      name: (map['name'] ?? '').toString(),
    );
  }
}

class SalesClient {
  SalesClient({
    required this.id,
    required this.fullName,
    this.priceTier = 'retail',
    this.documentNumber,
    this.legalName,
  });

  final String id;
  final String fullName;

  /// 'retail' | 'tier_1' | 'tier_2' | 'tier_3'.
  final String priceTier;

  /// RNC/cédula del cliente. Requerido para comprobantes fiscales
  /// (≠ consumidor final). Null/vacío si no se registró.
  final String? documentNumber;

  /// Razón social. Cae a [fullName] cuando se usa para fines fiscales.
  final String? legalName;

  /// Tiene los datos mínimos para emitir un comprobante fiscal (crédito
  /// fiscal, gubernamental, etc.): RNC/cédula presente. El nombre siempre
  /// existe vía [fullName]. Refleja la regla del trigger SQL
  /// `tg_sales_assert_fiscal_client`.
  bool get hasFiscalData =>
      (documentNumber != null && documentNumber!.trim().isNotEmpty);

  factory SalesClient.fromMap(Map<String, dynamic> map) {
    String? nz(dynamic v) {
      final s = v?.toString().trim() ?? '';
      return s.isEmpty ? null : s;
    }

    return SalesClient(
      id: (map['id'] ?? '').toString(),
      fullName: (map['full_name'] ?? '').toString(),
      priceTier: (map['price_tier'] ?? 'retail').toString(),
      documentNumber: nz(map['document_number']),
      legalName: nz(map['legal_name']),
    );
  }
}

class SaleCartItem {
  SaleCartItem({
    required this.product,
    required this.quantity,
    double? unitPrice,
    this.discountPct = 0,
    this.imeis = const <String>[],
  }) : unitPrice = unitPrice ?? product.price;

  final SalesProduct product;
  final double quantity;

  /// Precio aplicado a esta línea. Por defecto = `product.price`; cuando hay
  /// un cliente con tier asignado, el POS lo setea con `priceFor(tier)`.
  final double unitPrice;

  /// Descuento porcentual aplicado a esta línea (0-100). 0 = sin descuento.
  final double discountPct;

  /// IMEIs seleccionados para esta línea (celulares). Si no está vacío, la
  /// cantidad de la línea corresponde a la cantidad de IMEIs.
  final List<String> imeis;

  /// Tasa de ITBIS que se cobra en esta línea: 0 si el producto está exento,
  /// igual que el RPC. Es la que debe usar cualquier cálculo o pantalla del
  /// POS; usar `product.taxRate` a secas cobra impuesto que el backend no
  /// registra.
  double get taxRate => product.effectiveTaxRate;

  // Toda la aritmética va en CENTAVOS ENTEROS (ver sale_checkout_service):
  // es la única forma de que la pantalla dé exactamente lo mismo que el
  // `numeric` de Postgres. De estos getters sale el total que ve el cajero y
  // el monto que se manda como pagos: si difieren del RPC aunque sea un
  // centavo, el pago dividido rebota o la caja queda descuadrada.

  double get lineGrossCents => grossCents(quantity, unitPrice);

  double get lineDiscountCents => (lineGrossCents * (discountPct / 100))
      .roundToDouble()
      .clamp(0, lineGrossCents)
      .toDouble();

  /// Bruto después de descuento. Con precio exclusivo es la base imponible;
  /// con precio ITBIS-incluido es el TOTAL a cobrar de la línea.
  double get _lineNetCents => lineGrossCents - lineDiscountCents;

  bool get _taxIncluded => product.priceIncludesTax && taxRate > 0;

  /// ITBIS de la línea. Exclusivo: se agrega encima (base × t/100).
  /// Incluido: se EXTRAE del monto cobrado (neto × t/(100+t)), así el total
  /// queda exacto (100.00 sigue siendo 100.00).
  double get lineTaxCents =>
      taxCents(_lineNetCents, taxRate, inclusive: _taxIncluded);

  double get lineSubtotalCents =>
      _taxIncluded ? _lineNetCents - lineTaxCents : _lineNetCents;

  double get lineTotalCents =>
      _taxIncluded ? _lineNetCents : _lineNetCents + lineTaxCents;

  /// Monto bruto antes de descuento: cantidad × precio unitario.
  double get lineGross => fromCents(lineGrossCents);

  /// Monto del descuento aplicado.
  double get lineDiscount => fromCents(lineDiscountCents);

  double get lineTax => fromCents(lineTaxCents);

  /// Base imponible de la línea (lo que factura sin ITBIS).
  double get lineSubtotal => fromCents(lineSubtotalCents);

  double get lineTotal => fromCents(lineTotalCents);
}

/// Una línea de pago para ventas con pago mixto (varios métodos que suman el
/// total). `method` es un valor del enum payment_method
/// (cash | card | transfer | mobile | other).
class SalePaymentLine {
  const SalePaymentLine({required this.method, required this.amount});

  final String method;
  final double amount;

  Map<String, dynamic> toJson() => {'method': method, 'amount': amount};
}

/// Proyecto, Localización y Concepto de la factura A4 clásica
/// (`sales.invoice_project`, `invoice_location`, `invoice_concept`; migración
/// 109). Se escriben aparte de la RPC de cobro, que es compartida con
/// shop-plus y no los conoce.
class SaleInvoiceDetails {
  const SaleInvoiceDetails({
    this.project = '',
    this.location = '',
    this.concept = '',
  });

  factory SaleInvoiceDetails.fromSaleRow(Map<String, dynamic> row) =>
      SaleInvoiceDetails(
        project: (row['invoice_project'] ?? '').toString(),
        location: (row['invoice_location'] ?? '').toString(),
        concept: (row['invoice_concept'] ?? '').toString(),
      );

  final String project;
  final String location;
  final String concept;

  bool get isEmpty =>
      project.trim().isEmpty &&
      location.trim().isEmpty &&
      concept.trim().isEmpty;

  Map<String, dynamic> toSalesColumns() => {
        'invoice_project': _blankToNull(project),
        'invoice_location': _blankToNull(location),
        'invoice_concept': _blankToNull(concept),
      };

  static String? _blankToNull(String value) {
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }
}

/// Empleado que se puede elegir como vendedor en el POS.
class SaleSeller {
  const SaleSeller({required this.id, required this.name});

  final String id;
  final String name;
}

class SaleCheckoutInput {
  SaleCheckoutInput({
    required this.items,
    required this.receiptType,
    required this.asCredit,
    this.paymentMethod,
    this.payments = const <SalePaymentLine>[],
    this.changeAmount = 0,
    this.clientId,
    this.notes,
    this.disallowNoStock = false,
    this.customerRequiredForSale = false,
    this.creditAllowSales = true,
    this.creditDueDays,
    this.cashSessionId,
    this.holdSaleIdToComplete,
    this.invoiceDetails = const SaleInvoiceDetails(),
    this.sellerId,
  });

  final List<SaleCartItem> items;
  final String receiptType;
  final bool asCredit;
  final String? paymentMethod;

  /// Vendedor elegido en el POS (`sales.seller_id`). Null = no se eligió y la
  /// venta queda del cajero, como siempre.
  final String? sellerId;

  /// Datos de la factura clásica. Vacíos = no se escribe nada.
  final SaleInvoiceDetails invoiceDetails;

  /// Pago mixto: una o más líneas {método, monto}. Si está vacío, se usa
  /// `paymentMethod` por el total (flujo de pago único anterior).
  final List<SalePaymentLine> payments;

  /// Monto pagado de más (cambio a devolver en efectivo). Cuando es > 0, el
  /// repositorio fuerza el registro por líneas (`p_payments`) aunque haya un
  /// solo método: así el backend guarda `sales.change_amount` y la caja
  /// descuenta ese efectivo que el cajero sacó para devolver/dar de propina,
  /// sin importar si la venta se facturó en efectivo, tarjeta o transferencia.
  final double changeAmount;

  final String? clientId;
  final String? notes;

  /// app_settings.inv_disallow_no_stock
  final bool disallowNoStock;

  /// app_settings.customer_required_for_sale
  final bool customerRequiredForSale;

  /// app_settings.credit_allow_sales
  final bool creditAllowSales;

  /// Override del plazo de crédito en días para esta venta. Si `null`, el
  /// backend usa `app_settings.credit_default_days`. Solo aplica si `asCredit`.
  final int? creditDueDays;

  /// Sesión de caja explícita sobre la que registrar la venta. Cuando el
  /// usuario tiene varias cajas abiertas (migration 42), el cliente
  /// manda la sesión activa. Si es null, el RPC usa la más reciente.
  final String? cashSessionId;

  /// Id de la cuenta GUARDADA (venta `pending`) que esta venta completa. Cuando
  /// no es null, el backend la ABSORBE: reusa su mismo número, libera su stock
  /// reservado y la reemplaza por esta venta real, todo en una transacción. Así
  /// la cuenta reabierta conserva su número original al cobrarse.
  final String? holdSaleIdToComplete;
}

class SaleCheckoutResult {
  SaleCheckoutResult({
    required this.saleId,
    required this.saleNumber,
    required this.receiptType,
    required this.status,
    required this.subtotal,
    required this.taxAmount,
    required this.totalAmount,
    required this.paidAmount,
    required this.balanceDue,
    required this.itemsCount,
    this.cashSessionId,
    this.ncf,
    this.preparedPrintJob,
  });

  final String saleId;
  final String saleNumber;
  final String receiptType;
  final String status;
  final double subtotal;
  final double taxAmount;
  final double totalAmount;
  final double paidAmount;
  final double balanceDue;
  final int itemsCount;
  final String? cashSessionId;

  /// NCF asignado a la venta (lo pone el trigger SQL al emitirla). Null si la
  /// venta no llevó comprobante (p. ej. faltó secuencia) o no aplica.
  final String? ncf;

  final PreparedPrintJobData? preparedPrintJob;
}

class SalesRepository {
  SalesRepository(this._client);

  final SupabaseClient _client;

  /// Catálogo del POS en memoria: tras la primera carga solo baja lo que
  /// cambió (ver [IncrementalRows]).
  final IncrementalRows _catalog = IncrementalRows('products');
  static const SalePrintJobPreparationService _salePrintPreparationService =
      SalePrintJobPreparationService();
  static const SaleCheckoutService _saleCheckoutService = SaleCheckoutService();

  Future<List<SalesCategory>> fetchCategories() async {
    final branchId = await _currentBranchId();
    if (branchId == null) return const [];

    final rows = await _client
        .from('product_categories')
        .select('id, name')
        .eq('branch_id', branchId)
        .eq('is_active', true)
        .order('name');

    return rows
        .map(
          (item) =>
              SalesCategory.fromMap(Map<String, dynamic>.from(item as Map)),
        )
        .toList(growable: false);
  }

  Future<List<SalesProduct>> fetchProducts() async {
    final branchId = await _currentBranchId();
    if (branchId == null) return const [];

    final categories = await fetchCategories();
    final categoryNames = <String, String>{
      for (final category in categories) category.id: category.name,
    };

    const columns =
        'id, name, sku, barcode, category_id, price, cost, tax_rate, stock, '
        'is_active, price_includes_tax, is_tax_exempt, is_service, '
        'track_inventory, itbis_mode, sale_unit, '
        'price_tier_1, price_tier_2, price_tier_3, '
        'price_tier_4, price_tier_5, price_tier_6, price_tier_7, '
        'price_tier_8, price_tier_9, price_tier_10, image_url, imeis, '
        'updated_at';
    final rows = await _catalog.load(
      scope: branchId,
      fetchAll: () => fetchAllById(
        () => _client
            .from('products')
            .select(columns)
            .eq('branch_id', branchId)
            .eq('is_active', true),
      ),
      // Sin filtrar por activo: los desactivados tienen que llegar para
      // sacarlos del POS.
      fetchChanged: (since) => fetchAllById(
        () => _client
            .from('products')
            .select(columns)
            .eq('branch_id', branchId)
            .gte('updated_at', since.toUtc().toIso8601String()),
      ),
      keep: (row) => row['is_active'] == true,
    );

    final products = rows
        .map((item) => SalesProduct.fromMap(item, categoryNames))
        .toList(growable: false);
    products.sort((a, b) => compareNamesLikeCatalog(a.name, b.name));
    return products;
  }

  /// Línea "Recargo por uso de tarjeta (5%)" por [amount]. Su producto
  /// (SKU [kCardSurchargeSku]) lo busca o lo crea la base en la sucursal
  /// actual (`ensure_card_surcharge_product`, migración 114): exento de
  /// ITBIS desde la 115, y si el dueño le pone ITBIS va incluido, así que la
  /// línea suma exactamente [amount] al total.
  Future<SaleCartItem> cardSurchargeLine({
    required double amount,
    required double rate,
  }) async {
    final row = Map<String, dynamic>.from(
      await _client.rpc('ensure_card_surcharge_product') as Map,
    );
    final name = '${row['name']} (${CardSurcharge.rateLabel(rate)}%)';
    return SaleCartItem(
      product: SalesProduct.fromMap({...row, 'name': name}, const {}),
      quantity: 1,
      unitPrice: amount,
    );
  }

  Future<List<SalesClient>> fetchClients() async {
    final branchId = await _currentBranchId();
    if (branchId == null) return const [];

    final rows = await _client
        .from('clients')
        .select('id, full_name, legal_name, document_number, price_tier')
        .eq('branch_id', branchId)
        .eq('is_active', true)
        .order('full_name');

    return rows
        .map(
          (item) => SalesClient.fromMap(Map<String, dynamic>.from(item as Map)),
        )
        .toList(growable: false);
  }

  /// Empleados activos de la sucursal para elegir el vendedor en el POS
  /// (RPC `branch_sellers`, migración 118). Sin la migración devuelve una
  /// lista vacía: el selector no ofrece a nadie y la venta queda del cajero.
  Future<List<SaleSeller>> fetchBranchSellers() async {
    try {
      final rows = await _client.rpc('branch_sellers') as List<dynamic>;
      return [
        for (final raw in rows)
          if ((raw as Map)['id'] != null)
            SaleSeller(
              id: raw['id'].toString(),
              name: (raw['full_name'] ?? '').toString().trim(),
            ),
      ];
    } on PostgrestException {
      return const [];
    }
  }

  /// Saldo a favor del cliente por notas de crédito (`clients.credit_balance`,
  /// migración 98). Se lee aparte y fresco, no con [fetchClients]: otra caja
  /// pudo haberlo usado, y sin la migración la columna no existe y la lista
  /// de clientes se caería. En ese caso devuelve 0.
  Future<double> fetchClientCreditBalance(String clientId) async {
    try {
      final rows = await _client
          .from('clients')
          .select('credit_balance')
          .eq('id', clientId)
          .limit(1);
      if (rows.isEmpty) return 0;
      return _toDouble((rows.first as Map)['credit_balance']);
    } on PostgrestException {
      return 0;
    }
  }

  /// ¿La sucursal puede sacar un B04 ahora? Secuencia de nota de crédito
  /// serie B activa, vigente y con números. Sin ella la devolución de una
  /// factura con NCF queda sin nota de crédito (migración 124).
  Future<bool> b04SequenceAvailable() async {
    final branchId = await _currentBranchId();
    if (branchId == null) return false;
    final rows = await _client
        .from('vw_ncf_stock')
        .select('prefix, remaining, is_expired, status')
        .eq('branch_id', branchId)
        .eq('receipt_type', 'credit_note')
        .eq('is_active', true);
    return rows.any((raw) {
      final row = Map<String, dynamic>.from(raw as Map);
      final remaining = row['remaining'];
      return (row['prefix'] ?? '').toString().toUpperCase().startsWith('B04') &&
          row['is_expired'] != true &&
          (row['status'] ?? 'active') == 'active' &&
          (remaining == null || (remaining as num) > 0);
    });
  }

  /// Si la base ya tiene el saldo a favor (migración 98). Sin ella, una
  /// devolución con nota de crédito no le dejaría saldo al cliente.
  Future<bool> creditNotesReady() async {
    try {
      await _client.from('client_credit_movements').select('id').limit(1);
      return true;
    } on PostgrestException {
      return false;
    }
  }

  Future<SaleCheckoutResult> checkoutSale(SaleCheckoutInput input) async {
    final branchId = await _currentBranchId();
    if (branchId == null) {
      throw Exception('No hay sucursal asignada para este usuario.');
    }

    final userId = _client.auth.currentUser?.id;
    if (userId == null) {
      throw Exception('La sesión no es válida. Inicia sesión de nuevo.');
    }

    final normalizedCheckout = _saleCheckoutService.normalize(
      SaleCheckoutServiceInput(
        items: input.items
            .map(
              (item) => SaleCheckoutSourceItem(
                product: SaleCheckoutSourceProduct(
                  id: item.product.id,
                  name: item.product.name,
                  // unitPrice ya respeta el tier del cliente si aplica
                  price: item.unitPrice,
                  taxRate: item.product.taxRate,
                  // El exento manda sobre la tasa: el RPC cobra 0 aunque el
                  // producto tenga tax_rate 18 en el catálogo.
                  isTaxExempt: item.product.isTaxExempt,
                  stock: item.product.stock,
                  isActive: item.product.isActive,
                  priceIncludesTax: item.product.priceIncludesTax,
                  tracksStock: item.product.tracksStock,
                ),
                quantity: item.quantity,
                // El descuento viaja como MONTO hasta el RPC; si se quedara
                // en el cliente la venta se registraría al precio bruto.
                discountAmount: item.lineDiscount,
                imeis: item.imeis,
              ),
            )
            .toList(growable: false),
        receiptType: input.receiptType,
        asCredit: input.asCredit,
        paymentMethod: input.paymentMethod,
        clientId: _nullIfEmpty(input.clientId),
        notes: input.notes,
        disallowNoStock: input.disallowNoStock,
        customerRequiredForSale: input.customerRequiredForSale,
        creditAllowSales: input.creditAllowSales,
      ),
    );

    final params = <String, dynamic>{
      'p_items': normalizedCheckout.toRpcItems(),
      'p_receipt_type': normalizedCheckout.receiptType,
      'p_as_credit': normalizedCheckout.asCredit,
      'p_payment_method': normalizedCheckout.paymentMethod,
      'p_client_id': normalizedCheckout.clientId,
      'p_notes': normalizedCheckout.notes,
      'p_credit_due_days': input.creditDueDays,
      'p_cash_session_id': _nullIfEmpty(input.cashSessionId),
      'p_hold_sale_id': _nullIfEmpty(input.holdSaleIdToComplete),
    };

    // Mandamos p_payments cuando hay 2+ métodos (pago mixto) o cuando se pagó
    // de más con un solo método (sobrepago). En ambos casos el backend (camino
    // split) registra el monto realmente entregado por método y guarda el
    // cambio en sales.change_amount; así la caja descuenta del efectivo
    // esperado lo que el cajero sacó para devolver, aunque la venta se haya
    // facturado en tarjeta o transferencia. p_payments solo existe tras la
    // migración 50/52, por eso la venta simple exacta sigue por el camino
    // único (no rompe si el app se despliega antes que la migración).
    final hasOverpay = input.changeAmount > 0.005;
    if (!input.asCredit && (input.payments.length >= 2 || hasOverpay)) {
      params['p_payments'] =
          input.payments.map((p) => p.toJson()).toList(growable: false);
    }

    final rpcResult = await _client.rpc(
      'checkout_sale_transactional',
      params: params,
    );

    final payload = Map<String, dynamic>.from(rpcResult as Map);
    final saleId = (payload['sale_id'] ?? '').toString();
    if (saleId.isEmpty) {
      throw Exception('No se pudo crear la venta.');
    }

    // Proyecto/Concepto y vendedor: la RPC de venta (compartida con
    // shop-plus) no los recibe, así que se escriben justo después y antes de
    // preparar el recibo, para que la factura ya los imprima. La venta quedó
    // registrada: si esto falla se corrige en Editar venta.
    final extraColumns = <String, dynamic>{
      if (!input.invoiceDetails.isEmpty)
        ...input.invoiceDetails.toSalesColumns(),
      if (_nullIfEmpty(input.sellerId) != null) 'seller_id': input.sellerId,
    };
    if (extraColumns.isNotEmpty) {
      try {
        await _client.from('sales').update(extraColumns).eq('id', saleId);
      } catch (e) {
        debugPrint('No se guardaron Proyecto/Concepto/vendedor de la venta: $e');
      }
    }

    PreparedPrintJobData? preparedPrintJob;
    final status = (payload['status'] ?? '').toString();
    // Tanto las ventas completadas como las que quedan a crédito deben generar
    // recibo — el cliente necesita comprobante del saldo aunque no haya pagado.
    if (status == 'completed' || status == 'credit') {
      preparedPrintJob = await prepareCompletedSalePrintJob(saleId: saleId);
    }

    return SaleCheckoutResult(
      saleId: saleId,
      saleNumber: (payload['sale_number'] ?? '').toString(),
      receiptType: (payload['receipt_type'] ?? normalizedCheckout.receiptType)
          .toString(),
      status: status,
      subtotal: _toDouble(payload['subtotal']),
      taxAmount: _toDouble(payload['tax_amount']),
      totalAmount: _toDouble(payload['total_amount']),
      paidAmount: _toDouble(payload['paid_amount']),
      balanceDue: _toDouble(payload['balance_due']),
      itemsCount: _toInt(payload['items_count']),
      cashSessionId: _nullIfEmpty(payload['cash_session_id']?.toString()),
      // El NCF lo asigna el trigger durante el INSERT; lo recuperamos de la
      // venta que el preparador del recibo ya volvió a consultar (sin query
      // extra). El checkout RPC no lo devuelve en su payload.
      ncf: _nullIfEmpty(preparedPrintJob?.document.ncf),
      preparedPrintJob: preparedPrintJob,
    );
  }

  /// Proyecto, Localización y Concepto de la factura clásica. La RLS
  /// `sales_update` deja hacerlo a quien opera el POS en esa sucursal.
  Future<void> updateSaleInvoiceDetails(
    String saleId,
    SaleInvoiceDetails details,
  ) async {
    await _client
        .from('sales')
        .update(details.toSalesColumns())
        .eq('id', saleId);
  }

  Future<SaleInvoiceDetails> fetchSaleInvoiceDetails(String saleId) async {
    final rows = await _client
        .from('sales')
        .select('invoice_project, invoice_location, invoice_concept')
        .eq('id', saleId)
        .limit(1);
    if (rows.isEmpty) return const SaleInvoiceDetails();
    return SaleInvoiceDetails.fromSaleRow(
      Map<String, dynamic>.from(rows.first as Map),
    );
  }

  /// Guarda el carrito como una venta GUARDADA (cuenta abierta) en estado
  /// `pending`. Reserva el stock (el backend inserta las líneas y el trigger
  /// descuenta), pero NO crea caja, NO registra cobro y NO asigna NCF. Así la
  /// cuenta queda en el historial (chip gris "Pendiente") y NO entra al cierre
  /// de caja hasta que se reabra y se complete. Ver `hold_sale_transactional`.
  Future<HeldSaleResult> holdSale(HeldSaleInput input) async {
    final branchId = await _currentBranchId();
    if (branchId == null) {
      throw Exception('No hay sucursal asignada para este usuario.');
    }
    final userId = _client.auth.currentUser?.id;
    if (userId == null) {
      throw Exception('La sesión no es válida. Inicia sesión de nuevo.');
    }

    // Reutiliza la misma normalización/validación del checkout (productos
    // activos, cantidades, stock si el flag está activo, cliente requerido).
    final normalized = _saleCheckoutService.normalize(
      SaleCheckoutServiceInput(
        items: input.items
            .map(
              (item) => SaleCheckoutSourceItem(
                product: SaleCheckoutSourceProduct(
                  id: item.product.id,
                  name: item.product.name,
                  price: item.unitPrice,
                  taxRate: item.product.taxRate,
                  // El exento manda sobre la tasa: el RPC cobra 0 aunque el
                  // producto tenga tax_rate 18 en el catálogo.
                  isTaxExempt: item.product.isTaxExempt,
                  stock: item.product.stock,
                  isActive: item.product.isActive,
                  priceIncludesTax: item.product.priceIncludesTax,
                  tracksStock: item.product.tracksStock,
                ),
                quantity: item.quantity,
                discountAmount: item.lineDiscount,
                imeis: item.imeis,
              ),
            )
            .toList(growable: false),
        receiptType: input.receiptType,
        asCredit: false,
        clientId: _nullIfEmpty(input.clientId),
        notes: input.notes,
        disallowNoStock: input.disallowNoStock,
        customerRequiredForSale: input.customerRequiredForSale,
      ),
    );

    final rpcResult = await _client.rpc(
      'hold_sale_transactional',
      params: <String, dynamic>{
        'p_items': normalized.toRpcItems(),
        'p_receipt_type': normalized.receiptType,
        'p_client_id': normalized.clientId,
        'p_notes': normalized.notes,
        'p_replace_hold_sale_id': _nullIfEmpty(input.replaceHoldSaleId),
      },
    );

    final payload = Map<String, dynamic>.from(rpcResult as Map);
    final saleId = (payload['sale_id'] ?? '').toString();
    if (saleId.isEmpty) {
      throw Exception('No se pudo guardar la cuenta.');
    }
    // Viajan con la cuenta para que al reabrirla sigan ahí.
    if (!input.invoiceDetails.isEmpty) {
      try {
        await updateSaleInvoiceDetails(saleId, input.invoiceDetails);
      } catch (e) {
        debugPrint('No se guardaron Proyecto/Concepto de la cuenta: $e');
      }
    }
    return HeldSaleResult(
      saleId: saleId,
      saleNumber: (payload['sale_number'] ?? '').toString(),
      totalAmount: _toDouble(payload['total_amount']),
      itemsCount: _toInt(payload['items_count']),
    );
  }

  /// Descarta una cuenta GUARDADA (estado `pending`): devuelve el stock
  /// reservado y borra la fila. Solo opera sobre ventas pendientes.
  Future<void> discardHeldSale(String saleId) async {
    await _client.rpc('discard_held_sale', params: {'p_sale_id': saleId});
  }

  /// Carga una cuenta GUARDADA para reabrirla en el POS: devuelve sus líneas
  /// como [SaleCartItem] (preservando precio unitario e IMEIs) más el cliente,
  /// tipo de comprobante y notas. Devuelve `null` si no existe o no está
  /// pendiente. Los productos que ya no existan/estén inactivos se omiten.
  Future<HeldSaleDraftData?> loadHeldSaleForReopen(String saleId) async {
    final branchId = await _currentBranchId();
    if (branchId == null) return null;

    final saleRows = await _client
        .from('sales')
        .select(
          'id, status, client_id, receipt_type, notes, '
          'invoice_project, invoice_location, invoice_concept',
        )
        .eq('id', saleId)
        .eq('branch_id', branchId)
        .limit(1);
    if (saleRows.isEmpty) return null;
    final sale = Map<String, dynamic>.from(saleRows.first as Map);
    if ((sale['status'] ?? '').toString() != 'pending') return null;

    final itemRows = await _client
        .from('sale_items')
        .select('product_id, quantity, unit_price, discount_amount, imeis')
        .eq('branch_id', branchId)
        .eq('sale_id', saleId)
        .order('created_at');

    final products = await fetchProducts();
    final productsById = {for (final p in products) p.id: p};

    final items = <SaleCartItem>[];
    for (final raw in itemRows) {
      final row = Map<String, dynamic>.from(raw as Map);
      final productId = row['product_id']?.toString();
      if (productId == null) continue;
      final product = productsById[productId];
      if (product == null) continue;
      final qty = _toDouble(row['quantity']);
      if (qty <= 0) continue;
      final unitPrice = _toDouble(row['unit_price']);
      // El carrito trabaja con porcentaje; la línea guardada trae el monto.
      // Se reconstruye el porcentaje para no perder el descuento al reabrir.
      final gross = fromCents(grossCents(qty, unitPrice));
      final savedDiscount = _toDouble(row['discount_amount']);
      final discountPct = (gross > 0 && savedDiscount > 0)
          ? (savedDiscount / gross * 100).clamp(0, 100).toDouble()
          : 0.0;
      items.add(SaleCartItem(
        product: product,
        quantity: qty,
        unitPrice: unitPrice,
        discountPct: discountPct,
        imeis: row['imeis'] is List
            ? (row['imeis'] as List)
                .map((e) => e.toString())
                .where((e) => e.trim().isNotEmpty)
                .toList(growable: false)
            : const <String>[],
      ));
    }

    return HeldSaleDraftData(
      items: items,
      clientId: _nullIfEmpty(sale['client_id']?.toString()),
      receiptType: (sale['receipt_type'] ?? 'consumer_final').toString(),
      notes: sale['notes']?.toString() ?? '',
      invoiceDetails: SaleInvoiceDetails.fromSaleRow(sale),
    );
  }

  /// Prepara el trabajo de impresión de una venta.
  ///
  /// [allowPending] es opt-in (default false, para no cambiar el resto de los
  /// call-sites): lo usa el historial para imprimir una CUENTA GUARDADA
  /// (`pending`), que sale sin NCF y sin pagos.
  ///
  /// [voidCreditNote]: en vez de la factura, la NOTA DE CRÉDITO B04 con que
  /// se anuló la venta (migración 129): mismos artículos, el B04 y el NCF que
  /// modifica. Null si la venta no está anulada con B04.
  Future<PreparedPrintJobData?> prepareCompletedSalePrintJob({
    required String saleId,
    PrintPaperSize paperSize = PrintPaperSize.thermal80mm,
    bool allowPending = false,
    bool voidCreditNote = false,
  }) async {
    final List<dynamic> saleRows;
    try {
      saleRows = await _client
          .from('sales')
          .select(
            'id, branch_id, sale_number, sale_date, receipt_type, status, ncf, notes, '
            'subtotal, discount_amount, tax_amount, total_amount, paid_amount, balance_due, '
            'change_amount, service_charge_amount, taxable_amount, exempt_amount, '
            'client_id, cashier_id, seller_id, cash_session_id, '
            'invoice_project, invoice_location, invoice_concept'
            // Columnas de la migración 129: solo si se piden, para que la
            // factura normal no dependa de ella.
            '${voidCreditNote ? ', void_credit_note_id, void_credit_note_ncf, '
                'void_credit_note_at' : ''}',
          )
          .eq('id', saleId)
          .limit(1);
    } on PostgrestException catch (error) {
      if (voidCreditNote && error.code == '42703') return null;
      rethrow;
    }

    if (saleRows.isEmpty) return null;

    final sale = Map<String, dynamic>.from(saleRows.first as Map);
    final status = (sale['status'] ?? '').toString().trim().toLowerCase();
    final voidNcf = _nullIfEmpty(sale['void_credit_note_ncf']?.toString());
    // Permitimos imprimir ventas pagadas y a crédito. Las cuentas GUARDADAS
    // (`pending`) solo cuando el caller lo pide explícitamente; la anulada,
    // solo su nota de crédito.
    final printableStatus = voidCreditNote
        ? status == 'voided' && voidNcf != null
        : status == 'completed' ||
            status == 'credit' ||
            (allowPending && status == 'pending');
    if (!printableStatus) {
      return null;
    }

    // Montos de la B04: los del comprobante, que ya descuentan lo que
    // rebajaron devoluciones con B04 de esta venta.
    Map<String, dynamic>? voidNote;
    if (voidCreditNote) {
      final noteId = _nullIfEmpty(sale['void_credit_note_id']?.toString());
      if (noteId != null) {
        final noteRows = await _client
            .from('fiscal_documents')
            .select('subtotal, tax_amount, total_amount, issued_at')
            .eq('id', noteId)
            .limit(1);
        if (noteRows.isNotEmpty) {
          voidNote = Map<String, dynamic>.from(noteRows.first as Map);
        }
      }
    }

    final branchId = (sale['branch_id'] ?? '').toString();
    if (branchId.isEmpty) {
      throw Exception('La venta no tiene sucursal asociada.');
    }

    final branchRows = await _client
        .from('branches')
        .select('name, address, phone, invoice_footer')
        .eq('id', branchId)
        .limit(1);
    final branch = branchRows.isEmpty
        ? const <String, dynamic>{}
        : Map<String, dynamic>.from(branchRows.first as Map);

    // app_settings (multi-tenant: la RLS filtra a la fila de la empresa
    // del usuario). RNC, logo, ocultar barcode.
    // Se piden todas las columnas (no una lista explícita) para que la venta
    // NO se rompa si la migración de campos del emisor (company_address, etc.)
    // todavía no se aplicó: las columnas ausentes simplemente vienen nulas.
    final settingsRows = await _client.from('app_settings').select().limit(1);
    final settings = settingsRows.isEmpty
        ? const <String, dynamic>{}
        : Map<String, dynamic>.from(settingsRows.first as Map);

    final logoUrl = settings['company_logo_url']?.toString();
    debugPrint('Logo URL en app_settings: $logoUrl');
    final logoBytes = await _downloadBytes(logoUrl);

    // e-CF: si la venta salió con NCF electrónico (serie E), aseguramos la
    // emisión síncrona (para tener el QR DGII antes de imprimir) y armamos
    // los datos de la representación impresa. También cubre reimpresiones:
    // cada preparación refresca el estado e-CF más reciente.
    PrintEcfData? ecfData;
    final saleNcf = (sale['ncf'] ?? '').toString();
    if (saleNcf.startsWith('E')) {
      ecfData = await _prepareEcfPrintData(
        saleId: saleId,
        emitterRnc: (settings['company_tax_id'] ?? '').toString(),
      );
    }

    // QR del pie: descarga en runtime (como el logo).
    final qrBytes = await _downloadBytes(settings['company_qr_url']?.toString());
    debugPrint('Logo bytes descargados: ${logoBytes?.length ?? 0}');

    // Cash session → nombre legible para "Caja registradora".
    final cashRegisterName =
        await _cashRegisterLabel(sale['cash_session_id']?.toString());

    final clientId = sale['client_id']?.toString();
    Map<String, dynamic> client = const <String, dynamic>{};
    if (clientId != null && clientId.isNotEmpty) {
      final clientRows = await _client
          .from('clients')
          .select(
            'full_name, document_type, document_number, address, phone, email',
          )
          .eq('id', clientId)
          .eq('branch_id', branchId)
          .limit(1);
      if (clientRows.isNotEmpty) {
        client = Map<String, dynamic>.from(clientRows.first as Map);
      }
    }

    // Vendedor: el elegido en el POS (`seller_id`) o, si no se eligió, quien
    // hizo la venta. Por `staff_display_names` y no por `profiles`: un cajero
    // que reimprime la factura de otro no puede leer ese perfil y el nombre
    // salía vacío.
    final cashierName = await fetchStaffName(
      _client,
      _nullIfEmpty(sale['seller_id']?.toString()) ??
          sale['cashier_id']?.toString(),
    );

    final itemRows = await _client
        .from('sale_items')
        .select(
          'product_id, description, quantity, unit_price, discount_amount, '
          'line_subtotal, line_tax, line_total, sku_snapshot, unit_name, imeis, '
          'itbis_mode',
        )
        .eq('sale_id', saleId)
        .order('created_at');

    // Factura A4 clásica: el sello va en "Preparado por".
    final classicA4 = settings['invoice_a4_style']?.toString() == 'classic';
    final stampBytes = classicA4
        ? await _downloadBytes(settings['company_stamp_url']?.toString())
        : null;

    // Nota del producto (products.notes) → se imprime debajo de la línea, y
    // products.is_service → decide si la primera columna del A4 se rotula
    // PRODUCTO, SERVICIO o ambos. Una sola consulta en lote para todos los
    // productos de la venta.
    final productIds = itemRows
        .map((row) => Map<String, dynamic>.from(row as Map)['product_id'])
        .whereType<Object>()
        .map((e) => e.toString())
        .where((e) => e.isNotEmpty)
        .toSet()
        .toList(growable: false);
    final productNotes = <String, String>{};
    final productIsService = <String, bool>{};
    final cardSurchargeIds = <String>{};
    // Código para "Mostrar id del artículo": `sale_items.sku_snapshot` no se
    // llena nunca, así que sale del producto (SKU o, si no, código de barras).
    final productCodes = <String, String>{};
    if (productIds.isNotEmpty) {
      final noteRows = await _client
          .from('products')
          .select('id, notes, is_service, sku, barcode')
          .inFilter('id', productIds);
      for (final raw in noteRows) {
        final row = Map<String, dynamic>.from(raw as Map);
        final id = row['id']?.toString();
        if (id == null || id.isEmpty) continue;
        final note = _nullIfEmpty(row['notes']?.toString());
        if (note != null) productNotes[id] = note;
        productIsService[id] = row['is_service'] == true;
        if (row['sku'] == kCardSurchargeSku) cardSurchargeIds.add(id);
        final code = _nullIfEmpty(row['sku']?.toString()) ??
            _nullIfEmpty(row['barcode']?.toString());
        if (code != null) productCodes[id] = code;
      }
    }

    // "NCF válido hasta": la ÚNICA fuente real es ncf_sequences.expires_on
    // (fiscal_documents.expires_on existe pero siempre viene NULL). Elegimos la
    // secuencia de la sucursal + tipo de comprobante cuyo prefijo sea prefijo
    // del NCF impreso.
    final ncfValidUntil = await _resolveNcfValidUntil(
      branchId: branchId,
      receiptType: voidCreditNote
          ? 'credit_note'
          : (sale['receipt_type'] ?? '').toString(),
      ncf: voidNcf ?? saleNcf,
    );

    final paymentRows = await _client
        .from('payments')
        .select('payment_method, amount, reference')
        .eq('sale_id', saleId)
        .order('paid_at');

    // Número PRF de la proforma. Aparte y solo para proformas: la columna
    // nace con la migración 110 y pedirla siempre rompería toda impresión
    // mientras no se corra.
    final proformaNumber = sale['receipt_type']?.toString() == 'proforma'
        ? await _proformaNumber(saleId)
        : null;

    final saleNumber = (sale['sale_number'] ?? '').toString();
    final notes = voidCreditNote
        ? [
            'NCF modificado: $saleNcf'
                '${saleNumber.isEmpty ? '' : ' (factura $saleNumber)'}',
            'Anulación de la venta',
          ].join('\n')
        : sale['notes']?.toString();
    double amount(String key) => _toDouble((voidNote ?? sale)[key]);
    final totalAmount = amount('total_amount');

    final saleSource = SalePrintSource(
      saleId: (sale['id'] ?? saleId).toString(),
      branchId: branchId,
      saleNumber: saleNumber,
      status: (sale['status'] ?? '').toString(),
      isCreditNote: voidCreditNote,
      refundMethod: voidCreditNote ? 'void' : null,
      saleDate: DateTime.tryParse(
            ((voidCreditNote
                        ? sale['void_credit_note_at']
                        : sale['sale_date']) ??
                    '')
                .toString(),
          ) ??
          DateTime.now(),
      receiptType: voidCreditNote
          ? 'credit_note'
          : (sale['receipt_type'] ?? '').toString(),
      proformaNumber: proformaNumber,
      branchName: documentBusinessName(
        companyName: settings['company_name'],
        branchName: branch['name'],
      ),
      branchAddress: _firstNonEmpty([
        settings['company_address'],
        branch['address'],
      ]),
      branchPhone: _firstNonEmpty([
        settings['company_phone'],
        branch['phone'],
      ]),
      branchEmail: _firstNonEmpty([settings['company_email']]),
      branchTaxId: settings['company_tax_id']?.toString(),
      branchLogoBytes: logoBytes,
      qrBytes: qrBytes,
      bankInfo: _firstNonEmpty([settings['company_bank_info']]),
      signatoryName: _firstNonEmpty([settings['company_signatory_name']]),
      signatoryTitle: _firstNonEmpty([settings['company_signatory_title']]),
      observation: _firstNonEmpty([settings['invoice_observation']]),
      cashRegisterName: cashRegisterName,
      showBarcode: settings['receipt_hide_barcode'] != true,
      receiptTextSize: settings['receipt_text_size']?.toString() ?? 'small',
      showItemCode: settings['receipt_show_item_id'] == true,
      showItbis: settings['invoice_show_itbis'] != false,
      logoOnLeft:
          settings['invoice_logo_position']?.toString().toLowerCase() != 'right',
      clientName: client['full_name']?.toString(),
      clientDocument: _buildClientDocumentLabel(
        documentType: client['document_type']?.toString(),
        documentNumber: client['document_number']?.toString(),
      ),
      clientAddress: client['address']?.toString(),
      clientPhone: client['phone']?.toString(),
      clientEmail: client['email']?.toString(),
      cashierName: cashierName,
      ncf: voidNcf ?? sale['ncf']?.toString(),
      ncfValidUntil: ncfValidUntil,
      ecf: ecfData,
      notes: notes,
      classicA4: classicA4,
      companyTagline: _firstNonEmpty([settings['company_tagline']]),
      stampBytes: stampBytes,
      invoiceProject: sale['invoice_project']?.toString(),
      invoiceLocation: sale['invoice_location']?.toString(),
      invoiceConcept: sale['invoice_concept']?.toString(),
      // Nota legal de pie de factura configurada por sucursal.
      invoiceFooterNote: _firstNonEmpty([branch['invoice_footer']]),
      items: itemRows
          .map((row) => Map<String, dynamic>.from(row as Map))
          .map(
            (item) => SalePrintItemSource(
              description: (item['description'] ?? '').toString(),
              // Van aparte del nombre: el comprobante los imprime uno debajo
              // del otro, no en una tirada de números separados por coma.
              imeis: item['imeis'] is List
                  ? (item['imeis'] as List)
                      .map((e) => e.toString().trim())
                      .where((e) => e.isNotEmpty)
                      .toList(growable: false)
                  : const <String>[],
              quantity: _toDouble(item['quantity']),
              unitPrice: _toDouble(item['unit_price']),
              // Regla de cuadre: line_subtotal es la BASE IMPONIBLE (precio ×
              // cantidad menos descuento, SIN ITBIS) y line_total =
              // line_subtotal + line_tax. Así lo guarda el backend, por eso se
              // pasan tal cual y la columna VALOR TOTAL cuadra.
              lineSubtotal: _toDouble(item['line_subtotal']),
              lineTax: _toDouble(item['line_tax']),
              lineTotal: _toDouble(item['line_total']),
              lineDiscount: _toDouble(item['discount_amount']),
              sku: _nullIfEmpty(item['sku_snapshot']?.toString()) ??
                  productCodes[item['product_id']?.toString()],
              unitLabel: item['unit_name']?.toString(),
              notes: productNotes[item['product_id']?.toString()],
              isService: productIsService[item['product_id']?.toString()],
              isCardSurcharge: cardSurchargeIds.contains(
                item['product_id']?.toString(),
              ),
              isItbisNorma0707:
                  normalizeItbisMode(item['itbis_mode']?.toString()) ==
                      ItbisMode.norma0707,
            ),
          )
          .toList(growable: false),
      payments: paymentRows
          .map((row) => Map<String, dynamic>.from(row as Map))
          .map(
            (payment) => SalePrintPaymentSource(
              method: (payment['payment_method'] ?? '').toString(),
              amount: _toDouble(payment['amount']),
              reference: payment['reference']?.toString(),
            ),
          )
          .toList(growable: false),
      subtotal: amount('subtotal'),
      discountAmount:
          voidCreditNote ? 0 : _toDouble(sale['discount_amount']),
      serviceChargeAmount:
          voidCreditNote ? 0 : _toDouble(sale['service_charge_amount']),
      taxAmount: amount('tax_amount'),
      totalAmount: totalAmount,
      // La nota de crédito no tiene cobro ni saldo: anula la factura entera.
      paidAmount: voidCreditNote ? totalAmount : _toDouble(sale['paid_amount']),
      balanceDue: voidCreditNote ? 0 : _toDouble(sale['balance_due']),
      changeAmount: () {
        if (voidCreditNote) return null;
        // Cambio devuelto: lo guarda el backend en change_amount (sobrepago).
        final stored = _toDouble(sale['change_amount']);
        if (stored > 0) return stored;
        final paid = _toDouble(sale['paid_amount']);
        final total = _toDouble(sale['total_amount']);
        return paid > total ? paid - total : null;
      }(),
    );

    return _salePrintPreparationService.prepareCompletedSaleReceipt(
      sale: saleSource,
      paperSize: paperSize,
      allowPending: allowPending,
    );
  }

  /// Encabezado común de los documentos impresos: sucursal, ajustes de la
  /// empresa (RNC, logo, QR…) y los bytes del logo y del QR.
  Future<
    ({
      Map<String, dynamic> branch,
      Map<String, dynamic> settings,
      List<int>? logoBytes,
      List<int>? qrBytes,
    })
  >
  _loadPrintHeader(String branchId) async {
    final branchRows = await _client
        .from('branches')
        .select('name, address, phone, invoice_footer')
        .eq('id', branchId)
        .limit(1);
    final branch = branchRows.isEmpty
        ? const <String, dynamic>{}
        : Map<String, dynamic>.from(branchRows.first as Map);
    // Todas las columnas: si falta una migración de campos del emisor, las
    // ausentes vienen nulas en vez de romper.
    final settingsRows = await _client.from('app_settings').select().limit(1);
    final settings = settingsRows.isEmpty
        ? const <String, dynamic>{}
        : Map<String, dynamic>.from(settingsRows.first as Map);
    return (
      branch: branch,
      settings: settings,
      logoBytes: await _downloadBytes(settings['company_logo_url']?.toString()),
      qrBytes: await _downloadBytes(settings['company_qr_url']?.toString()),
    );
  }

  /// Datos del cliente para el bloque "Factura a:". Vacío si no hay cliente.
  Future<Map<String, dynamic>> _loadPrintClient(
    String? clientId,
    String branchId,
  ) async {
    if (clientId == null || clientId.isEmpty) return const <String, dynamic>{};
    final rows = await _client
        .from('clients')
        .select(
          'full_name, document_type, document_number, address, phone, email',
        )
        .eq('id', clientId)
        .eq('branch_id', branchId)
        .limit(1);
    return rows.isEmpty
        ? const <String, dynamic>{}
        : Map<String, dynamic>.from(rows.first as Map);
  }

  /// "CAJA mmdd" según la apertura de la sesión de caja, como sale en la
  /// factura. Null si no hay sesión.
  Future<String?> _cashRegisterLabel(String? cashSessionId) async {
    if (cashSessionId == null || cashSessionId.isEmpty) return null;
    final rows = await _client
        .from('cash_sessions')
        .select('opened_at')
        .eq('id', cashSessionId)
        .limit(1);
    if (rows.isEmpty) return null;
    final openedAt = DateTime.tryParse(
      ((rows.first as Map)['opened_at'] ?? '').toString(),
    );
    if (openedAt == null) return 'CAJA';
    final local = openedAt.isUtc ? openedAt.toLocal() : openedAt;
    final mm = local.month.toString().padLeft(2, '0');
    final dd = local.day.toString().padLeft(2, '0');
    return 'CAJA $mm$dd';
  }

  /// `sales.proforma_number` (PRF-000001) de una proforma. Null si no la
  /// tiene o si la migración 110 todavía no corrió.
  Future<String?> _proformaNumber(String saleId) async {
    try {
      final rows = await _client
          .from('sales')
          .select('proforma_number')
          .eq('id', saleId)
          .limit(1);
      if (rows.isEmpty) return null;
      return _nullIfEmpty((rows.first as Map)['proforma_number']?.toString());
    } catch (_) {
      return null;
    }
  }

  /// Convierte una factura proforma ya vendida en comprobante fiscal
  /// ([receiptType]: consumer_final, fiscal_credit…). La base toma el NCF
  /// siguiente, registra el comprobante y, si el negocio es electrónico, la
  /// e-CF sale por la cola de siempre (`convert_proforma_to_receipt`,
  /// migración 110). Devuelve el NCF asignado.
  Future<String> convertProformaToReceipt({
    required String saleId,
    required String receiptType,
  }) async {
    final result = await _client.rpc(
      'convert_proforma_to_receipt',
      params: {'p_sale_id': saleId, 'p_receipt_type': receiptType},
    );
    final ncf = result is Map ? result['ncf']?.toString() : null;
    if (ncf == null || ncf.isEmpty) {
      throw Exception('La base no devolvió el NCF asignado.');
    }
    return ncf;
  }

  /// Vista previa de la factura ANTES de cobrar, armada con el carrito: se
  /// muestra al lado del cobro en "Completar venta". No tiene número ni NCF
  /// (los asigna el backend al cobrar); lo que se imprime es el documento
  /// real que devuelve [checkoutSale].
  Future<PreparedPrintJobData?> prepareDraftSalePrintJob({
    required List<SaleCartItem> items,
    required String receiptType,
    String? clientId,
    String? notes,
    String? cashSessionId,
    SaleInvoiceDetails invoiceDetails = const SaleInvoiceDetails(),
    PrintPaperSize paperSize = PrintPaperSize.thermal80mm,
    String? sellerId,
  }) async {
    final branchId = await _currentBranchId();
    if (branchId == null || items.isEmpty) return null;

    final (:branch, :settings, :logoBytes, :qrBytes) =
        await _loadPrintHeader(branchId);
    final classicA4 = settings['invoice_a4_style']?.toString() == 'classic';
    final stampBytes = classicA4
        ? await _downloadBytes(settings['company_stamp_url']?.toString())
        : null;
    final client = await _loadPrintClient(clientId, branchId);
    final cashRegisterName = await _cashRegisterLabel(cashSessionId);

    // El vendedor elegido o, si no hay, quien está cobrando.
    final cashierName = await fetchStaffName(
      _client,
      _nullIfEmpty(sellerId) ?? _client.auth.currentUser?.id,
    );

    double sum(double Function(SaleCartItem item) pick) =>
        items.fold<double>(0, (s, item) => s + pick(item));

    final source = SalePrintSource(
      saleId: 'draft',
      branchId: branchId,
      saleNumber: 'Se asigna al cobrar',
      status: 'completed',
      isDraftPreview: true,
      saleDate: DateTime.now(),
      receiptType: receiptType,
      branchName: documentBusinessName(
        companyName: settings['company_name'],
        branchName: branch['name'],
      ),
      branchAddress: _firstNonEmpty([
        settings['company_address'],
        branch['address'],
      ]),
      branchPhone: _firstNonEmpty([
        settings['company_phone'],
        branch['phone'],
      ]),
      branchEmail: _firstNonEmpty([settings['company_email']]),
      branchTaxId: settings['company_tax_id']?.toString(),
      branchLogoBytes: logoBytes,
      qrBytes: qrBytes,
      bankInfo: _firstNonEmpty([settings['company_bank_info']]),
      signatoryName: _firstNonEmpty([settings['company_signatory_name']]),
      signatoryTitle: _firstNonEmpty([settings['company_signatory_title']]),
      observation: _firstNonEmpty([settings['invoice_observation']]),
      cashRegisterName: cashRegisterName,
      showBarcode: settings['receipt_hide_barcode'] != true,
      receiptTextSize: settings['receipt_text_size']?.toString() ?? 'small',
      showItemCode: settings['receipt_show_item_id'] == true,
      showItbis: settings['invoice_show_itbis'] != false,
      logoOnLeft:
          settings['invoice_logo_position']?.toString().toLowerCase() != 'right',
      clientName: client['full_name']?.toString(),
      clientDocument: _buildClientDocumentLabel(
        documentType: client['document_type']?.toString(),
        documentNumber: client['document_number']?.toString(),
      ),
      clientAddress: client['address']?.toString(),
      clientPhone: client['phone']?.toString(),
      clientEmail: client['email']?.toString(),
      cashierName: cashierName,
      notes: _nullIfEmpty(notes),
      classicA4: classicA4,
      companyTagline: _firstNonEmpty([settings['company_tagline']]),
      stampBytes: stampBytes,
      invoiceProject: invoiceDetails.project,
      invoiceLocation: invoiceDetails.location,
      invoiceConcept: invoiceDetails.concept,
      invoiceFooterNote: _firstNonEmpty([branch['invoice_footer']]),
      items: items
          .map(
            (item) => SalePrintItemSource(
              description: item.product.name,
              imeis: item.imeis,
              quantity: item.quantity,
              unitPrice: item.unitPrice,
              lineSubtotal: item.lineSubtotal,
              lineTax: item.lineTax,
              lineTotal: item.lineTotal,
              lineDiscount: item.lineDiscount,
              sku: _nullIfEmpty(item.product.sku) ??
                  _nullIfEmpty(item.product.barcode),
              unitLabel: item.product.unitName,
              isService: item.product.isService,
              isItbisNorma0707: item.product.isItbisNorma0707,
              isCardSurcharge: item.product.sku == kCardSurchargeSku,
            ),
          )
          .toList(growable: false),
      subtotal: sum((i) => i.lineSubtotal),
      discountAmount: sum((i) => i.lineDiscount),
      taxAmount: sum((i) => i.lineTax),
      totalAmount: sum((i) => i.lineTotal),
    );

    return _salePrintPreparationService.prepareCompletedSaleReceipt(
      sale: source,
      paperSize: paperSize,
    );
  }

  /// Prepara la impresión de una devolución (`returns`) como NOTA DE CRÉDITO,
  /// con el mismo encabezado, logo y cliente que la factura. Si la venta
  /// tenía NCF serie B, la nota lleva su B04 y el "NCF modificado"
  /// (migración 124); si no, la factura original como referencia.
  Future<PreparedPrintJobData?> prepareReturnPrintJob({
    required String returnId,
    PrintPaperSize paperSize = PrintPaperSize.thermal80mm,
  }) async {
    final returnRows = await _client
        .from('returns')
        .select(
          'id, branch_id, return_number, return_date, client_id, cashier_id, '
          'original_sale_id, cash_session_id, notes, subtotal, tax_amount, '
          'total_amount, refund_method',
        )
        .eq('id', returnId)
        .limit(1);
    if (returnRows.isEmpty) return null;
    final ret = Map<String, dynamic>.from(returnRows.first as Map);

    final branchId = (ret['branch_id'] ?? '').toString();
    if (branchId.isEmpty) {
      throw Exception('La devolución no tiene sucursal asociada.');
    }

    final (:branch, :settings, :logoBytes, :qrBytes) =
        await _loadPrintHeader(branchId);
    final client = await _loadPrintClient(ret['client_id']?.toString(), branchId);

    final cashierName =
        await fetchStaffName(_client, ret['cashier_id']?.toString());

    // Caja: el nombre real del registro de la sesión en que se devolvió.
    String? cashRegisterName;
    final cashSessionId = ret['cash_session_id']?.toString();
    if (cashSessionId != null && cashSessionId.isNotEmpty) {
      final csRows = await _client
          .from('cash_sessions')
          .select('cash_registers(name)')
          .eq('id', cashSessionId)
          .limit(1);
      if (csRows.isNotEmpty) {
        final reg = (csRows.first as Map)['cash_registers'];
        cashRegisterName = reg is Map ? reg['name']?.toString() : null;
      }
    }

    // Factura original: número y NCF, para que la nota diga a qué afecta.
    String? originalRef;
    String? originalSaleNumber;
    final originalSaleId = ret['original_sale_id']?.toString();
    if (originalSaleId != null && originalSaleId.isNotEmpty) {
      final saleRows = await _client
          .from('sales')
          .select('sale_number, ncf')
          .eq('id', originalSaleId)
          .limit(1);
      if (saleRows.isNotEmpty) {
        final s = Map<String, dynamic>.from(saleRows.first as Map);
        final number = _nullIfEmpty(s['sale_number']?.toString());
        final ncf = _nullIfEmpty(s['ncf']?.toString());
        originalSaleNumber = number;
        originalRef = [
          ?number,
          if (ncf != null) 'NCF $ncf',
        ].join(' · ');
        if (originalRef.isEmpty) originalRef = null;
      }
    }

    final itemRows = await _client
        .from('return_items')
        .select(
          'description, quantity, unit_price, line_subtotal, line_tax, '
          'line_total, imeis',
        )
        .eq('return_id', returnId)
        .order('created_at');

    final fiscal = await _returnFiscalInfo(returnId);
    final modifiedNcf = fiscal.modifiedNcf;
    final total = _toDouble(ret['total_amount']);
    final notes = [
      if (modifiedNcf != null)
        'NCF modificado: $modifiedNcf'
            '${originalSaleNumber == null ? '' : ' (factura $originalSaleNumber)'}'
      else if (originalRef != null)
        'Factura original: $originalRef',
      if (_nullIfEmpty(ret['notes']?.toString()) != null)
        ret['notes'].toString().trim(),
    ].join('\n');

    final source = SalePrintSource(
      saleId: (ret['id'] ?? returnId).toString(),
      branchId: branchId,
      saleNumber: (ret['return_number'] ?? '').toString(),
      status: 'returned',
      isCreditNote: true,
      refundMethod: (ret['refund_method'] ?? 'cash').toString(),
      saleDate:
          DateTime.tryParse((ret['return_date'] ?? '').toString()) ??
          DateTime.now(),
      receiptType: fiscal.ncf == null ? '' : 'credit_note',
      ncf: fiscal.ncf,
      branchName: documentBusinessName(
        companyName: settings['company_name'],
        branchName: branch['name'],
      ),
      branchAddress: _firstNonEmpty([
        settings['company_address'],
        branch['address'],
      ]),
      branchPhone: _firstNonEmpty([
        settings['company_phone'],
        branch['phone'],
      ]),
      branchEmail: _firstNonEmpty([settings['company_email']]),
      branchTaxId: settings['company_tax_id']?.toString(),
      branchLogoBytes: logoBytes,
      qrBytes: qrBytes,
      signatoryName: _firstNonEmpty([settings['company_signatory_name']]),
      signatoryTitle: _firstNonEmpty([settings['company_signatory_title']]),
      cashRegisterName: cashRegisterName,
      showBarcode: settings['receipt_hide_barcode'] != true,
      receiptTextSize: settings['receipt_text_size']?.toString() ?? 'small',
      showItemCode: settings['receipt_show_item_id'] == true,
      showItbis: settings['invoice_show_itbis'] != false,
      logoOnLeft:
          settings['invoice_logo_position']?.toString().toLowerCase() != 'right',
      clientName: client['full_name']?.toString(),
      clientDocument: _buildClientDocumentLabel(
        documentType: client['document_type']?.toString(),
        documentNumber: client['document_number']?.toString(),
      ),
      clientAddress: client['address']?.toString(),
      clientPhone: client['phone']?.toString(),
      clientEmail: client['email']?.toString(),
      cashierName: cashierName,
      notes: notes.isEmpty ? null : notes,
      invoiceFooterNote: _firstNonEmpty([branch['invoice_footer']]),
      items: itemRows
          .map((row) => Map<String, dynamic>.from(row as Map))
          .map(
            (item) => SalePrintItemSource(
              description: (item['description'] ?? '').toString(),
              imeis: item['imeis'] is List
                  ? (item['imeis'] as List)
                      .map((e) => e.toString().trim())
                      .where((e) => e.isNotEmpty)
                      .toList(growable: false)
                  : const <String>[],
              quantity: _toDouble(item['quantity']),
              unitPrice: _toDouble(item['unit_price']),
              lineSubtotal: _toDouble(item['line_subtotal']),
              lineTax: _toDouble(item['line_tax']),
              lineTotal: _toDouble(item['line_total']),
            ),
          )
          .toList(growable: false),
      // El "pago" de una nota de crédito es el reembolso: cómo se le devolvió.
      payments: total > 0
          ? [
              SalePrintPaymentSource(
                method: (ret['refund_method'] ?? 'cash').toString(),
                amount: total,
              ),
            ]
          : const <SalePrintPaymentSource>[],
      subtotal: _toDouble(ret['subtotal']),
      taxAmount: _toDouble(ret['tax_amount']),
      totalAmount: total,
      paidAmount: total,
    );

    return _salePrintPreparationService.prepareCompletedSaleReceipt(
      sale: source,
      paperSize: paperSize,
    );
  }

  /// Fecha de vencimiento del NCF impreso, leída de `public.ncf_sequences`.
  ///
  /// Es la única fuente real: `fiscal_documents.expires_on` existe pero siempre
  /// está en NULL. Se busca por sucursal + tipo de comprobante y se elige la
  /// fila cuyo `prefix` sea prefijo del NCF de la venta (una sucursal puede
  /// tener varias secuencias del mismo tipo, p. ej. B02 vieja y B02 nueva).
  /// Devuelve null si la venta no lleva NCF o la secuencia no tiene fecha.
  Future<DateTime?> _resolveNcfValidUntil({
    required String branchId,
    required String receiptType,
    required String ncf,
  }) async {
    final cleanNcf = ncf.trim();
    if (cleanNcf.isEmpty || receiptType.trim().isEmpty) return null;

    final rows = await _client
        .from('ncf_sequences')
        .select('prefix, expires_on')
        .eq('branch_id', branchId)
        .eq('receipt_type', receiptType);

    String? bestPrefix;
    DateTime? bestDate;
    for (final raw in rows) {
      final row = Map<String, dynamic>.from(raw as Map);
      final prefix = (row['prefix'] ?? '').toString().trim();
      if (prefix.isEmpty || !cleanNcf.startsWith(prefix)) continue;
      // Con varios prefijos coincidentes gana el más específico (más largo).
      if (bestPrefix != null && prefix.length <= bestPrefix.length) continue;
      final expires = DateTime.tryParse((row['expires_on'] ?? '').toString());
      bestPrefix = prefix;
      bestDate = expires;
    }
    return bestDate;
  }

  /// Emisión síncrona del e-CF y datos para la representación impresa.
  ///
  /// Concepto portado de mangospos: al cobrar, el POS invoca la Edge Function
  /// `emit-document` con timeout corto para tener el código de seguridad y el
  /// QR DGII ANTES de imprimir (Norma 01-2020). Si Alanube no responde a
  /// tiempo, el recibo sale con el mensaje de estado ("En proceso DGII…") y
  /// el cron de respaldo + webhook completan el documento después.
  /// Nunca lanza: el e-CF no puede romper el cobro ni la impresión.
  Future<PrintEcfData?> _prepareEcfPrintData({
    required String saleId,
    required String emitterRnc,
  }) async {
    try {
      final fiscalRepo = FiscalDocumentsRepository(_client);
      var doc = await fiscalRepo.fetchDocumentBySaleId(saleId);
      if (doc == null || !doc.isElectronic) return null;

      // Incierto: no se reenvía al imprimir (se resuelve en Comprobantes).
      if (!doc.hasQrData &&
          doc.ecfStatus != 'rejected' &&
          doc.ecfStatus != 'uncertain') {
        doc = await fiscalRepo.emitElectronicDocument(doc.id) ?? doc;
      }

      // Ambiente (sandbox/producción) para la URL DGII del QR. La RLS filtra
      // company_ecf_settings a la empresa del usuario (igual que app_settings).
      var sandbox = true;
      try {
        final rows = await _client
            .from('company_ecf_settings')
            .select('environment')
            .limit(1);
        if (rows.isNotEmpty) {
          final env = Map<String, dynamic>.from(rows.first as Map)['environment'];
          sandbox = env?.toString() != 'production';
        }
      } catch (_) {
        // Sin config accesible: asumimos sandbox (QR de prueba, inofensivo).
      }

      final publicUrl = doc.publicUrl?.trim() ?? '';
      final qrUrl = publicUrl.isNotEmpty
          ? publicUrl
          : (doc.hasQrData
              ? doc.buildDgiiVerifyUrl(emitterRnc: emitterRnc, sandbox: sandbox)
              : null);

      return PrintEcfData(
        qrUrl: qrUrl,
        securityCode: doc.ecfSecurityCode,
        signedAt: doc.ecfSignedAt,
        statusMessage: qrUrl == null ? doc.ecfStatusMessage : null,
      );
    } catch (error) {
      debugPrint('e-CF: no se pudo preparar la impresión: $error');
      return null;
    }
  }

  /// Busca la venta a devolver en la sucursal actual. Acepta el número de
  /// venta, el NCF o un IMEI vendido, y devuelve sus líneas listas para
  /// precargar el carrito en modo devolución (con el precio realmente cobrado
  /// y los IMEIs de cada línea). Si no la encuentra, retorna null.
  Future<SaleLookupResult?> fetchSaleForReturn(String saleNumber) async {
    final branchId = await _currentBranchId();
    if (branchId == null) return null;
    final cleaned = saleNumber.trim();
    if (cleaned.isEmpty) return null;

    // 1) Número de venta exacto.
    var rows = await _client
        .from('sales')
        .select('id, sale_number, client_id, status, total_amount, ncf')
        .eq('branch_id', branchId)
        .eq('sale_number', cleaned)
        .limit(1);

    // 2) NCF exacto.
    if (rows.isEmpty) {
      rows = await _client
          .from('sales')
          .select('id, sale_number, client_id, status, total_amount, ncf')
          .eq('branch_id', branchId)
          .eq('ncf', cleaned)
          .limit(1);
    }

    // 3) IMEI: resolvemos el sale_id por el array `sale_items.imeis`.
    if (rows.isEmpty) {
      final imeiRows = await _client
          .from('sale_items')
          .select('sale_id')
          .eq('branch_id', branchId)
          .contains('imeis', [cleaned])
          .order('created_at', ascending: false)
          .limit(1);
      if (imeiRows.isNotEmpty) {
        final saleId =
            Map<String, dynamic>.from(imeiRows.first as Map)['sale_id']
                ?.toString();
        if (saleId != null && saleId.isNotEmpty) {
          rows = await _client
              .from('sales')
              .select('id, sale_number, client_id, status, total_amount, ncf')
              .eq('branch_id', branchId)
              .eq('id', saleId)
              .limit(1);
        }
      }
    }

    if (rows.isEmpty) return null;
    final sale = Map<String, dynamic>.from(rows.first as Map);

    final itemRows = await _client
        .from('sale_items')
        .select(
          'product_id, description, quantity, unit_price, tax_rate, '
          'line_total, imeis',
        )
        .eq('branch_id', branchId)
        .eq('sale_id', sale['id'])
        .order('created_at');

    final products = await fetchProducts();
    final productsById = {for (final p in products) p.id: p};

    final items = <SaleCartItem>[];
    for (final raw in itemRows) {
      final row = Map<String, dynamic>.from(raw as Map);
      final productId = row['product_id']?.toString();
      if (productId == null) continue;
      final product = productsById[productId];
      if (product == null) continue;
      final qty = _toDouble(row['quantity']);
      if (qty <= 0) continue;
      items.add(
        SaleCartItem(
          product: product,
          quantity: qty,
          // Precio al que se VENDIÓ, no el precio actual del catálogo: si el
          // producto subió de precio, devolver al precio nuevo regala dinero.
          unitPrice: _toDouble(row['unit_price']),
          imeis: row['imeis'] is List
              ? (row['imeis'] as List)
                  .map((e) => e.toString())
                  .where((e) => e.trim().isNotEmpty)
                  .toList(growable: false)
              : const <String>[],
        ),
      );
    }

    return SaleLookupResult(
      saleId: sale['id'].toString(),
      saleNumber: sale['sale_number']?.toString() ?? cleaned,
      clientId: sale['client_id']?.toString(),
      status: (sale['status'] ?? '').toString(),
      totalAmount: _toDoubleResult(sale['total_amount']),
      items: items,
      ncf: _nullIfEmpty(sale['ncf']?.toString()),
    );
  }

  /// Procesa una devolución desde el POS llamando al RPC `process_return`
  /// (firma de 7 parámetros, migración 69). El RPC inserta la cabecera + líneas,
  /// dispara el trigger que suma stock, devuelve los IMEIs al producto, liga la
  /// devolución a la sesión de caja (para el efectivo esperado) y, si la venta
  /// original fue a crédito, descuenta `clients.balance_due`.
  Future<ReturnProcessedResult> processReturn(ReturnInput input) async {
    if (input.items.isEmpty) {
      throw const SaleCheckoutValidationException(
        'No hay productos para devolver.',
      );
    }

    // Invariante de línea serializada: nunca pueden viajar más IMEIs que
    // unidades devueltas. Si llegan de más, el RPC reintegra al inventario
    // equipos que el cliente NO devolvió y quedan disponibles para venderse
    // otra vez (devolución parcial de una línea con varios celulares).
    for (final item in input.items) {
      if (item.imeis.length > item.quantity) {
        throw SaleCheckoutValidationException(
          'La línea "${item.product.name}" devuelve '
          '${_fmtQuantity(item.quantity)} unidad(es) pero trae '
          '${item.imeis.length} IMEI(s). Selecciona exactamente cuáles '
          'equipos entraron de vuelta.',
        );
      }
    }

    final user = _client.auth.currentUser;
    if (user == null) {
      throw Exception('La sesión no es válida. Inicia sesión de nuevo.');
    }
    final branchId = await _currentBranchId();

    final payload = <String, dynamic>{
      'p_branch_id': branchId,
      'p_client_id': _nullIfEmpty(input.clientId),
      'p_original_sale_id': _nullIfEmpty(input.originalSaleId),
      'p_notes': _nullIfEmpty(input.notes),
      'p_items': input.items
          .map((item) => {
                'product_id': item.product.id,
                'quantity': item.quantity,
                // Precio REALMENTE cobrado en la venta original (o el que el
                // cajero fijó), no el precio actual del catálogo.
                'unit_price': item.unitPrice,
                // Tasa efectiva: si el producto es exento la venta original
                // cobró 0, así que la devolución no puede reembolsar ITBIS.
                'tax_rate': item.product.effectiveTaxRate,
                'imeis': item.imeis,
              })
          .toList(growable: false),
      'p_cash_session_id': _nullIfEmpty(input.cashSessionId),
      'p_refund_method': input.refundMethod,
    };

    final result = await _client.rpc('process_return', params: payload);
    if (result is! Map) {
      throw Exception('No se pudo procesar la devolución.');
    }
    final processed = ReturnProcessedResult.fromMap(
      Map<String, dynamic>.from(result),
    );
    // La devolución ya quedó hecha: si esta lectura falla, solo se pierde el
    // aviso del B04.
    try {
      final fiscal = await _returnFiscalInfo(processed.returnId);
      return processed.withCreditNote(
        ncf: fiscal.ncf,
        modifiedNcf: fiscal.modifiedNcf,
      );
    } catch (_) {
      return processed;
    }
  }

  /// NCF de la Nota de Crédito (B04) de una devolución y el NCF de la venta
  /// que modifica (migración 124). `modifiedNcf` sin `ncf` = la venta tenía
  /// comprobante pero no había secuencia B04. Sin la migración las columnas
  /// no existen (42703): los dos en null.
  Future<({String? ncf, String? modifiedNcf})> _returnFiscalInfo(
    String returnId,
  ) async {
    if (returnId.isEmpty) return (ncf: null, modifiedNcf: null);
    try {
      final rows = await _client
          .from('returns')
          .select('ncf, ncf_modificado')
          .eq('id', returnId)
          .limit(1);
      if (rows.isEmpty) return (ncf: null, modifiedNcf: null);
      final row = rows.first as Map;
      return (
        ncf: _nullIfEmpty(row['ncf']?.toString()),
        modifiedNcf: _nullIfEmpty(row['ncf_modificado']?.toString()),
      );
    } on PostgrestException catch (e) {
      if (e.code == '42703') return (ncf: null, modifiedNcf: null);
      rethrow;
    }
  }

  /// Cantidad legible en mensajes de error (3 en vez de 3.0).
  static String _fmtQuantity(double value) =>
      value == value.roundToDouble()
          ? value.toInt().toString()
          : value.toStringAsFixed(2);

  Future<String?> _currentBranchId() async {
    final result = await _client.rpc('current_branch_id');
    if (result == null) return null;
    final value = result.toString();
    return value.isEmpty ? null : value;
  }

  /// Descarga los bytes de una URL pública (ej. logo de la empresa).
  ///
  /// Si la URL apunta a Supabase Storage (`/storage/v1/object/public/<bucket>/<path>`)
  /// usa el SDK de Supabase para bajarla — funciona en todas las plataformas
  /// (incluida web), reutiliza la sesión y respeta las políticas RLS. Para
  /// URLs externas cae a `dart:io HttpClient` (no disponible en web).
  /// Devuelve `null` ante cualquier error (el recibo se imprime sin logo).
  Future<List<int>?> _downloadBytes(String? url) async {
    if (url == null || url.trim().isEmpty) return null;
    final uri = Uri.tryParse(url.trim());
    if (uri == null || !uri.hasScheme) return null;

    // Caso 1: URL pública de Supabase Storage → usar SDK (funciona en web).
    final storageRef = _parseSupabaseStoragePath(uri);
    if (storageRef != null) {
      try {
        final bytes = await _client.storage
            .from(storageRef.bucket)
            .download(storageRef.path);
        return bytes;
      } catch (error) {
        debugPrint('No se pudo bajar logo de Supabase Storage: $error');
        if (kIsWeb) return null; // En web no hay fallback HTTP.
      }
    }

    // Caso 2: URL externa → HTTP plain (sólo nativo).
    if (kIsWeb) return null;
    try {
      final client = HttpClient();
      try {
        final request = await client.getUrl(uri);
        final response = await request.close();
        if (response.statusCode != 200) {
          debugPrint(
            'GET $uri devolvió ${response.statusCode} — logo no se descargó.',
          );
          return null;
        }
        final bytes = <int>[];
        await for (final chunk in response) {
          bytes.addAll(chunk);
        }
        return bytes;
      } finally {
        client.close(force: true);
      }
    } catch (error) {
      debugPrint('Error bajando logo desde $uri: $error');
      return null;
    }
  }

  /// Extrae `(bucket, path)` de un URL público de Supabase Storage.
  /// Formato esperado: `/storage/v1/object/public/<bucket>/<path...>`.
  /// Devuelve `null` si el URL no corresponde a Storage.
  ({String bucket, String path})? _parseSupabaseStoragePath(Uri uri) {
    final segments = uri.pathSegments;
    final idx = segments.indexOf('public');
    if (idx < 0 || idx + 1 >= segments.length) return null;
    if (idx < 3) return null;
    // Verificar que el prefijo sea /storage/v1/object/public/
    if (segments[idx - 3] != 'storage' ||
        segments[idx - 2] != 'v1' ||
        segments[idx - 1] != 'object') {
      return null;
    }
    final bucket = segments[idx + 1];
    if (bucket.isEmpty || idx + 2 > segments.length) return null;
    final path = segments.sublist(idx + 2).join('/');
    if (path.isEmpty) return null;
    return (bucket: bucket, path: path);
  }
}

/// Entrada para guardar una cuenta (venta suspendida) en estado `pending`.
class HeldSaleInput {
  HeldSaleInput({
    required this.items,
    required this.receiptType,
    this.clientId,
    this.notes,
    this.disallowNoStock = false,
    this.customerRequiredForSale = false,
    this.replaceHoldSaleId,
    this.invoiceDetails = const SaleInvoiceDetails(),
  });

  final List<SaleCartItem> items;
  final String receiptType;
  final String? clientId;
  final String? notes;
  final bool disallowNoStock;
  final bool customerRequiredForSale;
  final SaleInvoiceDetails invoiceDetails;

  /// Id de la cuenta GUARDADA que esta vuelve a guardar (re-guardado de una
  /// cuenta reabierta). Si no es null, el backend reusa su mismo número, libera
  /// su stock reservado y la reemplaza. Así la cuenta conserva su número aunque
  /// se le sigan agregando productos. Null = cuenta nueva.
  final String? replaceHoldSaleId;
}

/// Resultado de guardar una cuenta como pendiente.
class HeldSaleResult {
  HeldSaleResult({
    required this.saleId,
    required this.saleNumber,
    required this.totalAmount,
    required this.itemsCount,
  });

  final String saleId;
  final String saleNumber;
  final double totalAmount;
  final int itemsCount;
}

/// Datos de una cuenta guardada listos para reabrir en el POS.
class HeldSaleDraftData {
  HeldSaleDraftData({
    required this.items,
    required this.receiptType,
    required this.notes,
    this.clientId,
    this.invoiceDetails = const SaleInvoiceDetails(),
  });

  final List<SaleCartItem> items;
  final String receiptType;
  final String notes;
  final String? clientId;
  final SaleInvoiceDetails invoiceDetails;
}

class ReturnInput {
  ReturnInput({
    required this.items,
    this.clientId,
    this.originalSaleId,
    this.notes,
    this.cashSessionId,
    this.refundMethod = 'cash',
  });

  final List<SaleCartItem> items;
  final String? clientId;
  final String? originalSaleId;
  final String? notes;

  /// Sesión de caja sobre la que se registra la devolución. Es lo que hace que
  /// un reembolso en efectivo baje el "Esperado en caja". Si es null, el RPC
  /// toma la sesión abierta más reciente del usuario (o ninguna).
  final String? cashSessionId;

  /// `cash` | `card` | `transfer` | `credit_note`. Solo `cash` saca dinero de
  /// la gaveta.
  final String refundMethod;
}

/// Resultado de buscar una venta por número para precargar una devolución.
class SaleLookupResult {
  SaleLookupResult({
    required this.saleId,
    required this.saleNumber,
    required this.status,
    required this.totalAmount,
    required this.items,
    this.clientId,
    this.ncf,
  });

  final String saleId;
  final String saleNumber;
  final String? clientId;

  /// NCF de la venta: decide si la devolución lleva B04.
  final String? ncf;

  /// `'completed' | 'credit' | 'voided' | ...` (enum `sale_status`).
  final String status;
  final double totalAmount;
  final List<SaleCartItem> items;
}

class ReturnProcessedResult {
  ReturnProcessedResult({
    required this.returnId,
    required this.returnNumber,
    required this.totalAmount,
    required this.itemsCount,
    required this.creditBalanceAdjusted,
    required this.cashRefundAmount,
    this.creditNoteNcf,
    this.modifiedNcf,
  });

  factory ReturnProcessedResult.fromMap(Map<String, dynamic> map) {
    final total = _toDoubleResult(map['total_amount']);
    final adjusted = map['credit_balance_adjusted'] == true;
    return ReturnProcessedResult(
      returnId: (map['return_id'] ?? '').toString(),
      returnNumber: (map['return_number'] ?? '').toString(),
      totalAmount: total,
      itemsCount: _toIntResult(map['items_count']),
      creditBalanceAdjusted: adjusted,
      // La versión vieja del RPC (88) no lo devuelve: si la venta original
      // era a crédito, todo el total rebajó la deuda; si no, todo se
      // reembolsa. Es la misma regla del disparador de la migración 98.
      cashRefundAmount: map['cash_refund_amount'] == null
          ? (adjusted ? 0 : total)
          : _toDoubleResult(map['cash_refund_amount']),
    );
  }

  final String returnId;
  final String returnNumber;
  final double totalAmount;
  final int itemsCount;
  final bool creditBalanceAdjusted;

  /// Lo que se le reembolsa al cliente después de rebajar la deuda de la
  /// venta original: el efectivo que sale, o el saldo a favor que queda con
  /// una nota de crédito.
  final double cashRefundAmount;

  /// NCF de la Nota de Crédito (B04), si la venta tenía comprobante serie B
  /// y la sucursal tenía secuencia (migración 124).
  final String? creditNoteNcf;

  /// NCF de la venta original que la nota modifica.
  final String? modifiedNcf;

  /// La venta tenía comprobante pero no se pudo dar el B04 (sin secuencia o
  /// agotada): la devolución quedó sin NCF.
  bool get missingCreditNoteNcf => modifiedNcf != null && creditNoteNcf == null;

  ReturnProcessedResult withCreditNote({String? ncf, String? modifiedNcf}) =>
      ReturnProcessedResult(
        returnId: returnId,
        returnNumber: returnNumber,
        totalAmount: totalAmount,
        itemsCount: itemsCount,
        creditBalanceAdjusted: creditBalanceAdjusted,
        cashRefundAmount: cashRefundAmount,
        creditNoteNcf: ncf,
        modifiedNcf: modifiedNcf,
      );
}

double _toDoubleResult(dynamic value) {
  if (value == null) return 0;
  if (value is double) return value;
  if (value is int) return value.toDouble();
  return double.tryParse(value.toString()) ?? 0;
}

int _toIntResult(dynamic value) {
  if (value == null) return 0;
  if (value is int) return value;
  if (value is double) return value.toInt();
  return int.tryParse(value.toString()) ?? 0;
}

String? _nullIfEmpty(String? value) {
  if (value == null) return null;
  final trimmed = value.trim();
  return trimmed.isEmpty ? null : trimmed;
}

/// Primer valor no vacío de la lista (tras trim), o null. Para preferir un
/// campo de configuración sobre el de la sucursal.
String? _firstNonEmpty(List<dynamic> values) {
  for (final v in values) {
    final s = v?.toString().trim();
    if (s != null && s.isNotEmpty) return s;
  }
  return null;
}

String? _buildClientDocumentLabel({
  required String? documentType,
  required String? documentNumber,
}) {
  final normalizedNumber = _nullIfEmpty(documentNumber);
  if (normalizedNumber == null) return null;

  final normalizedType = _nullIfEmpty(documentType);
  if (normalizedType == null) return normalizedNumber;

  return '${normalizedType.toUpperCase()}: $normalizedNumber';
}

double _toDouble(dynamic value) {
  if (value == null) return 0;
  if (value is double) return value;
  if (value is int) return value.toDouble();
  return double.tryParse(value.toString()) ?? 0;
}

int _toInt(dynamic value) {
  if (value == null) return 0;
  if (value is int) return value;
  if (value is double) return value.round();
  return int.tryParse(value.toString()) ?? 0;
}

