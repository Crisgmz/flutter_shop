import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/tokens.dart';
import '../../../shared/widgets/app_snackbar.dart';
import '../../../shared/widgets/role_gate.dart';
import '../../auth/presentation/auth_providers.dart';
import '../../sales/data/sales_repository.dart';
import '../../users/data/users_repository.dart';
import '../../users/presentation/users_providers.dart';
import '../data/cash_register_repository.dart';
import 'cash_register_providers.dart';

/// Lo que devuelve [CashRegisterFormDialog]: nombre y quién puede usarla.
class CashRegisterFormResult {
  const CashRegisterFormResult({required this.name, required this.userIds});

  final String name;
  final List<String> userIds;
}

/// Cuadro de caja: con [cajaName] null pide el nombre de una caja nueva y
/// sus permisos; con nombre, solo los permisos de esa caja. Lo usan el
/// selector de caja de Ventas y Configuración (solo admin y supervisor, que
/// es lo que permite la base).
class CashRegisterFormDialog extends StatefulWidget {
  const CashRegisterFormDialog({
    super.key,
    this.cajaName,
    required this.users,
    required this.initiallySelected,
  });

  final String? cajaName;
  final List<UserEntity> users;
  final List<String> initiallySelected;

  @override
  State<CashRegisterFormDialog> createState() => _CashRegisterFormDialogState();
}

class _CashRegisterFormDialogState extends State<CashRegisterFormDialog> {
  final _nameController = TextEditingController();
  late final Set<String> _selected = widget.initiallySelected.toSet();
  String? _nameError;

  bool get _isNew => widget.cajaName == null;

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  void _save() {
    final name = _isNew ? _nameController.text.trim() : widget.cajaName!;
    if (name.isEmpty) {
      setState(() => _nameError = 'Escribe el nombre de la caja');
      return;
    }
    Navigator.of(context).pop(
      CashRegisterFormResult(name: name, userIds: _selected.toList()),
    );
  }

