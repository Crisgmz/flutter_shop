import 'dart:convert';

import 'package:flutter_app/features/cobros/data/cobros_repository.dart';
import 'package:flutter_app/features/inventory/data/inventory_repository.dart';
import 'package:flutter_app/features/sales/data/sales_repository.dart';
// http llega con supabase_flutter; solo se usa para simular PostgREST.
// ignore: depend_on_referenced_packages
import 'package:http/http.dart' as http;
// ignore: depend_on_referenced_packages
import 'package:http/testing.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// PROLICOR (28 dic 2026): Cobros daba 57014 en horas pico. La base estaba
/// ocupada bajando el catálogo entero en cada caja tras cada venta, y Cobros
/// bajaba todos los clientes y 200 ventas para nombrar 30 pagos.
void main() {
  http.Response json(http.Request request, Object body) => http.Response(
        jsonEncode(body),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
        request: request,
      );

  SupabaseClient client(
    List<http.Request> requests,
    Object Function(http.Request r) respond,
  ) =>
      SupabaseClient(
        'https://db.test',
        'anon',
        httpClient: MockClient((request) async {
          requests.add(request);
          if (request.url.path.endsWith('/rpc/current_branch_id')) {
            return json(request, 'b1');
          }
          return json(request, respond(request));
        }),
      );

  Map<String, dynamic> product(String id, String name, String at,
          {bool active = true, String? archivedAt}) =>
      {
        'id': id,
        'name': name,
        'price': 100,
        'cost': 50,
        'tax_rate': 18,
        'stock': 3,
        'is_active': active,
        'archived_at': archivedAt,
        'updated_at': at,
      };

  List<http.Request> productGets(List<http.Request> requests) => [
        for (final r in requests)
          if (r.url.path.endsWith('/products') && r.method == 'GET') r,
      ];

  test('POS: la segunda carga pide solo lo cambiado y saca lo desactivado',
      () async {
    final requests = <http.Request>[];
    var round = 0;
    final repo = SalesRepository(client(requests, (r) {
      if (!r.url.path.endsWith('/products')) return const [];
      return round == 0
          ? [
              product('p1', 'Zapato', '2026-12-28T10:00:00Z'),
              product('p2', 'arroz', '2026-12-28T11:00:00Z'),
            ]
          : [
              product('p2', 'arroz', '2026-12-28T12:00:00Z', active: false),
              product('p3', 'Bebida', '2026-12-28T12:00:00Z'),
            ];
    }));

    final first = await repo.fetchProducts();
    expect(first.map((p) => p.name), ['Zapato', 'arroz']);
    final full = productGets(requests).single.url.queryParameters;
    expect(full['is_active'], 'eq.true');
    expect(full['updated_at'], isNull);
    expect(full['order'], 'id.asc.nullslast');

    round = 1;
    requests.clear();
    final second = await repo.fetchProducts();
    expect(second.map((p) => p.name), ['Zapato', 'Bebida']);
    final delta = productGets(requests).single.url.queryParameters;
    expect(delta['is_active'], isNull);
    expect(delta['updated_at'], 'gte.2026-12-28T10:50:00.000Z');
  });

  test('inventario: borrar un producto obliga la carga completa', () async {
    final requests = <http.Request>[];
    final repo = InventoryRepository(client(requests, (r) {
      if (!r.url.path.endsWith('/products')) return const [];
      return [product('p1', 'Zapato', '2026-12-28T10:00:00Z')];
    }));

    await repo.fetchProducts();
    await repo.removeProduct('p1');
    requests.clear();
    await repo.fetchProducts();

    final get = productGets(requests).single.url.queryParameters;
    expect(get['archived_at'], 'is.null');
    expect(get['updated_at'], isNull);
  });

  test('inventario: lo archivado en otra caja sale de la lista', () async {
    final requests = <http.Request>[];
    var round = 0;
    final repo = InventoryRepository(client(requests, (r) {
      if (!r.url.path.endsWith('/products')) return const [];
      return round == 0
          ? [
              product('p1', 'Zapato', '2026-12-28T10:00:00Z'),
              product('p2', 'Arroz', '2026-12-28T10:00:00Z'),
            ]
          : [
              product('p1', 'Zapato', '2026-12-28T12:00:00Z',
                  active: false, archivedAt: '2026-12-28T12:00:00Z'),
            ];
    }));

    await repo.fetchProducts();
    round = 1;
    final second = await repo.fetchProducts();
    expect(second.map((p) => p.id), ['p2']);
  });

  test('Cobros: solo los clientes y ventas de lo que se muestra', () async {
    final requests = <http.Request>[];
    final repo = CobrosRepository(client(requests, (r) {
      final path = r.url.path;
      if (path.endsWith('/payments')) {
        return [
          {
            'id': 'pay1',
            'sale_id': 's9',
            'client_id': 'c1',
            'amount': 500,
            'payment_method': 'cash',
            'paid_at': '2026-12-28T15:00:00Z',
          },
        ];
      }
      if (path.endsWith('/sales') && r.url.queryParameters['id'] != null) {
        return [
          {'id': 's9', 'sale_number': 'FA-000009'},
        ];
      }
      if (path.endsWith('/sales')) {
        return [
          {
            'id': 's1',
            'sale_number': 'FA-000001',
            'sale_date': '2026-12-01T10:00:00Z',
            'client_id': 'c1',
            'total_amount': 1000,
            'paid_amount': 0,
            'balance_due': 1000,
            'status': 'credit',
          },
        ];
      }
      if (path.endsWith('/clients')) {
        return [
          {'id': 'c1', 'full_name': 'Juan Pérez'},
        ];
      }
      return const [];
    }));

    final receivables = await repo.fetchReceivables();
    expect(receivables.single.clientName, 'Juan Pérez');

    final payments = (await repo.fetchReceivedPayments()).rows;
    expect(payments.single.saleNumber, 'FA-000009');
    expect(payments.single.clientName, 'Juan Pérez');

    final clientGets = [
      for (final r in requests)
        if (r.url.path.endsWith('/clients')) r.url.queryParameters,
    ];
    expect(clientGets, hasLength(2));
    for (final q in clientGets) {
      expect(q['id'], 'in.("c1")');
      expect(q['branch_id'], isNull);
    }
    final saleLookups = [
      for (final r in requests)
        if (r.url.path.endsWith('/sales') &&
            r.url.queryParameters['balance_due'] == null)
          r.url.queryParameters,
    ];
    expect(saleLookups.single['id'], 'in.("s9")');
  });
}
