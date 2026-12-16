import 'package:flutter/material.dart';
import 'package:flutter_app/features/cash_register/presentation/closure_print_dialog.dart';
import 'package:flutter_test/flutter_test.dart';

/// Imprimir el cierre: el cuadro deja elegir papel y con o sin detalle.
void main() {
  Future<List<(double, bool)>> open(
    WidgetTester tester, {
    bool closeOnPrint = true,
  }) async {
    final calls = <(double, bool)>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => showDialog<void>(
              context: context,
              builder: (_) => ClosurePrintDialog(
                closeOnPrint: closeOnPrint,
                onPrint: (w, detail) => calls.add((w, detail)),
              ),
            ),
            child: const Text('abrir'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('abrir'));
    await tester.pumpAndSettle();
    return calls;
  }

  testWidgets('sin detalle, 80 mm por defecto, y se cierra', (tester) async {
    final calls = await open(tester);

    await tester.tap(find.text('Imprimir sin detalle de ventas'));
    await tester.pumpAndSettle();

    expect(calls, [(80.0, false)]);
    expect(find.byType(ClosurePrintDialog), findsNothing);
  });

  testWidgets('con detalle en 58 mm', (tester) async {
    final calls = await open(tester);

    await tester.tap(find.text('58 mm'));
    await tester.pump();
    await tester.tap(find.text('Imprimir con detalle de ventas'));
    await tester.pumpAndSettle();

    expect(calls, [(58.0, true)]);
  });

  testWidgets('al cerrar la caja se queda abierto para sacar más', (
    tester,
  ) async {
    final calls = await open(tester, closeOnPrint: false);

    await tester.tap(find.text('Imprimir con detalle de ventas'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Imprimir sin detalle de ventas'));
    await tester.pumpAndSettle();

    expect(calls, [(80.0, true), (80.0, false)]);
    expect(find.text('Listo'), findsOneWidget);
  });
}
