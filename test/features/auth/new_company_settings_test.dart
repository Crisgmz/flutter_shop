import 'dart:convert';

import 'package:flutter_app/features/auth/data/auth_repository.dart';
// http llega con supabase_flutter; solo se usa para simular PostgREST.
// ignore: depend_on_referenced_packages
import 'package:http/http.dart' as http;
// ignore: depend_on_referenced_packages
import 'package:http/testing.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Cuenta nueva: "Trabajar con IMEI / números de serie" y el selector de
/// vendedor nacen prendidos.
void main() {
  (AuthRepository, List<http.Request>) repo({
    Object bootstrapResult = const {'app_settings_id': 7},
    int settingsStatus = 200,
  }) {
    final requests = <http.Request>[];
    final http.Client mock = MockClient((request) async {
      requests.add(request);
      final path = request.url.path;
      final (status, body) = path.endsWith('/rpc/bootstrap_new_company')
          ? (200, bootstrapResult)
          : path.endsWith('/app_settings')
          ? (settingsStatus, const <Object>[])
          : (200, const <Object>[]);
      return http.Response(
        jsonEncode(body),
        status,
        headers: {'content-type': 'application/json; charset=utf-8'},
        request: request,
      );
    });
    return (
      AuthRepository(
        SupabaseClient('https://db.test', 'anon', httpClient: mock),
      ),
      requests,
    );
  }

  List<http.Request> settingsWrites(List<http.Request> requests) => [
    for (final r in requests)
      if (r.url.path.endsWith('/app_settings') && r.method == 'PATCH') r,
  ];

  test('prende IMEI y vendedor en el app_settings recién creado', () async {
    final (auth, requests) = repo();

    await auth.bootstrapCompany(companyName: 'Prueba');

    final writes = settingsWrites(requests);
    expect(writes, hasLength(1));
    expect(writes.single.url.queryParameters['id'], 'eq.7');
    final body = jsonDecode(writes.single.body);
    expect(body, containsPair('inv_imei_mode', true));
    expect(body, containsPair('emp_pick_seller_during_sale', true));
    expect(body, containsPair('tax_default_price_includes_tax', true));
  });

  test('si el ajuste falla, la cuenta igual queda creada', () async {
    final (auth, requests) = repo(settingsStatus: 403);

    await expectLater(auth.bootstrapCompany(companyName: 'Prueba'), completes);
    expect(settingsWrites(requests), hasLength(1));
  });

  test('sin app_settings_id no toca nada', () async {
    final (auth, requests) = repo(bootstrapResult: const {'company_id': 'c1'});

    await auth.bootstrapCompany(companyName: 'Prueba');

    expect(settingsWrites(requests), isEmpty);
  });
}
