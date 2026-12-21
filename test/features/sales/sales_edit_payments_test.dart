import 'package:flutter/material.dart';
import 'package:flutter_app/features/sales/data/sales_history_repository.dart';
import 'package:flutter_app/features/sales/data/sales_repository.dart';
import 'package:flutter_app/features/sales/presentation/sales_edit_page.dart';
import 'package:flutter_app/features/sales/presentation/sales_history_providers.dart';
import 'package:flutter_app/features/sales/presentation/sales_providers.dart';
import 'package:flutter_app/features/settings/data/app_settings.dart';
import 'package:flutter_app/features/settings/presentation/app_settings_providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeSettings extends AppSettingsController {
  @override
  Future<AppSettings> build() async => const AppSettings({});
}

SalesProduct _product(String id, String name, double price) => SalesProduct(
      id: id,
      name: name,
      price: price,
      cost: 0,
      taxRate: 0,
      stock: 10,
      isActive: true,
    );

SalesHistoryItem _item(String productId, String name, double price) =>
    SalesHistoryItem(
      id: 'i-$productId',
      productId: productId,
      description: name,
      quantity: 1,
      unitPrice: price,
      taxRate: 0,
      lineSubtotal: price,
      lineTax: 0,
      lineTotal: price,
    );

/// Editar venta (pedido del 21 dic): sin "Cobrada completa", el monto sigue
/// solo al total y el saldo a favor del cliente se ve bajo su nombre.
void main() {
  Future<void> open(
    WidgetTester tester, {
    required List<SalesHistoryPayment> payments,
    double creditBalance = 0,
    List<SalesHistoryItem>? items,
  }) async {
    final view = tester.view;
    view.physicalSize = const Size(1400, 2400);
    view.devicePixelRatio = 1;
    addTearDown(view.reset);
    // La fuente de `flutter test` (cuadros) desborda filas que con la fuente
    // real caben.
    final onError = FlutterError.onError;
    FlutterError.onError = (details) {
      if (details.exceptionAsString().contains('overflowed')) return;
      onError?.call(details);
    };
    addTearDown(() => FlutterError.onError = onError);

    final detail = SalesHistoryDetail(
      sale: SalesHistoryRow.fromMap({
        'id': 's1',
        'branch_id': 'b1',
        'doc_number': 'FA-000125',
        'doc_date': '2026-10-06T23:53:00Z',
        'status': 'completed',
        'total_amount': 1450,
        'paid_amount': 1450,
        'balance_due': 0,
        'client_id': 'c1',
        'client_name': 'yoel cel',
      }),
      items: items ??
          [
            _item('p1', 'pantalla zte v580', 500),
            _item('p2', 'privaci', 150),
            _item('p3', 'pantalla zte z970', 800),
          ],
      subtotal: 1450,
      taxAmount: 0,
      paymentMethod: payments.first.method,
      payments: payments,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appSettingsProvider.overrideWith(_FakeSettings.new),
          salesHistoryDetailProvider.overrideWith((ref, key) async => detail),
          salesProductsProvider.overrideWith(
            (ref) async => [
              _product('p1', 'pantalla zte v580', 500),
              _product('p2', 'privaci', 150),
              _product('p3', 'pantalla zte z970', 800),
            ],
          ),
          salesClientsProvider.overrideWith(
            (ref) async => [SalesClient(id: 'c1', fullName: 'yoel cel')],
          ),
          clientCreditBalanceProvider.overrideWith(
            (ref, clientId) async => creditBalance,
          ),
        ],
        child: const MaterialApp(
          home: Scaffold(body: SalesEditPage(saleId: 's1')),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  String amountOf(WidgetTester tester, int index) => tester
      .widgetList<TextField>(
        find.byWidgetPredicate(
          (w) => w is TextField && w.decoration?.labelText == 'Monto',
        ),
      )
      .elementAt(index)
      .controller!
      .text;

  Future<void> removeItem(WidgetTester tester, int index) async {
    await tester.tap(find.byIcon(Icons.close_rounded).at(index));
    await tester.pumpAndSettle();
  }

  testWidgets('ya no hay "Cobrada completa"', (tester) async {
    await open(
      tester,
      payments: const [SalesHistoryPayment(method: 'cash', amount: 1450)],
    );
    expect(find.text('Cobrada completa'), findsNothing);
    expect(find.text('Todo a crédito'), findsOneWidget);
  });

  testWidgets('un solo método: el monto sigue al total', (tester) async {
    await open(
      tester,
      payments: const [SalesHistoryPayment(method: 'cash', amount: 1450)],
    );
    expect(amountOf(tester, 0), '1450');

    await removeItem(tester, 2); // quita la de 800
    expect(amountOf(tester, 0), '650');
    expect(find.textContaining('Pendiente'), findsNothing);
    expect(find.text('Sobra'), findsNothing);
  });

  testWidgets('pago mixto: la última línea absorbe la diferencia',
      (tester) async {
    await open(
      tester,
      payments: const [
        SalesHistoryPayment(method: 'cash', amount: 1000),
        SalesHistoryPayment(method: 'card', amount: 450),
      ],
    );

    await removeItem(tester, 1); // quita la de 150
    expect(amountOf(tester, 0), '1000');
    expect(amountOf(tester, 1), '300');
  });

  testWidgets('con pendiente a crédito no toca los montos', (tester) async {
    await open(
      tester,
      payments: const [SalesHistoryPayment(method: 'cash', amount: 1000)],
    );
    expect(find.text('Monto (lo pendiente)'), findsOneWidget);

    await removeItem(tester, 1);
    expect(amountOf(tester, 0), '1000');
  });

  testWidgets(
      'nota de crédito que no alcanza: usa el saldo y la diferencia va en '
      'efectivo, como al facturar', (tester) async {
    // FA-000127: pagada con 800 de nota de crédito; le quedan 700 a favor
    // (1,500 disponibles para esta venta).
    await open(
      tester,
      payments: const [SalesHistoryPayment(method: 'credit_note', amount: 800)],
      creditBalance: 700,
      items: [_item('p3', 'pantalla zte z970', 800)],
    );

    await tester.tap(find.text('Agregar producto'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('pantalla zte v580').last);
    await tester.pumpAndSettle();
    // z970 800 + v580 500 = 1,300: cabe en el saldo a favor.
    expect(amountOf(tester, 0), '1300');
    // Otra v580: 1,800, ya no cabe.
    await tester.tap(find.text('Agregar producto'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('pantalla zte v580').last);
    await tester.pumpAndSettle();

    expect(amountOf(tester, 0), '1500'); // nota de crédito, hasta el saldo
    expect(amountOf(tester, 1), '300'); // diferencia en efectivo
    // Como en "Completar venta": saldo a favor arriba y lo que queda a pagar.
    expect(find.text('Saldo a favor (nota de crédito)'), findsOneWidget);
    expect(find.text('- RD\$ 1,500.00'), findsOneWidget);
    expect(find.text('Total a pagar'), findsOneWidget);
    expect(find.text('RD\$ 300.00'), findsWidgets);
    expect(find.text('Al guardar le quedan RD\$ 0.00'), findsOneWidget);
  });

  testWidgets('saldo a favor bajo el cliente y cómo queda al guardar',
      (tester) async {
    await open(
      tester,
      payments: const [SalesHistoryPayment(method: 'credit_note', amount: 1450)],
      creditBalance: 200,
    );
    expect(find.text('Saldo a favor: RD\$ 200.00'), findsOneWidget);
    expect(find.textContaining('Al guardar'), findsNothing);

    // Baja la venta 800: la nota de crédito usa 800 menos y se le devuelve.
    await removeItem(tester, 2);
    expect(find.text('Al guardar le quedan RD\$ 1,000.00'), findsOneWidget);
  });
}
