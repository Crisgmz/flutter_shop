import 'package:flutter_app/features/sales/domain/sale_checkout_service.dart';
import 'package:flutter_test/flutter_test.dart';

/// Recargo por pago con tarjeta (pedido del 8 dic 2026, migración 114).
void main() {
  CardSurcharge of({
    double due = 1000,
    double card = 0,
    double other = 0,
    double rate = 5,
  }) => CardSurcharge.of(
    due: due,
    cardPaid: card,
    otherPaid: other,
    rate: rate,
  );

  test('todo con tarjeta: 1,000 al 5% → recargo 50', () {
    final s = of(card: 1000);
    expect(s.base, 1000);
    expect(s.amount, 50);
  });

  test('pago mixto: solo la parte en tarjeta lleva recargo', () {
    final s = of(card: 400, other: 600);
    expect(s.base, 400);
    expect(s.amount, 20);
  });

  test('sin tarjeta, o con el % en 0, no hay recargo', () {
    expect(of(other: 1000).amount, 0);
    expect(of(card: 1000, rate: 0).amount, 0);
  });

  test('al cambio no se le cobra recargo', () {
    // El efectivo ya cubre la venta: la tarjeta no paga nada de ella.
    expect(of(card: 200, other: 1000).amount, 0);
    // Tarjeta de más: el recargo es sobre lo que falta, no sobre lo puesto.
    expect(of(card: 1200).amount, 50);
    expect(of(card: 500, other: 700).base, 300);
  });

  test('centavos exactos con tasa decimal', () {
    // 1,234.57 × 3.5% = 43.20995 → 43.21
    expect(of(due: 1234.57, card: 1234.57, rate: 3.5).amount, 43.21);
    // 0.10 × 5% = 0.005 → 0.01 (la mitad sube, como numeric en Postgres)
    expect(of(due: 0.10, card: 0.10).amount, 0.01);
  });

  test('etiqueta del %', () {
    expect(CardSurcharge.rateLabel(5), '5');
    expect(CardSurcharge.rateLabel(3.5), '3.5');
    expect(CardSurcharge.rateLabel(2.75), '2.75');
  });
}
