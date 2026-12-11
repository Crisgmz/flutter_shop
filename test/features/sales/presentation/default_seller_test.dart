import 'package:flutter_app/features/sales/data/sales_repository.dart';
import 'package:flutter_app/features/sales/presentation/seller_picker.dart';
import 'package:flutter_test/flutter_test.dart';

/// "Vendedor por defecto" (`emp_default_seller`) al abrir una venta.
void main() {
  const sellers = [
    SaleSeller(id: 'ana', name: 'Ana'),
    SaleSeller(id: 'luis', name: 'Luis'),
  ];

  String? pick(String mode, {String? current, String? last}) =>
      defaultSellerId(
        mode: mode,
        sellers: sellers,
        currentUserId: current,
        lastUsedId: last,
      );

  test('usuario que inició sesión', () {
    expect(pick('logged_in_user', current: 'ana', last: 'luis'), 'ana');
  });

  test('último usado; la primera vez, quien inició sesión', () {
    expect(pick('last_used', current: 'ana', last: 'luis'), 'luis');
    expect(pick('last_used', current: 'ana'), 'ana');
  });

  test('manual: nadie, el cajero lo elige', () {
    expect(pick('manual', current: 'ana', last: 'luis'), isNull);
  });

  test('solo ids que siguen en la sucursal', () {
    // El último usado ya no está: cae en quien inició sesión.
    expect(pick('last_used', current: 'ana', last: 'pedro'), 'ana');
    // Quien inició sesión no vende en esta sucursal (p. ej. admin de otra).
    expect(pick('logged_in_user', current: 'pedro'), isNull);
  });
}
