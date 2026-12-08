class SaleCheckoutService {
  const SaleCheckoutService();

  NormalizedSaleCheckout normalize(SaleCheckoutServiceInput input) {
    if (input.items.isEmpty) {
      throw const SaleCheckoutValidationException(
        'No hay productos en el carrito.',
      );
    }

    final receiptType = normalizeReceiptType(input.receiptType);

    // Una línea normalizada por línea del carrito: NO se consolidan las
    // repetidas del mismo producto. El RPC liquida `p_items` línea por línea
    // (una fila de sale_items por item), así que consolidar en Dart cambiaba
    // el redondeo del ITBIS contra el backend (dos líneas de 0.30 al 18%:
    // 0.05 + 0.05 en pantalla vs 0.11 sobre el neto sumado) y además
    // descartaba el precio unitario de la segunda línea, perdiendo dinero en
    // silencio cuando el mismo producto entraba a dos precios distintos.
    final lines = <_SaleLine>[];

    // Cantidad acumulada por producto: el tope de existencia sí se valida
    // contra la suma de todas las líneas del mismo producto, para que dos
    // líneas separadas no vendan más unidades de las que hay.
    final quantityByProduct = <String, double>{};

    for (final item in input.items) {
      final product = item.product;
      if (!product.isActive) {
        throw SaleCheckoutValidationException(
          'El producto ${product.name} no está activo.',
        );
      }
      if (item.quantity <= 0) {
        throw SaleCheckoutValidationException(
          'La cantidad de ${product.name} debe ser mayor que cero.',
        );
      }
      if (product.price < 0) {
        throw SaleCheckoutValidationException(
          'El precio de ${product.name} no es válido.',
        );
      }
      if (product.taxRate < 0 || product.taxRate > 100) {
        throw SaleCheckoutValidationException(
          'La tasa de impuesto de ${product.name} no es válida.',
        );
      }

      // Guarda app_settings.inv_disallow_no_stock — bloquea el carrito antes
      // de calcular líneas si el stock disponible <= 0 y el flag está activo.
      // Los servicios (y todo lo que no controla existencias) quedan fuera:
      // su stock siempre es 0 y bloquearlos impediría facturar mano de obra.
      if (input.disallowNoStock && product.tracksStock && product.stock <= 0) {
        throw SaleCheckoutValidationException(
          'El producto ${product.name} no tiene stock disponible.',
        );
      }

      if (item.discountAmount < 0) {
        throw SaleCheckoutValidationException(
          'El descuento de ${product.name} no es válido.',
        );
      }

      lines.add(
        _SaleLine(
          productId: product.id,
          description: product.name,
          quantity: item.quantity,
          availableStock: product.stock,
          tracksStock: product.tracksStock,
          unitPrice: round2(product.price),
          discountAmount: round2(item.discountAmount),
          // Tasa efectiva: el RPC usa
          // `case when p.is_tax_exempt then 0 else p.tax_rate end`, así que un
          // producto exento cobra 0 aunque tenga tax_rate 18 en el catálogo.
          taxRate: round2(product.effectiveTaxRate),
          priceIncludesTax: product.priceIncludesTax,
          imeis: item.imeis,
        ),
      );
      quantityByProduct[product.id] = round3(
        (quantityByProduct[product.id] ?? 0) + item.quantity,
      );
    }

    // Solo enforzamos la validación de "cantidad > stock" cuando el setting
    // global está prendido. Si el dueño permite venta sin stock, dejamos pasar
    // y que el RPC decida (con el flag por producto si aplica). Los servicios
    // nunca se validan contra stock.
    if (input.disallowNoStock) {
      for (final line in lines) {
        if (!line.tracksStock) continue;
        final requested = quantityByProduct[line.productId] ?? line.quantity;
        if (requested > line.availableStock) {
          throw SaleCheckoutValidationException(
            'Stock insuficiente para ${line.description}. Disponible: ${line.availableStock.toStringAsFixed(line.availableStock % 1 == 0 ? 0 : 3)}.',
          );
        }
      }
    }

    final normalizedLines = lines
        .map((line) {
          // Misma fórmula que el RPC (migración 76): bruto → descuento acotado
          // → neto. Exclusivo agrega el ITBIS encima del neto; ITBIS-incluido
          // lo EXTRAE del monto cobrado (total exacto). Todo en CENTAVOS
          // ENTEROS: es lo único que reproduce el redondeo de `numeric`. Con
          // doubles, 18/100 vale 0.17999...9333 y cada neto terminado en .25 o
          // .75 quedaba un centavo por debajo del RPC, lo que reventaba el
          // pago dividido con "Los pagos no cubren el total".
          final grossC = grossCents(line.quantity, line.unitPrice);
          // El descuento nunca deja la línea en negativo ni suma al total, y
          // se acota contra el MISMO bruto que usa el SQL.
          final discountC = toCents(
            line.discountAmount,
          ).clamp(0, grossC).toDouble();
          final netC = grossC - discountC;
          final inclusive = line.priceIncludesTax && line.taxRate > 0;
          final taxC = taxCents(netC, line.taxRate, inclusive: inclusive);
          final subtotalC = inclusive ? netC - taxC : netC;
          final totalC = inclusive ? netC : netC + taxC;

          return NormalizedSaleCheckoutItem(
            productId: line.productId,
            description: line.description,
            quantity: line.quantity,
            availableStock: line.availableStock,
            unitPrice: line.unitPrice,
            discountAmount: fromCents(discountC),
            taxRate: line.taxRate,
            lineSubtotal: fromCents(subtotalC),
            lineTax: fromCents(taxC),
            lineTotal: fromCents(totalC),
            imeis: line.imeis,
          );
        })
        .toList(growable: false);

    if (input.asCredit && !input.creditAllowSales) {
      throw const SaleCheckoutValidationException(
        'Las ventas a crédito están deshabilitadas en la configuración.',
      );
    }

    if (input.asCredit && input.clientId == null) {
      throw const SaleCheckoutValidationException(
        'Para ventas a crédito debe seleccionar un cliente.',
      );
    }

    if (receiptTypeNeedsFiscalClient(receiptType) && input.clientId == null) {
      throw const SaleCheckoutValidationException(
        'Debe seleccionar un cliente para este tipo de comprobante.',
      );
    }

    // Guarda app_settings.customer_required_for_sale — exige cliente para
    // cualquier venta cuando el flag está activo.
    if (input.customerRequiredForSale && input.clientId == null) {
      throw const SaleCheckoutValidationException(
        'La configuración requiere seleccionar un cliente para toda venta.',
      );
    }

    // Los totales también se suman en centavos enteros: sumar doubles de dos
    // decimales acumula error y el RPC suma numeric exacto.
    final subtotal = fromCents(
      normalizedLines.fold<double>(
        0,
        (sum, item) => sum + toCents(item.lineSubtotal),
      ),
    );
    final taxAmount = fromCents(
      normalizedLines.fold<double>(
        0,
        (sum, item) => sum + toCents(item.lineTax),
      ),
    );
    final total = fromCents(toCents(subtotal) + toCents(taxAmount));
    final saleStatus = input.asCredit ? 'credit' : 'completed';
    final paidAmount = input.asCredit ? 0.0 : total;
    final balanceDue = input.asCredit ? total : 0.0;

    return NormalizedSaleCheckout(
      receiptType: receiptType,
      asCredit: input.asCredit,
      paymentMethod: input.asCredit ? null : (input.paymentMethod ?? 'cash'),
      clientId: input.clientId,
      notes: nullIfBlank(input.notes),
      items: normalizedLines,
      subtotal: subtotal,
      taxAmount: taxAmount,
      total: total,
      saleStatus: saleStatus,
      paidAmount: paidAmount,
      balanceDue: balanceDue,
    );
  }
}

