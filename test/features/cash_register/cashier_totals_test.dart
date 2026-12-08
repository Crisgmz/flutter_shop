import 'package:flutter_app/features/cash_register/data/cash_register_repository.dart';
import 'package:flutter_test/flutter_test.dart';

/// Caja compartida: una sesión, dos cajeros. El cierre tiene que decir quién
/// vendió y quién cobró el efectivo, y la suma tiene que dar el total.
void main() {
  test('reparte ventas y efectivo por cajero y la suma da el ingreso', () {
    final sales = [
      // cajera1: 800 pagada con 1,000 en efectivo (devuelta 200).
      {
        'id': 's1',
        'total_amount': 800,
        'change_amount': 200,
        'created_by': 'c1',
      },
      // cajera1: 500 por transferencia.
      {'id': 's2', 'total_amount': 500, 'change_amount': 0, 'created_by': 'c1'},
      // cajera2: 300 pagada con 350 por tarjeta (devuelta 50 sale de gaveta).
      {
        'id': 's3',
        'total_amount': 300,
        'change_amount': 50,
        'created_by': 'c2',
      },
    ];
    final payments = [
      {
        'sale_id': 's1',
        'amount': 1000,
        'payment_method': 'cash',
        'created_by': 'c1',
      },
      {
        'sale_id': 's2',
        'amount': 500,
        'payment_method': 'transfer',
        'created_by': 'c1',
      },
      {
        'sale_id': 's3',
        'amount': 350,
        'payment_method': 'card',
        'created_by': 'c2',
      },
      // Abono de una venta vieja cobrado por cajera2 en esta sesión.
      {
        'sale_id': 'old',
        'amount': 400,
        'payment_method': 'cash',
        'created_by': 'c2',
      },
    ];
    final withdrawnBySale = {'s1': 0.0, 's2': 0.0, 's3': 50.0};

    final totals = cashierTotalsFor(
      sales: sales,
      payments: payments,
      withdrawnBySale: withdrawnBySale,
    );

    final c1 = totals.firstWhere((t) => t.userId == 'c1');
    final c2 = totals.firstWhere((t) => t.userId == 'c2');
    expect(totals.first.userId, 'c1', reason: 'ordenado por venta');
    expect((c1.salesCount, c1.salesTotal, c1.cashIncome), (2, 1300.0, 800.0));
    expect((c2.salesCount, c2.salesTotal, c2.cashIncome), (1, 300.0, 400.0));

    // Mismo número que la tarjeta "Ingreso efectivo" de la sesión.
    final session = CashSessionMetrics(
      totalPayments: 2250,
      cashPayments: 1400,
      totalExpenses: 0,
      cashExpenses: 0,
      changeGiven: 250,
      cashWithdrawnForChange: 50,
    );
    expect(c1.cashIncome + c2.cashIncome, session.cashIncome);
  });

  test('pago sin usuario queda aparte, no se le carga a nadie', () {
    final totals = cashierTotalsFor(
      sales: const [],
      payments: [
        {'amount': 100, 'payment_method': 'cash', 'created_by': null},
      ],
      withdrawnBySale: const {},
    );
    expect(totals.single.userId, '');
    expect(totals.single.cashIncome, 100);
  });

  group('staffLabel', () {
    CashSessionEntity session({String? openedBy, String? closedBy}) =>
        CashSessionEntity(
          id: 'x',
          status: closedBy == null ? 'open' : 'closed',
          openedAt: DateTime(2026, 12, 8),
          openingAmount: 0,
          expectedAmount: 0,
          closingAmount: null,
          differenceAmount: null,
          notes: null,
          closedAt: null,
          openedBy: openedBy,
          closedBy: closedBy,
        );
    const names = {'c1': 'cajera1', 'c2': 'cajera2'};

    test('la cerró otro: muestra los dos', () {
      expect(
        session(openedBy: 'c2', closedBy: 'c1').staffLabel(names),
        'cajera2 → cajera1',
      );
    });

    test('la abrió y la cerró la misma, o sigue abierta: un nombre', () {
      expect(
        session(openedBy: 'c1', closedBy: 'c1').staffLabel(names),
        'cajera1',
      );
      expect(session(openedBy: 'c1').staffLabel(names), 'cajera1');
    });

    test('sin nombre conocido: "Cajero"', () {
      expect(session(openedBy: 'zz').staffLabel(names), 'Cajero');
    });

    test('cuadre: a ciegas solo con la caja abierta y sin permiso', () {
      final open = session(openedBy: 'c1');
      final closed = session(openedBy: 'c1', closedBy: 'c1');
      expect(open.showsReconciliation(canViewLive: false), isFalse);
      expect(open.showsReconciliation(canViewLive: true), isTrue);
      expect(closed.showsReconciliation(canViewLive: false), isTrue);
    });
  });
}
