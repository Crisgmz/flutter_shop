import 'dart:convert';

import 'package:flutter_app/features/inventory/data/inventory_repository.dart';
// http llega con supabase_flutter; solo se usa para simular PostgREST.
// ignore: depend_on_referenced_packages
import 'package:http/http.dart' as http;
// ignore: depend_on_referenced_packages
import 'package:http/testing.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Repositorio contra un PostgREST simulado. [deleteError] es el código de
/// Postgres con el que falla el DELETE de `products` (`null` = se borra).
(InventoryRepository, List<http.Request>) _repo({String? deleteError}) {
  final requests = <http.Request>[];
  final http.Client mock = MockClient((request) async {
    requests.add(request);
    final path = request.url.path;
    if (path.endsWith('/rpc/current_branch_id')) {
      return _json(request, 'b1');
    }
    if (path.endsWith('/products') &&
        request.method == 'DELETE' &&
        deleteError != null) {
      return _json(
        request,
        {
          'code': deleteError,
          'message': 'update or delete on table "products" violates '
              'foreign key constraint',
          'details': null,
          'hint': null,
        },
        status: deleteError == '23503' ? 409 : 403,
      );
    }
    return _json(request, const []);
  });
  return (
    InventoryRepository(
      SupabaseClient('https://db.test', 'anon', httpClient: mock),
    ),
    requests,
  );
}

http.Response _json(http.Request request, Object body, {int status = 200}) =>
    http.Response(
      jsonEncode(body),
      status,
      headers: {'content-type': 'application/json; charset=utf-8'},
      request: request,
    );

List<http.Request> _productWrites(List<http.Request> requests) => [
      for (final r in requests)
        if (r.url.path.endsWith('/products') && r.method != 'GET') r,
    ];

void main() {
  test('sin historial se borra de verdad', () async {
    final (repo, requests) = _repo();

    expect(await repo.removeProduct('p1'), ProductRemoval.deleted);

    final writes = _productWrites(requests);
    expect(writes.map((r) => r.method), ['DELETE']);
    expect(writes.single.url.queryParameters['id'], 'eq.p1');
    expect(writes.single.url.queryParameters['branch_id'], 'eq.b1');
  });

  test('con ventas o compras (23503) se archiva, no se desactiva', () async {
    final (repo, requests) = _repo(deleteError: '23503');

    expect(await repo.removeProduct('p1'), ProductRemoval.archived);

    final writes = _productWrites(requests);
    expect(writes.map((r) => r.method), ['DELETE', 'PATCH']);
    final patch = writes.last;
    expect(patch.url.queryParameters['id'], 'eq.p1');
    final body = jsonDecode(patch.body) as Map<String, dynamic>;
    expect(body['is_active'], isFalse);
    expect(DateTime.tryParse(body['archived_at'] as String), isNotNull);
  });

  test('otro error (permiso) no archiva a escondidas', () async {
    final (repo, requests) = _repo(deleteError: '42501');

    await expectLater(
      repo.removeProduct('p1'),
      throwsA(isA<PostgrestException>()),
    );
    expect(_productWrites(requests).map((r) => r.method), ['DELETE']);
  });

  test('el inventario no lista los archivados', () async {
    final (repo, requests) = _repo();

    await repo.fetchProducts();

    final listing = requests.where(
      (r) => r.url.path.endsWith('/products') && r.method == 'GET',
    );
    expect(listing, isNotEmpty);
    for (final r in listing) {
      expect(r.url.queryParameters['archived_at'], 'is.null');
    }
  });

  test('importar no reconoce un archivado como el mismo producto', () async {
    final (repo, requests) = _repo();

    await repo.bulkUpsertProducts(const []);

    final index = requests.where(
      (r) => r.url.path.endsWith('/products') && r.method == 'GET',
    );
    expect(index, isNotEmpty);
    for (final r in index) {
      expect(r.url.queryParameters['archived_at'], 'is.null');
    }
  });
}
