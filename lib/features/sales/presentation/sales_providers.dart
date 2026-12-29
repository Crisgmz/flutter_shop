import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/supabase/transient_retry.dart';
import '../../../core/web/kv_store.dart';
import '../../auth/presentation/auth_providers.dart';
import '../data/sales_repository.dart';

final salesSearchProvider = StateProvider<String>((ref) => '');
final salesSelectedCategoryProvider = StateProvider<String?>((ref) => null);

/// Modo del POS: venta normal o registro de devolución (PRD F5).
enum PosMode { sale, returnMode }

final posModeProvider = StateProvider<PosMode>((ref) => PosMode.sale);

/// Snapshot del carrito + cabecera de la venta en curso.
///
/// El POS guarda este snapshot al salir de la pantalla (en `dispose`) y lo
/// restaura al volver (en `initState`). Así, si el cajero arma una venta y
/// navega a otra sección, no pierde lo que estaba haciendo. El provider NO es
/// autoDispose a propósito: debe sobrevivir mientras la app esté abierta.
class SaleDraft {
  const SaleDraft({
    this.items = const [],
    this.receiptType = 'consumer_final',
    this.paymentMethod,
    this.clientId,
    this.notes = '',
    this.invoiceDetails = const SaleInvoiceDetails(),
    this.heldSaleId,
    this.returnOriginalSaleId,
    this.returnOriginalSaleNumber,
    this.returnOriginalNcf,
    this.sellerId,
  });

  final List<SaleCartItem> items;
  final String receiptType;
  final String? paymentMethod;
  final String? clientId;
  final String notes;

  /// Proyecto, Localización y Concepto (factura A4 clásica).
  final SaleInvoiceDetails invoiceDetails;

  /// Venta original cargada en modo devolución. Viaja en el draft para que el
  /// enlace no se pierda si el cajero navega a otra sección (sin él, el backend
  /// no ajusta el saldo del cliente a crédito).
  final String? returnOriginalSaleId;
  final String? returnOriginalSaleNumber;

  /// NCF de esa venta: el POS muestra si la devolución lleva B04.
  final String? returnOriginalNcf;

  /// Id de la cuenta GUARDADA (venta `pending`) que se reabrió en el POS. Se
  /// setea desde el historial al "Reabrir" y viaja con el draft (sobrevive
  /// recargas en web). Al completar la venta, el POS descarta esa pendiente
  /// (devuelve su stock reservado) antes de registrar la venta real, para no
  /// duplicar la cuenta ni el stock. Null en una venta nueva normal.
  final String? heldSaleId;

  /// Vendedor elegido a mano en el POS. Null = el de "Vendedor por defecto".
  final String? sellerId;

  bool get isEmpty => items.isEmpty;
}

/// Señal de recarga del draft para un POS YA montado.
///
/// Con StatefulShellRoute, `/ventas/historial` es ruta hija de `/ventas`: el
/// POS queda vivo debajo en el stack y su `initState` (donde se hidrata el
/// carrito) no vuelve a correr al regresar con `go('/ventas')`. Quien escriba
/// [saleDraftProvider] desde fuera del POS (p. ej. "Reabrir" en el historial)
/// debe incrementar este tick; el POS lo escucha y re-hidrata su carrito.
final saleDraftReloadTickProvider = StateProvider<int>((ref) => 0);

/// El provider se hidrata del store al crearse: en web lee de localStorage,
/// así el carrito sobrevive una recarga de página (F5 / banner "Actualizar"),
/// no solo la navegación entre secciones.
final saleDraftProvider = StateProvider<SaleDraft>(
  (ref) => _decodeSaleDraft(kvRead(_saleDraftKey)) ?? const SaleDraft(),
);

const _saleDraftKey = 'bpw.sale_draft.v1';

/// Borra el borrador persistido (store global). Usar al cambiar de usuario:
/// la clave NO es por-usuario, así que sin esto el carrito del usuario anterior
/// reaparece para el siguiente. El caller debe invalidar `saleDraftProvider`.
void clearSaleDraftStore() => kvRemove(_saleDraftKey);

/// Persiste el borrador en el store. Llamar tras cada cambio del carrito.
/// Si el carrito quedó vacío y sin datos de cabecera, borra la entrada.
void saveSaleDraftToStore(SaleDraft draft) {
  if (draft.items.isEmpty &&
      draft.notes.isEmpty &&
      draft.invoiceDetails.isEmpty &&
      draft.clientId == null &&
      draft.paymentMethod == null &&
      draft.heldSaleId == null &&
      draft.returnOriginalSaleId == null &&
      draft.sellerId == null) {
    kvRemove(_saleDraftKey);
  } else {
    kvWrite(_saleDraftKey, _encodeSaleDraft(draft));
  }
}

