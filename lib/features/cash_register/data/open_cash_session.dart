import 'package:supabase_flutter/supabase_flutter.dart';

/// Sesión de caja abierta en la que cae el dinero que mueve el usuario
/// actual: la pantalla de Caja, cobros (abonos), pagos a proveedores y
/// gastos.
///
/// Un solo lugar a propósito. Antes cada módulo tenía su copia y buscaba solo
/// la sesión que abrió el usuario (`opened_by`). En una caja compartida la
/// abre un cajero y el compañero trabaja en ella, así que el abono o el gasto
/// del compañero quedaba sin sesión y fuera del cuadre de esa caja.
///
/// Orden:
/// 1. [activeSessionId] (la caja activa del POS), si sigue abierta en la
///    sucursal. Un usuario puede tener varias cajas abiertas a la vez.
/// 2. La que abrió el usuario.
/// 3. La abierta en una de sus cajas (`cash_register_users`).
///
/// Devuelve la fila con [columns], o null si no hay ninguna.
Future<Map<String, dynamic>?> findOpenCashSessionRow(
  SupabaseClient client, {
  required String branchId,
  String? activeSessionId,
  String columns = 'id',
}) async {
  final userId = client.auth.currentUser?.id;
  if (userId == null) return null;

  PostgrestFilterBuilder<List<Map<String, dynamic>>> openInBranch() => client
      .from('cash_sessions')
      .select(columns)
      .eq('branch_id', branchId)
      .eq('status', 'open');

  Map<String, dynamic>? first(List<dynamic> rows) =>
      rows.isEmpty ? null : Map<String, dynamic>.from(rows.first as Map);

  if (activeSessionId != null && activeSessionId.isNotEmpty) {
    final active = first(
      await openInBranch().eq('id', activeSessionId).limit(1),
    );
    if (active != null) return active;
  }

  final own = first(
    await openInBranch()
        .eq('opened_by', userId)
        .order('opened_at', ascending: false)
        .limit(1),
  );
  if (own != null) return own;

  final registerIds = await myCashRegisterIds(client);
  if (registerIds.isEmpty) return null;
  return first(
    await openInBranch()
        .inFilter('cash_register_id', registerIds)
        .order('opened_at', ascending: false)
        .limit(1),
  );
}

/// Cajas a las que el usuario actual está asignado (activo).
Future<List<String>> myCashRegisterIds(SupabaseClient client) async {
  final userId = client.auth.currentUser?.id;
  if (userId == null) return const [];
  final rows = await client
      .from('cash_register_users')
      .select('cash_register_id')
      .eq('user_id', userId)
      .eq('is_active', true);
  return [
    for (final r in rows)
      if ((r['cash_register_id'] ?? '').toString().isNotEmpty)
        r['cash_register_id'].toString(),
  ];
}
