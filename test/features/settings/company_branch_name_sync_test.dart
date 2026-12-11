import 'dart:convert';

import 'package:flutter_app/features/settings/data/company_branch_name_sync.dart';
// http llega con supabase_flutter; solo se usa para simular PostgREST.
// ignore: depend_on_referenced_packages
import 'package:http/http.dart' as http;
// ignore: depend_on_referenced_packages
import 'package:http/testing.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Sincronización contra un PostgREST simulado. [branches] son las sucursales
/// ACTIVAS de la empresa c1.
(CompanyBranchNameSync, List<http.Request>) _sync(
  List<Map<String, String>> branches, {
  bool enabled = true,
}) {
  final requests = <http.Request>[];
  final http.Client mock = MockClient((request) async {
    requests.add(request);
    final path = request.url.path;
    if (path.endsWith('/rpc/current_company_id')) return _json(request, 'c1');
    if (path.endsWith('/branches') && request.method == 'GET') {
      return _json(request, branches);
    }
    return _json(request, const []);
  });
  return (
    CompanyBranchNameSync(
      SupabaseClient('https://db.test', 'anon', httpClient: mock),
      enabled: enabled,
    ),
    requests,
  );
}

http.Response _json(http.Request request, Object body) => http.Response(
  jsonEncode(body),
  200,
  headers: {'content-type': 'application/json; charset=utf-8'},
  request: request,
);

List<http.Request> _writes(List<http.Request> requests, String table) => [
  for (final r in requests)
    if (r.url.path.endsWith('/$table') && r.method == 'PATCH') r,
];

void main() {
  group('la sucursal toma el nombre de la compañía', () {
    test('con una sola sucursal la renombra', () async {
      final (sync, requests) = _sync([
        {'id': 'b1', 'name': 'Sucursal principal'},
      ]);

      expect(await sync.branchFollowsCompany('  Prueba SRL '), isTrue);

      final writes = _writes(requests, 'branches');
      expect(writes, hasLength(1));
      expect(writes.single.url.queryParameters['id'], 'eq.b1');
      expect(jsonDecode(writes.single.body), {'name': 'Prueba SRL'});
    });

    test('con varias sucursales no toca ninguna', () async {
      final (sync, requests) = _sync([
        {'id': 'b1', 'name': '0'},
        {'id': 'b2', 'name': 'waner'},
      ]);

      expect(await sync.branchFollowsCompany('prueba'), isFalse);
      expect(_writes(requests, 'branches'), isEmpty);
    });

    test('si ya se llaman igual, o el nombre está vacío, no escribe', () async {
      final (sync, requests) = _sync([
        {'id': 'b1', 'name': 'prueba'},
      ]);

      expect(await sync.branchFollowsCompany('prueba'), isFalse);
      expect(await sync.branchFollowsCompany('   '), isFalse);
      expect(_writes(requests, 'branches'), isEmpty);
    });

    test('en Shop+ (apagado) no hace nada', () async {
      final (sync, requests) = _sync([
        {'id': 'b1', 'name': 'Sucursal principal'},
      ], enabled: false);

      expect(await sync.branchFollowsCompany('prueba'), isFalse);
      expect(requests, isEmpty);
    });
  });

  group('la compañía toma el nombre de la sucursal', () {
    test('si es la única sucursal activa', () async {
      final (sync, requests) = _sync([
        {'id': 'b1', 'name': 'viejo'},
      ]);

      expect(
        await sync.companyFollowsBranch(branchId: 'b1', branchName: 'Nuevo'),
        isTrue,
      );

      final writes = _writes(requests, 'app_settings');
      expect(writes, hasLength(1));
      expect(writes.single.url.queryParameters['company_id'], 'eq.c1');
      expect(jsonDecode(writes.single.body)['company_name'], 'Nuevo');
    });

    test('con varias sucursales, o si se editó otra, no la cambia', () async {
      final (several, severalRequests) = _sync([
        {'id': 'b1', 'name': '0'},
        {'id': 'b2', 'name': 'waner'},
      ]);
      expect(
        await several.companyFollowsBranch(branchId: 'b1', branchName: 'X'),
        isFalse,
      );
      expect(_writes(severalRequests, 'app_settings'), isEmpty);

      // b9 es una sucursal inactiva: la activa es b1.
      final (other, otherRequests) = _sync([
        {'id': 'b1', 'name': 'prueba'},
      ]);
      expect(
        await other.companyFollowsBranch(branchId: 'b9', branchName: 'X'),
        isFalse,
      );
      expect(_writes(otherRequests, 'app_settings'), isEmpty);
    });
  });
}