class SaleCheckoutServiceInput {
  const SaleCheckoutServiceInput({
    required this.items,
    required this.receiptType,
    required this.asCredit,
    this.paymentMethod,
    this.clientId,
    this.notes,
    this.disallowNoStock = false,
    this.customerRequiredForSale = false,
    this.creditAllowSales = true,
  });

  final List<SaleCheckoutSourceItem> items;
  final String receiptType;
  final bool asCredit;
  final String? paymentMethod;
  final String? clientId;
  final String? notes;

  /// app_settings.inv_disallow_no_stock
  final bool disallowNoStock;

  /// app_settings.customer_required_for_sale
  final bool customerRequiredForSale;

  /// app_settings.credit_allow_sales
  final bool creditAllowSales;
}

class SaleCheckoutSourceItem {
  const SaleCheckoutSourceItem({
    required this.product,
    required this.quantity,
    this.discountAmount = 0,
    this.imeis = const <String>[],
  });

  final SaleCheckoutSourceProduct product;
  final double quantity;

  /// Descuento de la línea en MONTO absoluto (no porcentaje). Viaja como monto
  /// hasta el RPC: el porcentaje redondea distinto en Dart y en Postgres y
  /// terminaría descuadrando el total contra los pagos.
  final double discountAmount;

  final List<String> imeis;
}

