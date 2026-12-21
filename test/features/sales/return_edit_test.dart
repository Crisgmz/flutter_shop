import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_app/features/sales/data/sales_history_repository.dart';
import 'package:flutter_app/features/sales/presentation/return_edit_dialog.dart';
import 'package:flutter_app/features/sales/presentation/sales_history_providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
// http llega con supabase_flutter; solo se usa para simular PostgREST.
// ignore: depend_on_referenced_packages
import 'package:http/http.dart' as http;
// ignore: depend_on_referenced_packages
import 'package:http/testing.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Editar devolución (migración 126). Caso real NC-00001: el cajero puso en
/// precio 0 lo que el cliente NO devolvió y entró stock fantasma; se corrige
/// quitando esas líneas.
void main() {
  (SalesHistoryRepository, List<http.Request>) repo({
    Map<String, Object?>? rpcError,
  }) {
    final requests = <http.Request>[];
    final http.Client mock = MockClient((request) async {
      requests.add(request);
      final path = request.url.path;
      if (path.endsWith('/rpc/current_branch_id')) return _json(request, 'b1');
      if (path.endsWith('/rpc/edit_return_transactional')) {
        if (rpcError != null) return _json(request, rpcError, status: 400);
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        return _json(request, {
          'return_id': body['p_return_id'],
          'return_number': 'NC-00001',
          'previous_total': 16956.66,
          'total_amount': 16956.66,
          'items_count': (body['p_items'] as List).length,
          'refund_method': body['p_refund_method'],
        });
      }
      if (path.endsWith('/returns')) {
        return _json(request, [
          {
            'id': 'r1',
            'branch_id': 'b1',
            'return_number': 'NC-00001',
            'return_date': '2026-10-10T12:00:00Z',
            'client_id': 'c1',
            'notes': null,
            'subtotal': 14370.05,
            'tax_amount': 2586.61,
            'total_amount': 16956.66,
            'refund_method': 'credit_note',
          },
        ]);
      }
      if (path.endsWith('/return_items')) {
        return _json(request, [
          _item('i1', 'HENNESSY', 4, 2600),
          _item('i2', 'ROYAL SALUTE 21', 1, 0),
          _item('i3', 'IPHONE', 2, 500, imeis: ['I1', 'I2']),
        ]);
      }
      if (path.endsWith('/clients')) {
        return _json(request, [
          {'full_name': 'Cliente'},
        ]);
      }
      return _json(request, const <Object>[]);
    });
    return (
      SalesHistoryRepository(
        SupabaseClient(
          'https://db.test',
          'anon',
          httpClient: mock,
          // Sin el temporizador de renovación de sesión (testWidgets falla si
          // queda un Timer vivo).
          authOptions: const AuthClientOptions(autoRefreshToken: false),
        ),
      ),
      requests,
    );
  }

  http.Request? rpcCall(List<http.Request> r) {
    for (final x in r) {
      if (x.url.path.endsWith('/rpc/edit_return_transactional')) return x;
    }
    return null;
  }

  test('editReturn manda solo las líneas que quedan', () async {
    final (history, requests) = repo();

    final result = await history.editReturn(
      returnId: 'r1',
      lines: const [
        ReturnEditLine(id: 'i1', quantity: 4, unitPrice: 2600),
        ReturnEditLine(id: 'i3', quantity: 1, unitPrice: 500, imeis: ['I1']),
      ],
      refundMethod: 'credit_note',
      notes: 'corregida',
    );

    final body = jsonDecode(rpcCall(requests)!.body) as Map<String, dynamic>;
    expect(body['p_return_id'], 'r1');
    expect(body['p_refund_method'], 'credit_note');
    expect(body['p_notes'], 'corregida');
    expect(body['p_items'], [
      {'id': 'i1', 'quantity': 4.0, 'unit_price': 2600.0, 'imeis': <String>[]},
      {
        'id': 'i3',
        'quantity': 1.0,
        'unit_price': 500.0,
        'imeis': ['I1'],
      },
    ]);
    expect(result.returnNumber, 'NC-00001');
    expect(result.itemsCount, 2);
  });

  Future<List<http.Request>> openDialog(
    WidgetTester tester, {
    Map<String, Object?>? rpcError,
  }) async {
    final (history, requests) = repo(rpcError: rpcError);
    await tester.binding.setSurfaceSize(const Size(1000, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [salesHistoryRepositoryProvider.overrideWithValue(history)],
        child: const MaterialApp(
          home: Scaffold(body: ReturnEditDialog(returnId: 'r1')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return requests;
  }

  testWidgets('línea en precio 0 no deja guardar hasta quitarla',
      (tester) async {
    final requests = await openDialog(tester);
    expect(find.text('Editar devolución NC-00001'), findsOneWidget);

    await tester.tap(find.text('Guardar'));
    await tester.pumpAndSettle();
    expect(find.textContaining('El precio de "ROYAL SALUTE 21"'), findsOneWidget);
    expect(rpcCall(requests), isNull);

    // Desmarcar la línea fantasma (2da casilla) y guardar.
    await tester.tap(find.byType(Checkbox).at(1));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Guardar'));
    await tester.pumpAndSettle();

    final body = jsonDecode(rpcCall(requests)!.body) as Map<String, dynamic>;
    final items = (body['p_items'] as List).cast<Map<String, dynamic>>();
    expect(items.map((i) => i['id']), ['i1', 'i3']);
    expect(items.last['imeis'], ['I1', 'I2']);
    expect(body['p_refund_method'], 'credit_note');
  });

  testWidgets('desmarcar un IMEI baja la cantidad de esa línea',
      (tester) async {
    final requests = await openDialog(tester);

    await tester.tap(find.byType(Checkbox).at(1));
    await tester.tap(find.widgetWithText(FilterChip, 'I2'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Guardar'));
    await tester.pumpAndSettle();

    final body = jsonDecode(rpcCall(requests)!.body) as Map<String, dynamic>;
    final iphone = (body['p_items'] as List)
        .cast<Map<String, dynamic>>()
        .firstWhere((i) => i['id'] == 'i3');
    expect(iphone['quantity'], 1.0);
    expect(iphone['imeis'], ['I1']);
  });

  testWidgets('el error de la base se ve en el cuadro', (tester) async {
    await openDialog(
      tester,
      rpcError: {
        'code': 'P0001',
        'message': 'El cliente ya usó parte del saldo a favor de esta nota.',
      },
    );

    await tester.tap(find.byType(Checkbox).at(1));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Guardar'));
    await tester.pumpAndSettle();

    expect(
      find.text('El cliente ya usó parte del saldo a favor de esta nota.'),
      findsOneWidget,
    );
    expect(find.text('Editar devolución NC-00001'), findsOneWidget);
  });
}

Map<String, Object?> _item(
  String id,
  String name,
  double qty,
  double price, {
  List<String> imeis = const [],
}) =>
    {
      'id': id,
      'product_id': 'p-$id',
      'description': name,
      'quantity': qty,
      'unit_price': price,
      'tax_rate': 18,
      'line_subtotal': 0,
      'line_tax': 0,
      'line_total': qty * price,
      'imeis': imeis,
    };

http.Response _json(http.Request request, Object body, {int status = 200}) =>
    http.Response(
      jsonEncode(body),
      status,
      headers: {'content-type': 'application/json; charset=utf-8'},
      request: request,
    );
