enum PrintDocumentType {
  saleReceipt,
  fiscalInvoice,
  cashClose,
  quote,
  purchaseOrder,
  creditNote,
  paymentReceipt,
  expenseVoucher,
}

enum PrintPaperSize {
  thermal80mm,
  a4,
}

enum PrintTransportType {
  network,
  usb,
  system,
  pdf,
  agent,
}

enum PrintJobStatus {
  queued,
  processing,
  printed,
  failed,
  cancelled,
}

class PrinterProfile {
  const PrinterProfile({
    required this.id,
    required this.branchId,
    required this.code,
    required this.name,
    required this.paperSize,
    required this.transportType,
    this.driverType,
    this.endpoint,
    this.isDefault = false,
    this.isActive = true,
    this.capabilities = const <String, dynamic>{},
  });

  final String id;
  final String branchId;
  final String code;
  final String name;
  final PrintPaperSize paperSize;
  final PrintTransportType transportType;
  final String? driverType;
  final String? endpoint;
  final bool isDefault;
  final bool isActive;
  final Map<String, dynamic> capabilities;
}

class PrintTemplateProfile {
  const PrintTemplateProfile({
    required this.id,
    required this.code,
    required this.name,
    required this.documentType,
    required this.paperSize,
    required this.version,
    this.settings = const <String, dynamic>{},
    this.isDefault = false,
    this.isActive = true,
  });

  final String id;
  final String code;
  final String name;
  final PrintDocumentType documentType;
  final PrintPaperSize paperSize;
  final int version;
  final Map<String, dynamic> settings;
  final bool isDefault;
  final bool isActive;
}

class PrintRoute {
  const PrintRoute({
    required this.documentType,
    required this.paperSize,
    this.printerId,
    this.templateId,
    this.fallbackPrinterId,
    this.copies = 1,
    this.isActive = true,
  });

  final PrintDocumentType documentType;
  final PrintPaperSize paperSize;
  final String? printerId;
  final String? templateId;
  final String? fallbackPrinterId;
  final int copies;
  final bool isActive;
}

/// Nombre del negocio en el encabezado de los documentos (factura, ticket,
/// cotización, recibos, estado de cuenta): el "Nombre de la compañía" de
/// Configuración global. Si está vacío, el de la sucursal, como antes.
///
/// Paso 6 del lote del 11 dic: el cliente cambiaba el nombre de la compañía
/// y la factura seguía con el de la sucursal (`branches.name`).
String documentBusinessName({Object? companyName, Object? branchName}) {
  for (final value in [companyName, branchName]) {
    final text = value?.toString().trim() ?? '';
    if (text.isNotEmpty) return text;
  }
  return 'Sucursal';
}

class PrintBranchIdentity {
  const PrintBranchIdentity({
    required this.name,
    this.address,
    this.phone,
    this.email,
    this.taxId,
    this.logoBytes,
    this.bankInfo,
    this.signatoryName,
    this.signatoryTitle,
    this.tagline,
    this.stampBytes,
  });

  final String name;
  final String? address;
  final String? phone;
  final String? email;
  final String? taxId;

  /// Giro bajo el nombre (`app_settings.company_tagline`). Factura clásica.
  final String? tagline;

  /// Sello de la empresa (`app_settings.company_stamp_url`) para "Preparado
  /// por" en la factura clásica.
  final List<int>? stampBytes;

  /// Bytes del logo (PNG/JPG). Si está presente se muestra centrado al tope
  /// del recibo. El caller es responsable de descargarlo de
  /// `app_settings.company_logo_url`.
  final List<int>? logoBytes;

  /// Datos bancarios para pago (texto multilínea). Solo factura/cotización A4.
  final String? bankInfo;

  /// Firmante impreso sobre la línea de firma (factura/cotización A4).
  final String? signatoryName;
  final String? signatoryTitle;
}

class PrintParty {
  const PrintParty({
    required this.name,
    this.document,
    this.address,
    this.phone,
    this.email,
  });

  final String name;
  final String? document;
  final String? address;
  final String? phone;
  final String? email;
}

class PrintDocumentItem {
  const PrintDocumentItem({
    required this.description,
    required this.quantity,
    required this.unitPrice,
    required this.lineSubtotal,
    required this.lineTax,
    required this.lineTotal,
    this.sku,
    this.unitLabel,
    this.notes,
    this.lineDiscount = 0,
    this.isService,
    this.imeis = const <String>[],
    this.isItbisNorma0707 = false,
  });