class SaleCheckoutSourceProduct {
  const SaleCheckoutSourceProduct({
    required this.id,
    required this.name,
    required this.price,
    required this.taxRate,
    required this.stock,
    required this.isActive,
    this.priceIncludesTax = false,
    this.tracksStock = true,
    this.isTaxExempt = false,
  });

  final String id;
  final String name;
  final double price;
  final double taxRate;
  final double stock;
  final bool isActive;

  /// Espeja `products.is_tax_exempt`. Manda sobre `taxRate`: el catálogo deja
  /// marcar "Exento de ITBIS" sin poner la tasa en 0.
  final bool isTaxExempt;

  /// Tasa que realmente se cobra. Misma regla del RPC:
  /// `case when p.is_tax_exempt then 0 else p.tax_rate end`.
  double get effectiveTaxRate => isTaxExempt ? 0 : taxRate;

  /// Si el producto controla existencias. False para servicios (mano de obra),
  /// que se venden sin importar el stock. Espeja
  /// `!products.is_service && products.track_inventory`.
  final bool tracksStock;

  /// Si true, `price` trae el ITBIS adentro: el impuesto se extrae del total
  /// (total × t/(100+t)) en vez de agregarse encima. Espeja
  /// `products.price_includes_tax`; el RPC aplica la misma fórmula.
  final bool priceIncludesTax;
}

class NormalizedSaleCheckout {
  const NormalizedSaleCheckout({
    required this.receiptType,
    required this.asCredit,
    required this.paymentMethod,
    required this.clientId,
    required this.notes,
    required this.items,
    required this.subtotal,
    required this.taxAmount,
    required this.total,
    required this.saleStatus,
    required this.paidAmount,
    required this.balanceDue,
  });

  final String receiptType;
  final bool asCredit;
  final String? paymentMethod;
  final String? clientId;
  final String? notes;
  final List<NormalizedSaleCheckoutItem> items;
  final double subtotal;
  final double taxAmount;
  final double total;
  final String saleStatus;
  final double paidAmount;
  final double balanceDue;

  List<Map<String, dynamic>> toRpcItems() {
    return items
        .map(
          (item) => <String, dynamic>{
            'product_id': item.productId,
            'description': item.description,
            'quantity': item.quantity,
            'unit_price': item.unitPrice,
            // Monto absoluto: el RPC lo acota a [0, bruto] y lo guarda en
            // sale_items.discount_amount (migración 76).
            'discount_amount': item.discountAmount,
            'tax_rate': item.taxRate,
            if (item.imeis.isNotEmpty) 'imeis': item.imeis,
          },
        )
        .toList(growable: false);
  }
}

class NormalizedSaleCheckoutItem {
  const NormalizedSaleCheckoutItem({
    required this.productId,
    required this.description,
    required this.quantity,
    required this.availableStock,
    required this.unitPrice,
    required this.discountAmount,
    required this.taxRate,
    required this.lineSubtotal,
    required this.lineTax,
    required this.lineTotal,
    this.imeis = const <String>[],
  });

  final String productId;
  final String description;
  final double quantity;
  final double availableStock;
  final double unitPrice;

  /// Descuento de la línea ya acotado a [0, bruto]. Es el valor que se manda
  /// al RPC y el que queda en `sale_items.discount_amount`.
  final double discountAmount;

  final double taxRate;
  final double lineSubtotal;
  final double lineTax;
  final double lineTotal;
  final List<String> imeis;
}

