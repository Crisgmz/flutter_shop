import 'package:flutter_app/features/sales/domain/payment_rules.dart';
import 'package:flutter_test/flutter_test.dart';

/// BEBEDIZO (25 dic 2026): la pistola escribió el código de un Four Loko en
/// el campo de Tarjeta del cobro; quedó una devuelta de 849 mil millones y
/// la caja no se pudo cerrar.
void main() {
  String? check(double due, List<(String, double)> lines) =>
      paymentLinesProblem(
        due: due,
        lines: [for (final (m, a) in lines) (method: m, amount: a)],
      );

  test('el código de barras en el campo de tarjeta no se cobra', () {
    expect(check(550, [('card', 849806001220), ('cash', 0)]), isNotNull);
  });

  test('la tarjeta no da devuelta', () {
    expect(check(550, [('card', 600)]), contains('solo sale del efectivo'));
    expect(check(550, [('transfer', 560)]), isNotNull);
    expect(check(550, [('card', 300), ('transfer', 300)]), isNotNull);
  });

  test('el código en el campo de efectivo tampoco', () {
    expect(check(185, [('cash', 701891100014)]), contains('demasiado alta'));
  });

  test('cobros normales pasan', () {
    expect(check(550, [('card', 550), ('cash', 0)]), isNull);
    expect(check(550, [('cash', 1000)]), isNull);
    expect(check(550, [('card', 300), ('cash', 500)]), isNull);
    expect(check(221516.26, [('cash', 194000), ('card', 27516.26)]), isNull);
    // Devuelta grande pero posible.
    expect(check(1500, [('cash', 50000)]), isNull);
  });
}