  final String description;
  final double quantity;
  final double unitPrice;

  /// La línea cobra ITBIS por la Norma 07-2007 (`sale_items.itbis_mode`).
  final bool isItbisNorma0707;

  /// Base imponible de la línea: precio × cantidad menos descuento, SIN ITBIS.
  /// Así `lineTotal = lineSubtotal + lineTax` cuadra exacto en el A4.
  final double lineSubtotal;
  final double lineTax;
  final double lineTotal;
  final String? sku;
  final String? unitLabel;

  /// Nota libre de la línea (se imprime bajo la descripción, en gris).
  final String? notes;

  /// Descuento aplicado a la línea (monto, no porcentaje). 0 = sin descuento.
  final double lineDiscount;

  /// IMEIs de los equipos de la línea. Van como lista y no pegados al nombre
  /// para que cada uno salga en su propio renglón: un IMEI partido a la mitad
  /// no sirve para reclamar la garantía.
  final List<String> imeis;

  /// Primer renglón de la descripción: el nombre del artículo.
  String get descriptionTitle {
    final newline = description.indexOf('\n');
    return newline < 0 ? description : description.substring(0, newline);
  }

  /// Renglones extra de la descripción, hoy los IMEIs de los equipos
  /// vendidos ("IMEI: 3581…, 3581…"). La factura A4 dibuja el nombre en un
  /// solo renglón para que cuadre con precio y cantidad; si no pinta estos
  /// aparte, el IMEI se pierde de la factura grande aunque sí salga en el
  /// ticket.
  List<String> get descriptionDetails {
    final newline = description.indexOf('\n');
    if (newline < 0) return const [];
    return description
        .substring(newline + 1)
        .split('\n')
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .toList(growable: false);
  }

  /// Porcentaje de descuento de la línea, reconstruido desde el monto igual
  /// que lo hace el carrito al reabrir una venta guardada: la base de datos
  /// guarda `discount_amount`, no el porcentaje. Devuelve 0 si la línea no
  /// lleva descuento.
  double get discountPercent {
    final gross = quantity * unitPrice;
    if (gross <= 0 || lineDiscount <= 0) return 0;
    return (lineDiscount / gross * 100).clamp(0, 100).toDouble();
  }

  /// `products.is_service` de la línea: true = servicio, false = producto,
  /// null = no se sabe (documentos que no vienen del catálogo, como el
  /// comprobante de gasto o el recibo de abono). Solo se usa para rotular la
  /// primera columna del A4 — ver `printItemsColumnLabel`.
  final bool? isService;

  /// True si la línea trae descuento (con la misma tolerancia de centavo que
  /// usa el resto del documento impreso).
  bool get hasDiscount => lineDiscount > 0.0049;
}

class PrintPaymentLine {
  const PrintPaymentLine({required this.method, required this.amount, this.reference});

  final String method;
  final double amount;
  final String? reference;
}

class PrintTotals {
  const PrintTotals({
    required this.subtotal,
    required this.tax,
    required this.total,
    this.discount = 0,
    this.serviceCharge = 0,
    this.cardSurcharge = 0,
    this.paid = 0,
    this.balance = 0,
  });

  /// Base de los artículos, SIN el recargo por tarjeta.
  final double subtotal;
  final double tax;
  final double total;
  final double discount;
  final double serviceCharge;

  /// "Recargo Tarjeta" (migración 114): base de la línea del recargo, que no
  /// se lista con los artículos sino debajo del subtotal. Su ITBIS, si lo
  /// lleva, va en [tax]: subtotal + recargo − descuento + ITBIS = total.
  final double cardSurcharge;
  final double paid;
  final double balance;
}

/// Datos de facturación electrónica (e-CF DGII) para la representación
/// impresa. La Norma 01-2020 exige QR + código de seguridad + fecha de firma
/// digital en el comprobante que recibe el cliente.
class PrintEcfData {
  const PrintEcfData({
    this.qrUrl,
    this.securityCode,
    this.signedAt,
    this.statusMessage,
  });

  /// Contenido del QR: `public_url` de Alanube o la URL DGII construida
  /// localmente (ConsultaTimbreFC). Null si aún no hay datos para el QR.
  final String? qrUrl;
  final String? securityCode;
  final DateTime? signedAt;

  /// Mensaje a imprimir cuando todavía no hay QR ("En proceso DGII…",
  /// "e-CF no validado aún por la DGII"). Null cuando hasQr es true o no aplica.
  final String? statusMessage;

