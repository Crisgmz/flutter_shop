// F17 — Gates de acción por rol.
//
// La navegación ya se filtra por `allowedRoles` en cada NavItem (ver
// shell_nav_items.dart). Esto cubre el acceso a pantallas. Pero dentro de
// una pantalla hay acciones sensibles que un cashier no debería ver/usar:
// anular ventas, eliminar productos/clientes, editar precios, sellar Z,
// borrar movimientos de caja chica, etc.
//
// `RoleGate` envuelve un widget y lo oculta para roles no autorizados.
// `RoleAccess` da helpers semánticos para checks inline en `onPressed`.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../features/permissions/presentation/permissions_providers.dart';
import '../../features/shell/presentation/shell_providers.dart';

/// Código del permiso "Ver ganancia" en el catálogo (`permissions.code`).
const kReportsProfitPermission = 'reports.profit';

/// Código del permiso "Ver cuadre de caja" (`permissions.code`, migración 83).
const kCashReconciliationPermission = 'cash.reconciliation';

/// Código del permiso "Anular Ventas" (`permissions.code`). Existía en el
/// catálogo desde la migración estructural, pero nadie lo consultaba: hasta la
/// migración 88 el botón de anular no tenía gate y el RPC tampoco miraba el rol.
const kSalesVoidPermission = 'sales.void';

/// Código del permiso "Editar precio en la venta" (`permissions.code`,
/// migración 89). Sin él, el precio de la línea del carrito es de solo lectura.
const kSalesEditPricePermission = 'sales.edit_price';

/// Código del permiso "Elegir nivel de precio en la venta" (migración 91).
/// Sin él, el cajero no ve el selector de nivel (mayorista, etc.) del carrito:
/// vende al precio base o al nivel que tenga asignado el cliente.
const kSalesPriceTierPermission = 'sales.price_tier';

/// Código del permiso "Vender por debajo del precio mínimo" (migración 91).
/// El mínimo es el más bajo entre el precio base y los niveles del producto.
const kSalesBelowMinPricePermission = 'sales.below_min_price';

/// Código del permiso "Convertir proforma en comprobante" (migración 110). De
/// fábrica solo el admin; el dueño se lo puede dar a otro usuario.
const kSalesConvertProformaPermission = 'sales.convert_proforma';

/// Código del permiso "Crear y asignar cajas" (migración 119). De fábrica solo
/// el admin; el dueño se lo puede dar a un cajero.
const kCashRegistersManagePermission = 'cash.registers';

/// Código del permiso "Hacer devoluciones" (migración 120). De fábrica admin y
/// supervisor; el dueño se lo puede dar a un cajero.
const kSalesReturnPermission = 'sales.return';

/// Código del permiso "Administrar NCF" (`permissions.code`). Ningún rol lo
/// trae en `role_permissions`: en la base pasa el admin (`is_admin()`) o quien
/// tenga el override. Lo exige `resolve_uncertain_ecf_emission` (migración 101).
const kNcfManagePermission = 'ncf.manage';

/// Códigos del módulo Gastos (`permissions.code`, migración 86).
const kExpensesViewPermission = 'expenses.view';
const kExpensesCreatePermission = 'expenses.create';
const kExpensesEditPermission = 'expenses.edit';
const kExpensesDeletePermission = 'expenses.delete';

/// Snapshot inmutable del rol del usuario actual, con helpers semánticos.
class RoleAccess {
  const RoleAccess({
    required this.roleCode,
    this.permissionOverrides = const <String, bool>{},
  });

  final String roleCode;

  /// Overrides propios (`permission_code -> granted`) de la sucursal activa.
  /// Vacío = el usuario no tiene excepciones y todo sale del rol.
  final Map<String, bool> permissionOverrides;

  /// Permiso efectivo: manda el override explícito del usuario si existe; si
  /// no, el valor por defecto del rol, que es el comportamiento histórico.
  /// Sin overrides configurados, `hasPermission` devuelve siempre
  /// `roleDefault`, así que ningún gate cambia de conducta.
  bool hasPermission(String code, {required bool roleDefault}) =>
      permissionOverrides[code] ?? roleDefault;

  bool get isAdmin => roleCode == 'admin';
  bool get isSupervisor => roleCode == 'supervisor';
  bool get isCashier => roleCode == 'cashier';
  bool get isAccountant => roleCode == 'accountant';

  bool hasAny(Set<String> roles) => roles.contains(roleCode);