class SaleCheckoutValidationException implements Exception {
  const SaleCheckoutValidationException(this.message);

  final String message;

  @override
  String toString() => message;
}

class _SaleLine {
  _SaleLine({
    required this.productId,
    required this.description,
    required this.quantity,
    required this.availableStock,
    required this.unitPrice,
    required this.discountAmount,
    required this.taxRate,
    this.tracksStock = true,
    this.priceIncludesTax = false,
    List<String>? imeis,
  }) : imeis = [...?imeis];

  final String productId;
  final String description;
  final double quantity;
  final double availableStock;
  final bool tracksStock;
  final double unitPrice;

  /// Descuento de la línea (monto absoluto).
  final double discountAmount;

  final double taxRate;
  final bool priceIncludesTax;
  final List<String> imeis;
}

String normalizeReceiptType(String value) {
  final normalized = value
      .trim()
      .toLowerCase()
      .replaceAll('á', 'a')
      .replaceAll('é', 'e')
      .replaceAll('í', 'i')
      .replaceAll('ó', 'o')
      .replaceAll('ú', 'u')
      .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
      .replaceAll(RegExp(r'_+'), '_')
      .replaceAll(RegExp(r'^_|_$'), '');

  switch (normalized) {
    case 'proforma':
    case 'factura_proforma':
      return 'proforma';
    case '':
    case 'consumer_final':
    case 'consumidor_final':
      return 'consumer_final';
    case 'fiscal_credit':
    case 'credito_fiscal':
      return 'fiscal_credit';
    case 'governmental':
    case 'gubernamental':
      return 'governmental';
    case 'special':
    case 'regimen_especial':
      return 'special';
    case 'export':
    case 'exportacion':
      return 'export';
    default:
      throw SaleCheckoutValidationException(
        'Tipo de comprobante no soportado: $value.',
      );
  }
}

/// Factura proforma (migración 110): venta completa —ITBIS, cobro,
/// inventario— pero sin NCF. El dueño la puede convertir después en
/// comprobante fiscal.
const kProformaReceiptType = 'proforma';

/// Comprobantes que exigen un cliente con RNC/cédula: todos menos Consumidor
/// Final y la proforma. Espeja `tg_sales_assert_fiscal_client`.
bool receiptTypeNeedsFiscalClient(String receiptType) =>
    receiptType != 'consumer_final' && receiptType != kProformaReceiptType;

String? nullIfBlank(String? value) {
  if (value == null) return null;
  final trimmed = value.trim();
  return trimmed.isEmpty ? null : trimmed;
}

double round2(double value) => (value * 100).roundToDouble() / 100;
double round3(double value) => (value * 1000).roundToDouble() / 1000;

// ---------------------------------------------------------------------------
// Aritmética de dinero en CENTAVOS ENTEROS
// ---------------------------------------------------------------------------
// Postgres calcula con `numeric` (decimal exacto, redondeo de la mitad hacia
// arriba). Dart con doubles NO: 18/100 vale 0.17999999999999999333, así que
// todo neto que caiga justo en medio centavo (los terminados en .25 o .75 al
// 18%) redondeaba hacia abajo y quedaba un centavo por debajo del RPC. Lo
// mismo pasaba con el bruto de cantidades fraccionarias (0.5 × 2208.99).
// Trabajar en centavos enteros —y llevar la cantidad a milésimas enteras— hace
// que el producto sea exacto y que el .5 caiga del mismo lado que en el SQL.

/// Monto en pesos → centavos enteros (equivale a `numeric(14,2)`).
double toCents(double amount) => (amount * 100).roundToDouble();

/// Centavos enteros → monto en pesos.
double fromCents(double cents) => cents / 100;

/// Cómo se reparte una venta con el saldo a favor del cliente (notas de
/// crédito): se usa hasta cubrir el total y el resto se cobra.
///
///     nota 1,000 · compra 800   → usa 800,   paga 0,   le quedan 200
///     nota 200   · compra 700   → usa 200,   paga 500, le quedan 0
///     nota 1,000 · compra 1,400 → usa 1,000, paga 400, le quedan 0
class CreditSplit {
  const CreditSplit._({
    required this.applied,
    required this.due,
    required this.remaining,
  });

