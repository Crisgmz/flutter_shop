import 'package:supabase_flutter/supabase_flutter.dart';

/// Nombre de cada empleado, por id. La RLS de `profiles` solo deja al cajero
/// leer su propio perfil, así que se pide a `staff_display_names` (migración
/// 113), que devuelve solo el nombre de los empleados de la empresa. Si la
/// migración todavía no está corrida, cae a `profiles` (el admin igual los ve
/// todos). Es un dato accesorio: nunca tumba la pantalla ni la impresión;
/// como mucho el nombre no sale.
Future<Map<String, String>> fetchStaffNames(
  SupabaseClient client,
  Iterable<String?> userIds,
) async {
  final ids = <String>{
    for (final id in userIds)
      if (id != null && id.isNotEmpty) id,
  }.toList();
  if (ids.isEmpty) return const {};
  List<dynamic> rows;
  try {
    rows = await client.rpc(
      'staff_display_names',
      params: {'p_user_ids': ids},
    ) as List<dynamic>;
  } on PostgrestException {
    try {
      rows = await client
          .from('profiles')
          .select('id, full_name')
          .inFilter('id', ids);
    } on PostgrestException {
      return const {};
    }
  }
  return {
    for (final r in rows)
      if (((r as Map)['full_name'] ?? '').toString().trim().isNotEmpty)
        (r['id'] ?? '').toString(): r['full_name'].toString().trim(),
  };
}

/// Atajo para un solo empleado (el vendedor de una factura).
Future<String?> fetchStaffName(SupabaseClient client, String? userId) async {
  if (userId == null || userId.isEmpty) return null;
  return (await fetchStaffNames(client, [userId]))[userId];
}
