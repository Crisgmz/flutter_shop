import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/tokens.dart';
import '../../../core/web/kv_store.dart';
import '../data/sales_repository.dart';
import 'sales_providers.dart';

// Vendedor de la venta en el POS: los ajustes de Empleado "Seleccionar persona
// de ventas durante la venta", "El vendedor es requerido" y "Vendedor por
// defecto" (paso 5 del lote del 11 dic 2026).

/// Empleados activos de la sucursal (RPC `branch_sellers`, migración 118).
final branchSellersProvider = FutureProvider.autoDispose<List<SaleSeller>>(
  (ref) => ref.watch(salesRepositoryProvider).fetchBranchSellers(),
);

const _lastSellerKey = 'bpw.pos_last_seller.v1';

/// Último vendedor elegido en este navegador ("Vendedor por defecto: Último
/// usado"). Si ya no está en la sucursal, [defaultSellerId] lo ignora.
String? readLastSeller() => kvRead(_lastSellerKey);

void rememberLastSeller(String sellerId) => kvWrite(_lastSellerKey, sellerId);

/// Con qué vendedor arranca cada venta según "Vendedor por defecto"
/// (`app_settings.emp_default_seller`):
///   - `logged_in_user`: quien inició sesión.
///   - `last_used`: el último elegido; la primera vez, quien inició sesión.
///   - `manual`: nadie; el cajero lo elige en cada venta.
/// Solo devuelve ids que están en [sellers].
String? defaultSellerId({
  required String mode,
  required List<SaleSeller> sellers,
  String? currentUserId,
  String? lastUsedId,
}) {
  bool listed(String? id) => id != null && sellers.any((s) => s.id == id);
  final current = listed(currentUserId) ? currentUserId : null;
  return switch (mode) {
    'manual' => null,
    'last_used' => listed(lastUsedId) ? lastUsedId : current,
    _ => current,
  };
}

/// Selector de vendedor del carrito.
class SellerPicker extends StatelessWidget {
  const SellerPicker({
    super.key,
    required this.sellers,
    required this.selectedId,
    required this.isRequired,
    required this.onChanged,
  });

  final List<SaleSeller> sellers;
  final String? selectedId;
  final bool isRequired;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final value =
        sellers.any((s) => s.id == selectedId) ? selectedId : null;
    return InputDecorator(
      decoration: InputDecoration(
        labelText: isRequired ? 'Vendedor *' : 'Vendedor',
        prefixIcon: const Icon(Icons.badge_outlined, size: 18),
        isDense: true,
        border: const OutlineInputBorder(),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: AppTokens.s12,
          vertical: AppTokens.s8,
        ),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          value: value,
          isExpanded: true,
          isDense: true,
          hint: Text(
            sellers.isEmpty ? 'Sin empleados en la sucursal' : 'Elegir vendedor',
          ),
          items: [
            for (final seller in sellers)
              DropdownMenuItem(
                value: seller.id,
                child: Text(
                  seller.name.isEmpty ? 'Sin nombre' : seller.name,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
          ],
          onChanged: (id) {
            if (id != null) onChanged(id);
          },
        ),
      ),
    );
  }
}
