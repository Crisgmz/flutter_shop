import 'package:flutter_app/shared/widgets/role_gate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// "Hacer devoluciones" (`sales.return`, migración 120): de fábrica admin y
/// supervisor; el dueño se lo puede dar a un cajero.
void main() {
  bool canReturn(String role, [Map<String, bool> overrides = const {}]) {
    final container = ProviderContainer(
      overrides: [
        roleAccessProvider.overrideWithValue(
          RoleAccess(roleCode: role, permissionOverrides: overrides),
        ),
      ],
    );
    addTearDown(container.dispose);
    return container.read(canProcessReturnProvider);
  }

  test('de fábrica: admin y supervisor, el cajero no', () {
    expect(canReturn('admin'), isTrue);
    expect(canReturn('supervisor'), isTrue);
    expect(canReturn('cashier'), isFalse);
    expect(canReturn('accountant'), isFalse);
  });

  test('el dueño se lo da a un cajero', () {
    expect(canReturn('cashier', {kSalesReturnPermission: true}), isTrue);
  });

  test('y se lo puede quitar a un supervisor', () {
    expect(canReturn('supervisor', {kSalesReturnPermission: false}), isFalse);
  });

  test('anular ventas no da devoluciones', () {
    expect(canReturn('cashier', {kSalesVoidPermission: true}), isFalse);
  });
}
