import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/config/env.dart';

/// Busi Pos: con UNA sola sucursal activa, "Nombre de la compañía"
/// (`app_settings.company_name`) y el nombre de la sucursal son el mismo.
/// Cambiar uno cambia el otro, se edite desde Configuración global, desde
/// "Editar sucursal" o desde Sucursales.
///
/// Con varias sucursales cada una conserva su nombre: es lo que las distingue
/// en el selector. En las instancias Shop+ no hace nada
/// ([Env.syncsCompanyAndBranchName]).
class CompanyBranchNameSync {
  const CompanyBranchNameSync(
    this._client, {
    this.enabled = Env.syncsCompanyAndBranchName,
  });

  final SupabaseClient _client;
  final bool enabled;

  /// La única sucursal activa de la empresa actual, o null si hay 0 o varias.
  Future<({String companyId, String branchId, String name})?>
  _singleBranch() async {
    final companyId = (await _client.rpc('current_company_id'))?.toString();
    if (companyId == null || companyId.isEmpty) return null;
    final rows = await _client
        .from('branches')
        .select('id, name')
        .eq('company_id', companyId)
        .eq('is_active', true)
        .limit(2);
    if (rows.length != 1) return null;
    final row = Map<String, dynamic>.from(rows.first as Map);
    return (
      companyId: companyId,
      branchId: (row['id'] ?? '').toString(),
      name: (row['name'] ?? '').toString().trim(),
    );
  }

  /// Después de guardar el nombre de la compañía: la sucursal lo toma.
  /// Devuelve true si la renombró.
  Future<bool> branchFollowsCompany(String companyName) async {
    final name = companyName.trim();
    if (!enabled || name.isEmpty) return false;
    final single = await _singleBranch();
    if (single == null || single.name == name) return false;
    await _client
        .from('branches')
        .update({'name': name})
        .eq('id', single.branchId);
    return true;
  }

  /// Después de renombrar la sucursal [branchId]: si es la única activa, la
  /// compañía toma el nombre. Devuelve true si lo cambió.
  Future<bool> companyFollowsBranch({
    required String branchId,
    required String branchName,
  }) async {
    final name = branchName.trim();
    if (!enabled || name.isEmpty) return false;
    final single = await _singleBranch();
    if (single == null || single.branchId != branchId) return false;
    await _client
        .from('app_settings')
        .update({
          'company_name': name,
          'updated_by': _client.auth.currentUser?.id,
        })
        .eq('company_id', single.companyId);
    return true;
  }
}