String _encodeSaleDraft(SaleDraft d) => jsonEncode({
      'receiptType': d.receiptType,
      'paymentMethod': d.paymentMethod,
      'clientId': d.clientId,
      'notes': d.notes,
      'invoiceProject': d.invoiceDetails.project,
      'invoiceLocation': d.invoiceDetails.location,
      'invoiceConcept': d.invoiceDetails.concept,
      'heldSaleId': d.heldSaleId,
      'returnOriginalSaleId': d.returnOriginalSaleId,
      'returnOriginalSaleNumber': d.returnOriginalSaleNumber,
      'returnOriginalNcf': d.returnOriginalNcf,
      'sellerId': d.sellerId,
      'items': [
        for (final it in d.items)
          {
            'product': _salesProductToJson(it.product),
            'quantity': it.quantity,
            'unitPrice': it.unitPrice,
            'discountPct': it.discountPct,
            'imeis': it.imeis,
          },
      ],
    });

SaleDraft? _decodeSaleDraft(String? raw) {
  if (raw == null || raw.isEmpty) return null;
  try {
    final map = jsonDecode(raw) as Map<String, dynamic>;
    final items = <SaleCartItem>[
      for (final e in (map['items'] as List? ?? const []))
        if (e is Map<String, dynamic>)
          SaleCartItem(
            product:
                _salesProductFromJson(e['product'] as Map<String, dynamic>),
            quantity: (e['quantity'] as num).toDouble(),
            unitPrice: (e['unitPrice'] as num?)?.toDouble(),
            discountPct: (e['discountPct'] as num?)?.toDouble() ?? 0,
            imeis: (e['imeis'] as List?)
                    ?.map((x) => x.toString())
                    .toList(growable: false) ??
                const <String>[],
          ),
    ];
    return SaleDraft(
      items: items,
      receiptType: map['receiptType']?.toString() ?? 'consumer_final',
      paymentMethod: map['paymentMethod']?.toString(),
      clientId: map['clientId']?.toString(),
      notes: map['notes']?.toString() ?? '',
      invoiceDetails: SaleInvoiceDetails(
        project: map['invoiceProject']?.toString() ?? '',
        location: map['invoiceLocation']?.toString() ?? '',
        concept: map['invoiceConcept']?.toString() ?? '',
      ),
      heldSaleId: map['heldSaleId']?.toString(),
      returnOriginalSaleId: map['returnOriginalSaleId']?.toString(),
      returnOriginalSaleNumber: map['returnOriginalSaleNumber']?.toString(),
      returnOriginalNcf: map['returnOriginalNcf']?.toString(),
      sellerId: map['sellerId']?.toString(),
    );
  } catch (_) {
    // JSON corrupto o de una versión vieja del modelo: empezar limpio.
    return null;
  }
}

Map<String, dynamic> _salesProductToJson(SalesProduct p) => {
      'id': p.id,
      'name': p.name,
      'sku': p.sku,
      'barcode': p.barcode,
      'category_id': p.categoryId,
      'category_name': p.categoryName,
      'price': p.price,
      'cost': p.cost,
      'tax_rate': p.taxRate,
      'stock': p.stock,
      'is_active': p.isActive,
      'price_includes_tax': p.priceIncludesTax,
      // Sin esto, un borrador restaurado le vuelve a cobrar ITBIS a un
      // producto exento y la pantalla se separa del RPC.
      'is_tax_exempt': p.isTaxExempt,
      // Se persisten para que un borrador restaurado siga sabiendo que la
      // línea es un servicio y no se bloquee por falta de existencia.
      'is_service': p.isService,
      'track_inventory': p.trackInventory,
      'itbis_mode': p.itbisMode,
      'sale_unit': p.unitName,
      'price_tier_1': p.priceTier1,
      'price_tier_2': p.priceTier2,
      'price_tier_3': p.priceTier3,
      'price_tier_4': p.priceTier4,
      'price_tier_5': p.priceTier5,
      'price_tier_6': p.priceTier6,
      'price_tier_7': p.priceTier7,
      'price_tier_8': p.priceTier8,
      'price_tier_9': p.priceTier9,
      'price_tier_10': p.priceTier10,
      'image_url': p.imageUrl,
      'imeis': p.imeis,
    };

