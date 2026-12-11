import 'package:flutter/material.dart';
import 'package:flutter_app/features/cash_register/data/cash_register_repository.dart';
import 'package:flutter_app/features/cash_register/presentation/cash_register_form_dialog.dart';
import 'package:flutter_app/features/users/data/users_repository.dart';
import 'package:flutter_test/flutter_test.dart';

/// Paso 7: permisos de caja (dar y QUITAR) y caja nueva desde Ventas.
void main() {
  group('cashRegisterUsersDiff', () {
    test('quitar un permiso borra su fila', () {
      final diff = cashRegisterUsersDiff(
        existing: {'ana': true, 'luis': true},
        wanted: ['ana'],
      );
      expect(diff.toDelete, {'luis'});
      expect(diff.toInsert, isEmpty);
    });

    test('dar un permiso inserta; los que se quedan no se tocan', () {
      final diff = cashRegisterUsersDiff(
        existing: {'ana': true},
        wanted: ['ana', 'luis'],
      );
      expect(diff.toDelete, isEmpty);
      expect(diff.toInsert, {'luis'});
    });

    test('una fila inactiva vieja se borra y, si se quiere, se reinserta', () {
      final diff = cashRegisterUsersDiff(
        existing: {'ana': false, 'luis': false},
        wanted: ['ana'],
      );
      expect(diff.toDelete, {'ana', 'luis'});
      expect(diff.toInsert, {'ana'});
    });

    test('quitar a todos', () {
      final diff = cashRegisterUsersDiff(
        existing: {'ana': true, 'luis': true},
        wanted: const [],
      );
      expect(diff.toDelete, {'ana', 'luis'});
      expect(diff.toInsert, isEmpty);
    });
  });

  group('CashRegisterFormDialog', () {
    UserEntity user(String id, String name) => UserEntity(
          id: id,
          fullName: name,
          email: '$id@negocio.com',
          phone: null,
          role: 'cashier',
          isActive: true,
          branches: const [],
        );

    /// Abre el cuadro; el getter devuelve lo que regresó al cerrarse.
    Future<CashRegisterFormResult? Function()> open(
      WidgetTester tester, {
      String? cajaName,
      List<String> selected = const [],
    }) async {
      CashRegisterFormResult? result;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                result = await showDialog<CashRegisterFormResult>(
                  context: context,
                  builder: (_) => CashRegisterFormDialog(
                    cajaName: cajaName,
                    users: [user('admin', 'Admin'), user('ana', 'Ana')],
                    initiallySelected: selected,
                  ),
                );
              },
              child: const Text('abrir'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('abrir'));
      await tester.pumpAndSettle();
      return () => result;
    }

    testWidgets('caja nueva: pide nombre y devuelve los marcados',
        (tester) async {
      final result = await open(tester, selected: ['admin']);

      // Sin nombre no deja crear.
      await tester.tap(find.text('Crear caja'));
      await tester.pumpAndSettle();
      expect(find.text('Escribe el nombre de la caja'), findsOneWidget);

      await tester.enterText(find.byType(TextField), '  Caja 1 ');
      await tester.tap(find.text('Ana'));
      await tester.tap(find.text('Crear caja'));
      await tester.pumpAndSettle();

      expect(result()?.name, 'Caja 1');
      expect(result()?.userIds.toSet(), {'admin', 'ana'});
    });

    testWidgets('permisos de una caja: desmarcar quita', (tester) async {
      final result =
          await open(tester, cajaName: 'Caja 1', selected: ['admin', 'ana']);
      expect(find.text('Permisos de "Caja 1"'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);

      await tester.tap(find.text('Ana'));
      await tester.tap(find.text('Guardar'));
      await tester.pumpAndSettle();

      expect(result()?.name, 'Caja 1');
      expect(result()?.userIds, ['admin']);
    });
  });
}