  @override
  Widget build(BuildContext context) {
    final activeUsers = widget.users.where((u) => u.isActive).toList()
      ..sort((a, b) => a.fullName.compareTo(b.fullName));

    return AlertDialog(
      title: Text(
        _isNew ? 'Nueva caja' : 'Permisos de "${widget.cajaName}"',
      ),
      content: SizedBox(
        width: 400,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_isNew) ...[
              TextField(
                controller: _nameController,
                autofocus: true,
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => _save(),
                decoration: InputDecoration(
                  labelText: 'Nombre de la caja',
                  hintText: 'Caja 1',
                  errorText: _nameError,
                ),
              ),
              const SizedBox(height: AppTokens.s16),
            ],
            Text(
              '¿Quién puede usar esta caja?',
              style: Theme.of(context).textTheme.titleSmall,
            ),
            const SizedBox(height: AppTokens.s4),
            Flexible(
              child: activeUsers.isEmpty
                  ? const Padding(
                      padding: EdgeInsets.symmetric(vertical: AppTokens.s16),
                      child: Text(
                        'No hay usuarios activos. Créalos en Usuarios.',
                      ),
                    )
                  : ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 340),
                      child: ListView(
                        shrinkWrap: true,
                        children: [
                          for (final user in activeUsers)
                            CheckboxListTile(
                              value: _selected.contains(user.id),
                              contentPadding: EdgeInsets.zero,
                              title: Text(user.fullName),
                              // Sin correo ni rol (lista de un cajero con el
                              // permiso): solo el nombre.
                              subtitle: (user.email ?? user.role).isEmpty
                                  ? null
                                  : Text(
                                      user.email ?? user.role,
                                      style: const TextStyle(fontSize: 11),
                                    ),
                              onChanged: (on) => setState(() {
                                if (on == true) {
                                  _selected.add(user.id);
                                } else {
                                  _selected.remove(user.id);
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
        FilledButton(
          onPressed: _save,
          child: Text(_isNew ? 'Crear caja' : 'Guardar'),
        ),
      ],
    );
  }
}

/// Usuarios para marcar permisos. Si no cargan, la lista sale vacía y la
/// caja se puede crear igual (los permisos se dan después).
///
/// Admin y supervisor leen los perfiles (con correo). Un cajero con el
/// permiso "Crear y asignar cajas" no puede (RLS de `profiles`): para él salen
/// los empleados activos de la sucursal de `branch_sellers()` (migración 118),
/// solo con su nombre.
Future<List<UserEntity>> _loadUsers(ProviderContainer container) async {
  final access = container.read(roleAccessProvider);
  try {
    if (access.isAdmin || access.isSupervisor) {
      return await container.read(usersListProvider.future);
    }
    final client = container.read(supabaseClientProvider);
    final sellers = await SalesRepository(client).fetchBranchSellers();
    return [
      for (final seller in sellers)
        UserEntity(
          id: seller.id,
          fullName: seller.name,
          email: null,
          phone: null,
          role: '',
          isActive: true,
          branches: const [],
        ),
    ];
  } catch (_) {
    return const [];
  }
}

/// Recarga las cajas con el contenedor (no con `ref`): sirve aunque la
/// pantalla que abrió el cuadro ya no exista.
void _invalidateCajas(ProviderContainer container) {
  container.invalidate(cashRegistersProvider);
  container.invalidate(myCashRegistersProvider);
}

/// Pide nombre y permisos, crea la caja y la devuelve (null si se canceló o
/// falló). Quien la crea viene marcado: si no, no podría abrirla.
Future<CashRegisterEntity?> createCashRegisterWithDialog(
  BuildContext context,
) async {
  final container = ProviderScope.containerOf(context, listen: false);
  final users = await _loadUsers(container);
  final me = container.read(supabaseClientProvider).auth.currentUser?.id;
  if (!context.mounted) return null;
  final result = await showDialog<CashRegisterFormResult>(
    context: context,
    builder: (_) => CashRegisterFormDialog(
      users: users,
      initiallySelected: [?me],
    ),
  );
  if (result == null || !context.mounted) return null;

  final repository = container.read(cashRegisterRepositoryProvider);
  try {
    final caja = await repository.createCashRegister(result.name);
    await repository.setCashRegisterUsers(
      cashRegisterId: caja.id,
      userIds: result.userIds,
    );
    return CashRegisterEntity(
      id: caja.id,
      name: caja.name,
      isActive: caja.isActive,
      assignedUserIds: List.unmodifiable(result.userIds),
    );
  } catch (error) {
    if (context.mounted) {
      AppSnackBar.error(context, 'No se pudo crear la caja', error);
    }
    return null;
  } finally {
    _invalidateCajas(container);
  }
}

/// Cambia quién puede usar [caja] (dar y quitar). true si se guardó.
Future<bool> editCashRegisterUsersWithDialog(
  BuildContext context,
  CashRegisterEntity caja,
) async {
  final container = ProviderScope.containerOf(context, listen: false);
  final users = await _loadUsers(container);
  if (!context.mounted) return false;
  final result = await showDialog<CashRegisterFormResult>(
    context: context,
    builder: (_) => CashRegisterFormDialog(
      cajaName: caja.name,
      users: users,
      initiallySelected: caja.assignedUserIds,
    ),
  );
  if (result == null || !context.mounted) return false;

  try {
    await container.read(cashRegisterRepositoryProvider).setCashRegisterUsers(
          cashRegisterId: caja.id,
          userIds: result.userIds,
        );
    if (context.mounted) {
      AppSnackBar.success(context, 'Permisos de "${caja.name}" guardados');
    }
    return true;
  } catch (error) {
    if (context.mounted) {
      AppSnackBar.error(context, 'No se pudieron guardar los permisos', error);
    }
    return false;
  } finally {
    _invalidateCajas(container);
  }
}

/// "Asignar caja": elegir una caja de la sucursal y, en el mismo cuadro de
/// permisos de siempre, quién puede usarla. Sirve aunque quien asigna no esté
/// en ninguna caja (sus tarjetas no le salen en Ventas). true si se guardó.
Future<bool> assignCashRegisterWithDialog(BuildContext context) async {
  final container = ProviderScope.containerOf(context, listen: false);
  final List<CashRegisterEntity> cajas;
  try {
    cajas = await container.read(cashRegistersProvider.future);
  } catch (error) {
    if (context.mounted) {
      AppSnackBar.error(context, 'No se pudieron cargar las cajas', error);
    }
    return false;
  }
  if (!context.mounted) return false;
  if (cajas.isEmpty) {
    AppSnackBar.info(context, 'No hay cajas en esta sucursal. Crea una con "Nueva caja".');
    return false;
  }

  final caja = await showDialog<CashRegisterEntity>(
    context: context,
    builder: (dialogContext) => SimpleDialog(
      title: const Text('Asignar caja'),
      children: [
        const Padding(
          padding: EdgeInsets.fromLTRB(24, 0, 24, 8),
          child: Text(
            'Elige la caja y después quién puede usarla.',
            style: TextStyle(color: AppTokens.mutedForeground),
          ),
        ),
        for (final caja in cajas)
          ListTile(
            leading: const Icon(Icons.point_of_sale_outlined),
            title: Text(caja.name),
            subtitle: Text(
              caja.assignedUserIds.isEmpty
                  ? 'Sin usuarios asignados'
                  : '${caja.assignedUserIds.length} usuario(s)',
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(dialogContext).pop(caja),
          ),
      ],
    ),
  );
  if (caja == null || !context.mounted) return false;
  return editCashRegisterUsersWithDialog(context, caja);
}