SalesProduct _salesProductFromJson(Map<String, dynamic> m) {
  // SalesProduct.fromMap deriva categoryName del mapa categoryNames; le
  // pasamos el par guardado para reconstruirlo idéntico.
  final categoryId = m['category_id']?.toString();
  final categoryName = m['category_name']?.toString();
  return SalesProduct.fromMap(m, {
    if (categoryId != null && categoryName != null) categoryId: categoryName,
  });
}

final salesRepositoryProvider = Provider<SalesRepository>((ref) {
  final client = ref.watch(supabaseClientProvider);
  return SalesRepository(client);
});

final salesCategoriesProvider = FutureProvider<List<SalesCategory>>((
  ref,
) async {
  final repository = ref.watch(salesRepositoryProvider);
  return repository.fetchCategories();
});

final salesProductsProvider = FutureProvider<List<SalesProduct>>((ref) async {
  final repository = ref.watch(salesRepositoryProvider);
  return loadWithRetry(ref, repository.fetchProducts);
});

final salesClientsProvider = FutureProvider<List<SalesClient>>((ref) async {
  final repository = ref.watch(salesRepositoryProvider);
  return repository.fetchClients();
});

/// Saldo a favor (notas de crédito) del cliente elegido en el POS. Se
/// invalida al cobrar y al dar una nota de crédito.
final clientCreditBalanceProvider =
    FutureProvider.autoDispose.family<double, String>((ref, clientId) {
  return ref.watch(salesRepositoryProvider).fetchClientCreditBalance(clientId);
});

/// ¿La sucursal tiene B04 disponible? Lo muestra el POS en modo devolución.
/// autoDispose: se vuelve a mirar cada vez que se entra al modo.
final b04SequenceAvailableProvider = FutureProvider.autoDispose<bool>((ref) {
  return ref.watch(salesRepositoryProvider).b04SequenceAvailable();
});

/// Si la base ya soporta saldo a favor (migración 98).
final creditNotesReadyProvider = FutureProvider<bool>((ref) {
  return ref.watch(salesRepositoryProvider).creditNotesReady();
});

/// Productos filtrados por búsqueda + categoría, memoizado.
///
/// Antes el POS llamaba `_filterProducts(...)` en cada `build()` — un
/// O(n) por keystroke aunque la búsqueda no hubiera cambiado. Riverpod
/// cachea el resultado mientras los inputs no cambien.
final salesFilteredProductsProvider =
    Provider<List<SalesProduct>>((ref) {
  final productsAsync = ref.watch(salesProductsProvider);
  final products = productsAsync.valueOrNull;
  if (products == null) return const <SalesProduct>[];

  final rawQuery = ref.watch(salesSearchProvider).trim().toLowerCase();
  final categoryId = ref.watch(salesSelectedCategoryProvider);

  return products.where((p) {
    // Mostramos productos aunque tengan stock 0 (se ven con cantidad 0); solo
    // ocultamos los inactivos. El bloqueo de venta sin stock, si aplica, lo
    // maneja el setting "No permitir venta sin stock" al agregar al carrito.
    if (!p.isActive) return false;
    // El recargo por tarjeta lo agrega el cobro, no se vende a mano.
    if (p.sku == kCardSurchargeSku) return false;
    if (categoryId != null && p.categoryId != categoryId) return false;
    if (rawQuery.isEmpty) return true;
    if (p.name.toLowerCase().contains(rawQuery)) return true;
    if (p.sku?.toLowerCase().contains(rawQuery) ?? false) return true;
    if (p.barcode?.toLowerCase().contains(rawQuery) ?? false) return true;
    // Búsqueda por IMEI (parcial): teclear los últimos dígitos de un equipo
    // debe encontrar el producto que lo tiene.
    for (final imei in p.imeis) {
      if (imei.toLowerCase().contains(rawQuery)) return true;
    }
    return false;
  }).toList(growable: false);
});

/// Map clientId → SalesClient para lookups O(1) en el POS.
/// Antes el POS hacía `clients.firstWhere((c) => c.id == _clientId)` en
/// cada cambio de cliente; con 1000+ clientes era O(n).
final salesClientsByIdProvider = Provider<Map<String, SalesClient>>((ref) {
  final clients = ref.watch(salesClientsProvider).valueOrNull ?? const [];
  return {for (final c in clients) c.id: c};
});