  // ─── Acciones gerenciales (admin + supervisor) ──────────────────────────
  bool get canVoidSale => isAdmin || isSupervisor;
  bool get canDeleteRecord => isAdmin || isSupervisor;
  bool get canEditPrices => isAdmin || isSupervisor;
  bool get canApplyDiscount => isAdmin || isSupervisor;
  bool get canManageInventoryAdjustments => isAdmin || isSupervisor;
  bool get canSealZClosure => isAdmin || isSupervisor;
  bool get canEditFiscalSettings => isAdmin;
  bool get canManageUsers => isAdmin;
  bool get canManagePettyCash => isAdmin || isSupervisor;

  // ─── Acciones operativas (todos los roles activos) ──────────────────────
  bool get canRegisterSale => !isAccountant;
  bool get canRegisterPayment => !isAccountant;

  // ─── Acciones contables ─────────────────────────────────────────────────
  bool get canViewFiscalReports => isAdmin || isAccountant;
}

/// Provider que expone el `RoleAccess` actual. Lee el rol desde
/// `shellAccessProfileProvider` (que ya combina perfil + override por
/// sucursal) y las excepciones desde `myPermissionOverridesProvider`.
final roleAccessProvider = Provider<RoleAccess>((ref) {
  final access = ref.watch(shellAccessProfileProvider).valueOrNull;
  final overrides = ref.watch(myPermissionOverridesProvider).valueOrNull;
  return RoleAccess(
    roleCode: access?.roleCode ?? 'cashier',
    permissionOverrides: overrides ?? const <String, bool>{},
  );
});

/// ¿Puede el usuario ver la ganancia (columnas/KPIs de utilidad)?
///
/// Por rol: admin, supervisor y contador sí; cajero no. Un override explícito
/// sobre `reports.profit` manda sobre el rol en ambos sentidos.
final canViewProfitProvider = Provider<bool>((ref) {
  final access = ref.watch(roleAccessProvider);
  return access.hasPermission(
    kReportsProfitPermission,
    roleDefault: access.isAdmin || access.isSupervisor || access.isAccountant,
  );
});

/// ¿Puede el usuario ver el cuadre de caja (esperado, diferencia y totales por
/// método de pago)?
///
/// Por rol: admin, supervisor y contador sí; cajero no — cierra a ciegas,
/// declarando lo que contó sin saber cuánto debería haber. Un override sobre
/// `cash.reconciliation` manda sobre el rol en ambos sentidos, que es lo que
/// permite que un negocio sí se lo muestre a su cajero.
final canViewCashReconciliationProvider = Provider<bool>((ref) {
  final access = ref.watch(roleAccessProvider);
  return access.hasPermission(
    kCashReconciliationPermission,
    roleDefault: access.isAdmin || access.isSupervisor || access.isAccountant,
  );
});

/// ¿Puede el usuario registrar un gasto nuevo?
///
/// Por rol: los cuatro roles pueden — el gasto lo hace quien está en la caja,
/// y ese dinero sale de la caja que el propio cajero cuadra. Un override sobre
/// `expenses.create` manda sobre el rol en ambos sentidos, que es lo que
/// permite al dueño quitárselo a un cajero puntual.
final canCreateExpenseProvider = Provider<bool>((ref) {
  final access = ref.watch(roleAccessProvider);
  return access.hasPermission(kExpensesCreatePermission, roleDefault: true);
});

/// ¿Puede el usuario corregir un gasto ya registrado?
///
/// Por rol: admin, supervisor y contador sí; cajero no — registra el gasto
/// pero no lo retoca después.
final canEditExpenseProvider = Provider<bool>((ref) {
  final access = ref.watch(roleAccessProvider);
  return access.hasPermission(
    kExpensesEditPermission,
    roleDefault: access.isAdmin || access.isSupervisor || access.isAccountant,
  );
});

/// ¿Puede el usuario borrar un gasto?
///
/// Por rol: solo admin y supervisor. La RLS de `public.expenses` exige lo
/// mismo (`can_manage_branch_data()`), así que conceder el override a un
/// cajero le muestra el botón pero la base de datos sigue rechazando el
/// borrado.
final canDeleteExpenseProvider = Provider<bool>((ref) {
  final access = ref.watch(roleAccessProvider);
  return access.hasPermission(
    kExpensesDeletePermission,
    roleDefault: access.canDeleteRecord,
  );
});

/// ¿Puede el usuario anular una venta?
///
/// Por rol: admin y supervisor. Un override sobre `sales.void` manda sobre el
/// rol en ambos sentidos — sirve tanto para dárselo a un cajero de confianza
/// como para quitárselo a un supervisor. `void_sale_with_stock_return` resuelve
/// el permiso con esta misma lógica, así que ocultar el botón y bloquear el RPC
/// dicen lo mismo.
final canVoidSaleProvider = Provider<bool>((ref) {
  final access = ref.watch(roleAccessProvider);
  return access.hasPermission(
    kSalesVoidPermission,
    roleDefault: access.canVoidSale,
  );
});

