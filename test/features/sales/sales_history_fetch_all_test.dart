import 'dart:convert';

import 'package:flutter_app/features/sales/data/sales_history_repository.dart';
// http llega con supabase_flutter; solo se usa para simular PostgREST.
// ignore: depend_on_referenced_packages
import 'package:http/http.dart' as http;
// ignore: depend_on_referenced_packages
import 'package:http/testing.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// [total] ventas en `sales_history_entries`, cada una con su cliente.
/// Como PostgREST, no devuelve más de 1000 filas por petición.
(SalesHistoryRepository, List<Uri>) _repo(int total) {
  final requests = <Uri>[];
  final http.Client mock = MockClient((request) async {
    requests.add(request.url);
    final path = request.url.path;
    final params = request.url.queryParameters;
    Object body = const [];
    if (path.endsWith('/rpc/current_branch_id')) {
      body = 'b1';
    } else if (path.endsWith('/sales_history_entries')) {
      final offset = int.parse(params['offset'] ?? '0');
      final limit = int.parse(params['limit'] ?? '$total');
      final end = [offset + limit, offset + 1000, total]
          .reduce((a, b) => a < b ? a : b);
      body = [
        for (var i = offset; i < end; i++)
          {
            'entry_kind': 'sale',
            'id': 's$i',
            'branch_id': 'b1',
            'doc_number': 'FA-$i',
            'doc_date': '2026-12-01T10:00:00Z',
            'status': 'completed',
            'total_amount': 100,
            'client_id': 'c$i',
          },
      ];
    }
    return http.Response(
      jsonEncode(body),
      200,
      headers: {'content-type': 'application/json; charset=utf-8'},
      request: request,
    );
  });
  return (
    SalesHistoryRepository(
      SupabaseClient('https://db.test', 'anon', httpClient: mock),
    ),
    requests,
  );
}

List<String> _historyOffsets(List<Uri> requests) => [
      for (final u in requests)
        if (u.path.endsWith('/sales_history_entries'))
          '${u.queryParameters['offset'] ?? 0}+${u.queryParameters['limit']}',
    ];

void main() {
  test('trae todo el filtro de 1000 en 1000, no solo la página', () async {
    final (repo, requests) = _repo(2500);

    final all = await repo.fetchAll();

    expect(all.rows, hasLength(2500));
    expect(all.hasMore, isFalse);
    expect(_historyOffsets(requests), ['0+1000', '1000+1000', '2000+1000']);
  });

  test('se corta en el tope y avisa que quedaron fuera', () async {
    final (repo, requests) = _repo(2500);

    final all = await repo.fetchAll(maxRows: 1500);

    expect(all.rows, hasLength(1500));
    expect(all.rows.last.saleNumber, 'FA-1499');
    expect(all.hasMore, isTrue);
    // La segunda petición pide justo lo que falta + 1 para saber si hay más.
    expect(_historyOffsets(requests), ['0+1000', '1000+501']);
  });

  test('justo en el tope no avisa de más', () async {
    final (repo, _) = _repo(1500);
    final all = await repo.fetchAll(maxRows: 1500);
    expect(all.rows, hasLength(1500));
    expect(all.hasMore, isFalse);
  });

  test('los datos extra se piden por grupos: ninguna URL gigante', () async {
    final (repo, requests) = _repo(2500);

    await repo.fetchAll();

    final clientRequests =
        requests.where((u) => u.path.endsWith('/clients')).toList();
    // 2500 clientes en grupos de 80.
    expect(clientRequests, hasLength(32));
    for (final u in requests) {
      expect(u.toString().length, lessThan(5000), reason: u.path);
    }
  });
}