  bool get hasQr => qrUrl != null && qrUrl!.trim().isNotEmpty;
}

/// Título de una devolución según el reembolso (pedido del 21 dic 2026): si
/// salió efectivo no puede decir "nota de crédito". En mayúsculas y con
/// tildes; la plantilla térmica/A4 las quita.
String returnDocumentTitle(String? refundMethod) => switch (refundMethod) {
      'cash' => 'DEVOLUCIÓN DE EFECTIVO',
      'credit_note' => 'NOTA DE CRÉDITO O CONSUMIR',
      // Nota de crédito B04 con que se anuló la venta (migración 129).
      'void' => 'NOTA DE CRÉDITO',
      _ => 'DEVOLUCIÓN',
    };

class PrintDocumentData {
  const PrintDocumentData({
    required this.documentType,
    required this.documentNumber,
    required this.issuedAt,
    required this.branch,
    required this.items,
    required this.totals,
    this.customer,
    this.cashierName,
    this.referenceNumber,
    this.receiptTypeLabel,
    this.ncf,
    this.notes,
    this.footerMessage,
    this.payments = const <PrintPaymentLine>[],
    this.extra = const <String, dynamic>{},
    this.priceTierLabel,
    this.cashRegisterName,
    this.changeAmount,
    this.showBarcode = true,
    this.receiptTextSize = 'small',
    this.showItemCode = false,
    this.paymentTermsLabel,
    this.observation,
    this.showTax = true,
    this.qrBytes,
    this.ecf,
    this.ncfValidUntil,
    this.legalFooterText,
    this.isPendingAccount = false,
    this.isDraftPreview = false,
    this.isProforma = false,
    this.logoOnLeft = true,
    this.classicA4 = false,
    this.invoiceProject,
    this.invoiceLocation,
    this.invoiceConcept,
    this.refundMethod,
  });

  /// Devolución: cómo se le reembolsó al cliente (`returns.refund_method`).
  /// Decide el título (ver [returnDocumentTitle]). Null en lo demás.
  final String? refundMethod;

  /// La factura de venta A4 sale en formato clásico
  /// (`app_settings.invoice_a4_style = 'classic'`).
  final bool classicA4;

  /// Proyecto, Localización y Concepto de la factura clásica.
  final String? invoiceProject;
  final String? invoiceLocation;
  final String? invoiceConcept;

  final PrintDocumentType documentType;
  final String documentNumber;
  final DateTime issuedAt;
  final PrintBranchIdentity branch;
  final List<PrintDocumentItem> items;
  final PrintTotals totals;
  final PrintParty? customer;
  final String? cashierName;
  final String? referenceNumber;
  final String? receiptTypeLabel;
  final String? ncf;
  final String? notes;
  final String? footerMessage;
  final List<PrintPaymentLine> payments;
  final Map<String, dynamic> extra;

  /// Etiqueta del nivel de precio aplicado (ej. "mayorista", "minorista").
  final String? priceTierLabel;

  /// Nombre/código de la caja registradora.
  final String? cashRegisterName;

  /// Monto del cambio entregado al cliente (paid - total cuando paid > total).
  /// Si es null se omite la línea "Cambio".
  final double? changeAmount;

  /// Si false, no se imprime el código de barras al final del recibo.
  final bool showBarcode;

  /// "Tamaño del texto del recibo" (`app_settings.receipt_text_size`):
  /// `small` (el de siempre), `normal` o `large`. Solo el ticket térmico.
  final String receiptTextSize;

  /// "Mostrar id del artículo en el recibo"
  /// (`app_settings.receipt_show_item_id`): el código de cada línea
  /// ([PrintDocumentItem.sku]) debajo del nombre.
  final bool showItemCode;

  /// Etiqueta de "Forma de pago" (ej. "CONTADO", "CRÉDITO"). Factura/cotización.
  final String? paymentTermsLabel;

  /// Observación opcional impresa al pie (factura/cotización A4).
  final String? observation;

  /// Si false, se oculta la columna ITBIS y el desglose de impuestos en el
  /// PDF A4 (ventas "sin comprobante", sin impuesto, o toggle apagado).
  final bool showTax;

  /// Bytes del código QR para el pie del A4 (descargado de `company_qr_url`).
  /// Si es null, el builder usa el asset `assets/QR.png` como fallback.
  final List<int>? qrBytes;

