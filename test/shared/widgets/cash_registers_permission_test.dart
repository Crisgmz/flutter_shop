import 'package:flutter_app/shared/widgets/role_gate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// "Crear y asignar cajas" (`cash.registers`, migración 119): de fábrica solo
/// el admin; el dueño se lo puede dar (o quitar) a cualquiera.
void main() {
  bool canManage(String role, [Map<String, bool> overrides = const {}]) {
    final container = ProviderContainer(
      overrides: [
        roleAccessProvider.overrideWithValue(
          RoleAccess(roleCode: role, permissionOverrides: overrides),
        ),
      ],
    );
    addTearDown(container.dispose);
    return container.read(canManageCashRegistersProvider);
  }

  test('de fábrica: solo el admin', () {
    expect(canManage('admin'), isTrue);
    expect(canManage('supervisor'), isFalse);
    expect(canManage('cashier'), isFalse);
    expect(canManage('accountant'), isFalse);
  });

  test('el dueño se lo da a un cajero', () {
    expect(canManage('cashier', {kCashRegistersManagePermission: true}), isTrue);
  });

  test('y se lo puede quitar a otro admin', () {
    expect(canManage('admin', {kCashRegistersManagePermission: false}), isFalse);
  });
}