/// ¿Puede el usuario resolver un envío e-CF incierto (Comprobantes)?
///
/// Por rol: solo admin, igual que `has_permission('ncf.manage')` en la base.
/// Un override sobre `ncf.manage` manda en ambos sentidos.
final canManageNcfProvider = Provider<bool>((ref) {
  final access = ref.watch(roleAccessProvider);
  return access.hasPermission(
    kNcfManagePermission,
    roleDefault: access.isAdmin,
  );
});

/// ¿Puede el usuario crear cajas y elegir quién usa cada una (Ventas → "Nueva
/// caja" / "Asignar caja" y el botón de permisos de cada caja)?
///
/// Por rol: solo admin. Un override sobre `cash.registers` manda en ambos
/// sentidos: el dueño se lo da a un cajero. La RLS de `cash_registers` y
/// `cash_register_users` acepta el mismo permiso (migración 119); además deja
/// al supervisor, como siempre, aunque aquí no vea los botones sin el permiso.
final canManageCashRegistersProvider = Provider<bool>((ref) {
  final access = ref.watch(roleAccessProvider);
  return access.hasPermission(
    kCashRegistersManagePermission,
    roleDefault: access.isAdmin,
  );
});

/// ¿Puede el usuario hacer devoluciones (modo "Devolución" del POS)?
///
/// Por rol: admin y supervisor, los mismos que antes veían el modo. Un override
/// sobre `sales.return` manda en ambos sentidos: el dueño se lo da a un cajero.
/// En la base `process_return` (compartida con shop-plus) no mira el rol, así
/// que el cajero con permiso no necesita nada más allá.
final canProcessReturnProvider = Provider<bool>((ref) {
  final access = ref.watch(roleAccessProvider);
  return access.hasPermission(
    kSalesReturnPermission,
    roleDefault: access.canVoidSale,
  );
});

/// ¿Puede el usuario sobrescribir el precio de una línea del carrito?
///
/// Por rol: admin y supervisor. El cajero vende al precio del catálogo (o al
/// del nivel de precio del cliente) y ve el campo bloqueado. Un override sobre
/// `sales.edit_price` manda sobre el rol en ambos sentidos, que es lo que
/// permite dárselo a un cajero de confianza.
final canEditSalePriceProvider = Provider<bool>((ref) {
  final access = ref.watch(roleAccessProvider);
  return access.hasPermission(
    kSalesEditPricePermission,
    roleDefault: access.canEditPrices,
  );
});

/// ¿Puede el usuario elegir a mano el nivel de precio del carrito?
///
/// Por rol: admin y supervisor. Un override sobre `sales.price_tier` manda en
/// ambos sentidos: el dueño se lo da a un cajero de confianza.
final canChooseSalePriceTierProvider = Provider<bool>((ref) {
  final access = ref.watch(roleAccessProvider);
  return access.hasPermission(
    kSalesPriceTierPermission,
    roleDefault: access.canEditPrices,
  );
});

/// ¿Puede el usuario convertir una factura proforma en comprobante fiscal?
/// Por rol: solo admin; override en `sales.convert_proforma`.
final canConvertProformaProvider = Provider<bool>((ref) {
  final access = ref.watch(roleAccessProvider);
  return access.hasPermission(
    kSalesConvertProformaPermission,
    roleDefault: access.isAdmin,
  );
});

/// ¿Puede el usuario vender por debajo del precio mínimo del producto (el más
/// bajo entre el precio base y sus niveles), sea cambiando el precio o con
/// descuento? Por rol: admin y supervisor; override en `sales.below_min_price`.
final canSellBelowMinPriceProvider = Provider<bool>((ref) {
  final access = ref.watch(roleAccessProvider);
  return access.hasPermission(
    kSalesBelowMinPricePermission,
    roleDefault: access.canEditPrices,
  );
});

/// Envuelve un widget y lo oculta si el rol actual no está en `allowed`.
/// Por defecto devuelve `SizedBox.shrink()` cuando se oculta — pasar
/// `fallback` para mostrar otra cosa (ej. mensaje "sin permiso").
class RoleGate extends ConsumerWidget {
  const RoleGate({
    super.key,
    required this.allowed,
    required this.child,
    this.fallback = const SizedBox.shrink(),
  });

  final Set<String> allowed;
  final Widget child;
  final Widget fallback;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final access = ref.watch(roleAccessProvider);
    return access.hasAny(allowed) ? child : fallback;
  }
}