  /// Datos e-CF (QR DGII, código de seguridad, firma). Null en documentos
  /// físicos (serie B) o ventas sin comprobante.
  final PrintEcfData? ecf;

  /// Vencimiento de la secuencia NCF usada. Se imprime bajo el NCF en el
  /// encabezado del A4 ("NCF válido hasta dd/MM/yyyy").
  final DateTime? ncfValidUntil;

  /// Texto legal al pie, junto al bloque de totales: nota de pie de factura o
  /// términos y condiciones de la cotización. No confundir con
  /// [footerMessage], que es el mensaje centrado de cortesía.
  final String? legalFooterText;

  /// Venta en estado `pending` (cuenta guardada): todavía no se cobró ni se
  /// consumió NCF. El documento impreso debe rotularse como NO fiscal para
  /// que nadie lo entregue como factura.
  final bool isPendingAccount;

  /// Vista previa de la venta ANTES de cobrarla (Completar venta): todavía no
  /// tiene número ni NCF. Solo se muestra en pantalla; lo que se imprime sale
  /// del documento real que devuelve el cobro.
  final bool isDraftPreview;

  /// Factura proforma sin convertir (migración 110): venta cobrada sin NCF.
  /// Sale titulada "FACTURA PROFORMA", con su número PRF y el aviso de que no
  /// tiene validez fiscal.
  final bool isProforma;

  /// Si true, en el A4 el logo va a la IZQUIERDA del encabezado; si false, a la
  /// derecha. Los datos de la empresa quedan centrados en ambos casos. Default
  /// true. Espeja `app_settings.invoice_logo_position`.
  /// No aplica al ticket térmico, que va todo centrado.
  final bool logoOnLeft;
}

class ThermalTicketRow {
  const ThermalTicketRow({
    this.left,
    this.right,
    this.center,
    this.emphasized = false,
    this.isDivider = false,
  });

  final String? left;
  final String? right;
  final String? center;
  final bool emphasized;
  final bool isDivider;
}

class ThermalTicketTemplate {
  const ThermalTicketTemplate({
    required this.documentType,
    required this.title,
    required this.rows,
    this.copies = 1,
  });

  final PrintDocumentType documentType;
  final String title;
  final List<ThermalTicketRow> rows;
  final int copies;
}

class A4LineItemRow {
  const A4LineItemRow({
    required this.description,
    required this.quantityLabel,
    required this.unitPriceLabel,
    required this.totalLabel,
  });

  final String description;
  final String quantityLabel;
  final String unitPriceLabel;
  final String totalLabel;
}

class A4KeyValueRow {
  const A4KeyValueRow({required this.label, required this.value, this.emphasized = false});

  final String label;
  final String value;
  final bool emphasized;
}

class A4DocumentTemplate {
  const A4DocumentTemplate({
    required this.documentType,
    required this.title,
    required this.headerRows,
    required this.customerRows,
    required this.itemRows,
    required this.totalRows,
    this.notes,
    this.footer,
  });

  final PrintDocumentType documentType;
  final String title;
  final List<A4KeyValueRow> headerRows;
  final List<A4KeyValueRow> customerRows;
  final List<A4LineItemRow> itemRows;
  final List<A4KeyValueRow> totalRows;
  final String? notes;
  final String? footer;
}

class PrintJobDraft {
  const PrintJobDraft({
    required this.branchId,
    required this.documentType,
    required this.paperSize,
    required this.payload,
    this.printerId,
    this.templateId,
    this.sourceTable,
    this.sourceId,
    this.copies = 1,
    this.idempotencyKey,
  });

  final String branchId;
  final PrintDocumentType documentType;
  final PrintPaperSize paperSize;
  final String? printerId;
  final String? templateId;
  final String? sourceTable;
  final String? sourceId;
  final int copies;
  final String? idempotencyKey;
  final Map<String, dynamic> payload;
}

class PrintJobRecord {
  const PrintJobRecord({
    required this.id,
    required this.status,
    required this.documentType,
    required this.paperSize,
    required this.payload,
    required this.createdAt,
    this.printerId,
    this.templateId,
    this.printedAt,
    this.failureReason,
  });

  final String id;
  final PrintJobStatus status;
  final PrintDocumentType documentType;
  final PrintPaperSize paperSize;
  final Map<String, dynamic> payload;
  final DateTime createdAt;
  final String? printerId;
  final String? templateId;
  final DateTime? printedAt;
  final String? failureReason;
}
