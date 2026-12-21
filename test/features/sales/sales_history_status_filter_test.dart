import 'dart:convert';

import 'package:flutter_app/features/sales/data/sales_history_repository.dart';
// http llega con supabase_flutter; solo se usa para simular PostgREST.
// ignore: depend_on_referenced_packages
import 'package:http/http.dart' as http;
// ignore: depend_on_referenced_packages
import 'package:http/testing.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// "Pendientes" en PROLICOR moría por tiempo (57014) leyendo la vista: con
/// filtro de estado se va por `sales_history_entries_filtered` (migración
/// 121), que revisa el acceso una sola vez. La búsqueda parcial ("023168")
/// también, desde la migración 123.
void main() {
  (SalesHistoryRepository, List<http.Request>) repo({
    bool rpcExists = true,
    bool searchRpcExists = true,
  }) {
    final requests = <http.Request>[];
    final http.Client mock = MockClient((request) async {
      requests.add(request);
      final path = request.url.path;
      if (path.endsWith('/rpc/current_branch_id')) return _json(request, 'b1');
      if (path.endsWith('/rpc/sales_history_entries_filtered')) {
        final params = jsonDecode(request.body) as Map<String, dynamic>;
        if (!rpcExists ||
            (!searchRpcExists && params.containsKey('p_search'))) {
          return _json(request, {
            'code': 'PGRST202',
            'message': 'Could not find the function',
          }, status: 404);
        }
        return _json(request, [_row('s1', 'pending')]);
      }
      if (path.endsWith('/cash_sessions')) {
        return _json(request, [
          {'id': 'ses1'},
        ]);
      }
      if (path.endsWith('/sales_history_entries')) {
        return _json(request, [_row('s2', 'pending')]);
      }
      return _json(request, const <Object>[]);
    });
    return (
      SalesHistoryRepository(
        SupabaseClient('https://db.test', 'anon', httpClient: mock),
      ),
      requests,
    );
  }

  bool readsView(List<http.Request> r) =>
      r.any((x) => x.url.path.endsWith('/sales_history_entries'));
  http.Request? rpcCall(List<http.Request> r) {
    for (final x in r) {
      if (x.url.path.endsWith('/rpc/sales_history_entries_filtered')) return x;
    }
    return null;
  }

  test('Pendientes va por la función, con la página pedida', () async {
    final (history, requests) = repo();

    final page = await history.fetchPage(
      pageIndex: 1,
      filter: SalesHistoryFilter(
        statuses: const ['pending'],
        from: DateTime(2026, 12, 1),
        to: DateTime(2026, 12, 15),
      ),
    );

    expect(page.rows.single.id, 's1');
    expect(readsView(requests), isFalse);
    final body = jsonDecode(rpcCall(requests)!.body) as Map<String, dynamic>;
    expect(body['p_branch_id'], 'b1');
    expect(body['p_statuses'], ['pending']);
    expect(body['p_offset'], SalesHistoryRepository.pageSize);
    expect(body['p_limit'], SalesHistoryRepository.pageSize + 1);
    expect(body['p_from'], startsWith('2026-12-01'));
    expect(body['p_to'], '2026-12-15T23:59:59.000');
    expect(body['p_proforma_only'], isFalse);
    // Sin búsqueda no se manda: así sirve con la 121 sola.
    expect(body.containsKey('p_search'), isFalse);
  });

  test('Proformas también va por la función', () async {
    final (history, requests) = repo();

    await history.fetchPage(
      pageIndex: 0,
      filter: const SalesHistoryFilter(proformaOnly: true),
    );

    final body = jsonDecode(rpcCall(requests)!.body) as Map<String, dynamic>;
    expect(body['p_proforma_only'], isTrue);
    expect(body['p_statuses'], isNull);
    expect(readsView(requests), isFalse);
  });

  test('la caja sola también va por la función, con sus sesiones', () async {
    final (history, requests) = repo();

    await history.fetchPage(
      pageIndex: 0,
      filter: const SalesHistoryFilter(cashRegisterId: 'r1'),
    );

    final body = jsonDecode(rpcCall(requests)!.body) as Map<String, dynamic>;
    expect(body['p_session_ids'], ['ses1']);
    expect(body['p_statuses'], isNull);
    expect(readsView(requests), isFalse);
  });

  test('sin filtro de estado sigue leyendo la vista', () async {
    final (history, requests) = repo();

    await history.fetchPage(pageIndex: 0);

    expect(rpcCall(requests), isNull);
    expect(readsView(requests), isTrue);
  });

  test('buscar "023168" va por la función con el texto', () async {
    final (history, requests) = repo();

    final page = await history.fetchPage(
      pageIndex: 0,
      filter: const SalesHistoryFilter(search: ' 023168 '),
    );

    expect(page.rows.single.id, 's1');
    expect(readsView(requests), isFalse);
    final body = jsonDecode(rpcCall(requests)!.body) as Map<String, dynamic>;
    expect(body['p_search'], '023168');
    expect(body['p_statuses'], isNull);
  });

  test('un IMEI se busca en la función, no en las líneas por separado',
      () async {
    final (history, requests) = repo();

    await history.fetchPage(
      pageIndex: 0,
      filter: const SalesHistoryFilter(search: '356938035643809'),
    );

    final body = jsonDecode(rpcCall(requests)!.body) as Map<String, dynamic>;
    expect(body['p_search'], '356938035643809');
    // Las líneas se leen después para completar la fila, pero nadie filtra
    // por IMEI con la RLS (`imeis=cs.{…}`).
    expect(
      requests.any((x) => x.url.queryParameters.containsKey('imeis')),
      isFalse,
    );
  });

  test('número completo se busca exacto en la vista primero', () async {
    final (history, requests) = repo();

    final page = await history.fetchPage(
      pageIndex: 0,
      filter: const SalesHistoryFilter(search: 'fa-023168'),
    );

    expect(page.rows.single.id, 's2');
    expect(rpcCall(requests), isNull);
    final view = requests.firstWhere(
        (x) => x.url.path.endsWith('/sales_history_entries'));
    expect(view.url.queryParameters['or'], contains('doc_number.eq.FA-023168'));
  });

  test('sin la migración 123 la búsqueda cae a la vista y los filtros no',
      () async {
    final (history, requests) = repo(searchRpcExists: false);

    final page = await history.fetchPage(
      pageIndex: 0,
      filter: const SalesHistoryFilter(search: '023168'),
    );
    expect(page.rows.single.id, 's2');
    final view = requests.lastWhere(
        (x) => x.url.path.endsWith('/sales_history_entries'));
    expect(view.url.queryParameters['or'], contains('doc_number.ilike.%023168%'));

    // "Pendientes" sigue yendo por la función de la 121.
    requests.clear();
    final pending = await history.fetchPage(
      pageIndex: 0,
      filter: const SalesHistoryFilter(statuses: ['pending']),
    );
    expect(pending.rows.single.id, 's1');
    expect(readsView(requests), isFalse);
  });

  test('sin la migración 121 cae a la vista de siempre', () async {
    final (history, requests) = repo(rpcExists: false);

    final page = await history.fetchPage(
      pageIndex: 0,
      filter: const SalesHistoryFilter(statuses: ['pending']),
    );

    expect(page.rows.single.id, 's2');
    expect(readsView(requests), isTrue);
  });
}

Map<String, Object?> _row(String id, String status) => {
  'entry_kind': 'sale',
  'id': id,
  'branch_id': 'b1',
  'doc_number': 'FA-1',
  'doc_date': '2026-12-15T10:00:00Z',
  'status': status,
  'total_amount': 100,
};

http.Response _json(http.Request request, Object body, {int status = 200}) =>
    http.Response(
      jsonEncode(body),
      status,
      headers: {'content-type': 'application/json; charset=utf-8'},
      request: request,
    );