  factory CreditSplit.of({required double total, required double available}) {
    final totalC = total > 0 ? toCents(total) : 0.0;
    final availableC = available > 0 ? toCents(available) : 0.0;
    final appliedC = availableC < totalC ? availableC : totalC;
    return CreditSplit._(
      applied: fromCents(appliedC),
      due: fromCents(totalC - appliedC),
      remaining: fromCents(availableC - appliedC),
    );
  }

  /// Lo que se descuenta del saldo a favor en esta venta.
  final double applied;

  /// Lo que se cobra con otros métodos.
  final double due;

  /// Lo que le queda a favor al cliente después de la venta.
  final double remaining;
}

/// Recargo por pago con tarjeta (`app_settings.card_surcharge_rate`, migración
/// 114): un % de la parte de la venta que se paga con tarjeta. Se cobra como
/// una línea más de la venta, así que también sube el total de la factura.
///
/// Los montos de los pagos son la parte de la venta que cubre cada método,
/// sin recargo; por la tarjeta se pasa esa parte más el recargo.
///
///     venta 1,000 · 5% · todo con tarjeta            → recargo 50, total 1,050
///     venta 1,000 · 5% · 600 efectivo + 400 tarjeta  → recargo 20, total 1,020
///     venta 1,000 · 5% · 1,000 efectivo + 200 tarjeta → recargo 0: la tarjeta
///                                                       no pagó nada de la venta
class CardSurcharge {
  const CardSurcharge._({required this.base, required this.amount});

  static const none = CardSurcharge._(base: 0, amount: 0);

  factory CardSurcharge.of({
    required double due,
    required double cardPaid,
    required double otherPaid,
    required double rate,
  }) {
    if (rate <= 0 || cardPaid <= 0 || due <= 0) return none;
    // Lo que la tarjeta paga DE LA VENTA: lo que los otros métodos no cubren,
    // hasta lo que se puso en tarjeta. Lo demás es cambio, y al cambio no se
    // le cobra recargo.
    final uncoveredC = toCents(due) - toCents(otherPaid);
    final cardC = toCents(cardPaid);
    final baseC = uncoveredC <= 0
        ? 0.0
        : (uncoveredC < cardC ? uncoveredC : cardC);
    // La tasa es numeric(5,2): en centésimas enteras el cálculo es exacto.
    final rateCents = (rate * 100).roundToDouble();
    final amountC = (baseC * rateCents / 10000).roundToDouble();
    return CardSurcharge._(base: fromCents(baseC), amount: fromCents(amountC));
  }

  /// Parte de la venta que se paga con tarjeta.
  final double base;

  /// El recargo: lo que se agrega a la venta y se pasa de más por la tarjeta.
  final double amount;

  /// `5` → `"5"`, `3.5` → `"3.5"`: para "Recargo por tarjeta (5%)".
  static String rateLabel(double rate) => rate == rate.roundToDouble()
      ? rate.toStringAsFixed(0)
      : rate.toStringAsFixed(2).replaceFirst(RegExp(r'0$'), '');
}

/// Bruto de la línea en centavos: `round(unit_price × quantity, 2)`.
double grossCents(double quantity, double unitPrice) {
  // La cantidad admite hasta 3 decimales (ver [round3]); en milésimas enteras
  // el producto por los centavos del precio es exacto.
  final qtyMilli = (quantity * 1000).roundToDouble();
  return (toCents(unitPrice) * qtyMilli / 1000).roundToDouble();
}

/// ITBIS de la línea en centavos, con la fórmula del RPC.
/// [inclusive] = el precio ya trae el impuesto adentro y se EXTRAE
/// (`neto × t/(100+t)`); si no, se agrega encima (`neto × t/100`).
double taxCents(double netCents, double rate, {bool inclusive = false}) {
  if (rate <= 0 || netCents == 0) return 0;
  // La tasa es numeric(5,2): en centésimas enteras el cociente queda exacto.
  final rateCents = (rate * 100).roundToDouble();
  final denominator = inclusive ? 10000 + rateCents : 10000;
  return (netCents * rateCents / denominator).roundToDouble();
}
