import 'dart:convert';

import 'package:flutter_app/features/sales/data/sales_history_repository.dart';
// http llega con supabase_flutter; solo se usa para simular PostgREST.
// ignore: depend_on_referenced_packages
import 'package:http/http.dart' as http;
// ignore: depend_on_referenced_packages
import 'package:http/testing.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Editar venta + forma de cobro en una sola llamada (migración 127); sin la
/// 127, como antes en dos.
void main() {
  (SalesHistoryRepository, List<String>) repo({required bool has127}) {
    final calls = <String>[];
    final http.Client mock = MockClient((request) async {
      final name = request.url.pathSegments.last;
      calls.add(name);
      if (name == 'edit_sale_with_payments' && !has127) {
        return _json(request, {
          'code': 'PGRST202',
          'message': 'Could not find the function',
        }, status: 404);
      }
      if (name == 'set_sale_payments') {
        return _json(request, {
          'status': 'completed',
          'paid_amount': 2500,
          'balance_due': 0,
        });
      }
      return _json(request, {
        'sale_id': 's1',
        'subtotal': 2500,
        'tax_amount': 0,
        'total_amount': 2500,
        'paid_amount': 2500,
        'balance_due': 0,
        'items_count': 2,
        'status': 'completed',
      });
    });
    return (
      SalesHistoryRepository(
        SupabaseClient('https://db.test', 'anon', httpClient: mock),
      ),
      calls,
    );
  }

  Future<void> save(SalesHistoryRepository history) =>
      history.editSaleWithPayments(
        saleId: 's1',
        items: const [],
        clientId: 'c1',
        payments: const [
          SalePaymentLine(method: 'credit_note', amount: 1500),
          SalePaymentLine(method: 'cash', amount: 1000),
        ],
      );

  test('con la 127: una sola llamada', () async {
    final (history, calls) = repo(has127: true);
    await save(history);
    expect(calls, ['edit_sale_with_payments']);
  });

  test('sin la 127: editar y después la forma de cobro', () async {
    final (history, calls) = repo(has127: false);
    await save(history);
    expect(calls, [
      'edit_sale_with_payments',
      'edit_sale_transactional',
      'set_sale_payments',
    ]);
    // Ya sabe que no está: la segunda vez no la vuelve a probar.
    calls.clear();
    await save(history);
    expect(calls, ['edit_sale_transactional', 'set_sale_payments']);
  });
}

http.Response _json(http.Request request, Object body, {int status = 200}) =>
    http.Response(
      jsonEncode(body),
      status,
      headers: {'content-type': 'application/json; charset=utf-8'},
      request: request,
    );
