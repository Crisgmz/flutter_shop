import 'dart:convert';

import 'package:flutter_app/features/clients/presentation/clients_providers.dart';
import 'package:flutter_app/features/cobros/data/cobros_repository.dart';
import 'package:flutter_app/features/cobros/presentation/cobros_providers.dart';
import 'package:flutter_app/features/inventory/presentation/inventory_providers.dart';
import 'package:flutter_app/features/payables/data/payables_repository.dart';
import 'package:flutter_app/features/payables/presentation/payables_providers.dart';
import 'package:flutter_app/shared/widgets/pagination_bar.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
// http llega con supabase_flutter; solo se usa para simular PostgREST.
// ignore: depend_on_referenced_packages
import 'package:http/http.dart' as http;
// ignore: depend_on_referenced_packages
import 'package:http/testing.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Paginación (28 dic 2026): Cobros, Clientes, Inventario y Cuentas por pagar
/// de 25 en 25. Antes los pagos recibidos y a proveedores solo mostraban los
/// últimos 30, y las listas largas se dibujaban enteras.
void main() {
  group('ClientPage', () {
    final rows = List.generate(60, (i) => i);

    test('corta de 25 en 25 y sabe si hay más', () {
      final first = ClientPage.of(rows, 0);
      expect(first.rows, List.generate(25, (i) => i));
      expect(first.hasMore, isTrue);
      expect(first.total, 60);

      final last = ClientPage.of(rows, 2);
      expect(last.rows, List.generate(10, (i) => 50 + i));
      expect(last.hasMore, isFalse);
    });

    test('si la lista se achicó, cae en la última página que existe', () {
      final page = ClientPage.of(rows.take(30).toList(), 5);
      expect(page.pageIndex, 1);
      expect(page.rows, List.generate(5, (i) => 25 + i));
    });

    test('lista vacía: página 0 sin filas', () {
      final page = ClientPage.of(const <int>[], 3);
      expect(page.pageIndex, 0);
      expect(page.rows, isEmpty);
      expect(page.hasMore, isFalse);
    });
  });

  test('cambiar la búsqueda o un filtro vuelve a la primera página', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);

    void check(
      StateProvider<int> pageIndex,
      void Function() changeFilter,
    ) {
      container.read(pageIndex.notifier).state = 3;
      expect(container.read(pageIndex), 3);
      changeFilter();
      expect(container.read(pageIndex), 0);
    }

    check(cobrosReceivablesPageIndexProvider,
        () => container.read(cobrosSearchProvider.notifier).state = 'juan');
    check(cobrosReceivablesPageIndexProvider,
        () => container.read(cobrosFilterProvider.notifier).state =
            ReceivablesFilter.overdue);
    check(clientsPageIndexProvider,
        () => container.read(clientsSearchProvider.notifier).state = 'ana');
    check(clientsPageIndexProvider,
        () => container.read(clientsShowInactiveProvider.notifier).state =
            true);
    check(inventoryPageIndexProvider,
        () => container.read(inventorySearchProvider.notifier).state = 'x');
    check(inventoryPageIndexProvider,
        () => container.read(inventoryLowStockOnlyProvider.notifier).state =
            true);
    check(payablesPageIndexProvider,
        () => container.read(payablesSearchProvider.notifier).state = 'y');
  });

  group('pagos paginados en la base', () {
    http.Response json(http.Request request, Object body) => http.Response(
          jsonEncode(body),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
          request: request,
        );

    SupabaseClient client(List<http.Request> requests, String table) =>
        SupabaseClient(
          'https://db.test',
          'anon',
          httpClient: MockClient((request) async {
            requests.add(request);
            final path = request.url.path;
            if (path.endsWith('/rpc/current_branch_id')) {
              return json(request, 'b1');
            }
            if (path.endsWith('/$table')) {
              // La base devuelve las 26 que se pidieron: hay otra página.
              return json(request, [
                for (var i = 0; i < 26; i++)
                  {
                    'id': 'p$i',
                    'amount': 10,
                    'payment_method': 'cash',
                    'paid_at': '2026-12-28T10:00:00Z',
                  },
              ]);
            }
            return json(request, const []);
          }),
        );

    Map<String, String> pageQuery(List<http.Request> requests, String table) =>
        requests.singleWhere((r) => r.url.path.endsWith('/$table')).url
            .queryParameters;

    test('Cobros: página 2 pide desde la fila 25, una de más', () async {
      final requests = <http.Request>[];
      final repo = CobrosRepository(client(requests, 'payments'));

      final page = await repo.fetchReceivedPayments(pageIndex: 1);

      expect(page.rows, hasLength(25));
      expect(page.hasMore, isTrue);
      final q = pageQuery(requests, 'payments');
      expect(q['offset'], '25');
      expect(q['limit'], '26');
      expect(q['order'], 'paid_at.desc.nullslast,id.desc.nullslast');
    });

    test('Cuentas por pagar: igual en pagos a proveedores', () async {
      final requests = <http.Request>[];
      final repo = PayablesRepository(client(requests, 'supplier_payments'));

      final page = await repo.fetchSupplierPayments(pageIndex: 2);

      expect(page.rows, hasLength(25));
      expect(page.hasMore, isTrue);
      final q = pageQuery(requests, 'supplier_payments');
      expect(q['offset'], '50');
      expect(q['limit'], '26');
      // No se baja la lista entera de proveedores de la sucursal.
      expect(
        requests.where((r) =>
            r.url.path.endsWith('/suppliers') &&
            r.url.queryParameters['branch_id'] != null),
        isEmpty,
      );
    });
  });
}
