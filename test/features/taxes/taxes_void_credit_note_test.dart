import 'dart:convert';

import 'package:flutter_app/features/taxes/data/taxes_repository.dart';
// http llega con supabase_flutter; solo se usa para simular PostgREST.
// ignore: depend_on_referenced_packages
import 'package:http/http.dart' as http;
// ignore: depend_on_referenced_packages
import 'package:http/testing.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// 607 de Impuestos con una venta anulada con B04 (migración 129): la
/// factura sigue en su mes y la B04 la rebaja en el de la anulación.
void main() {
  Map<String, dynamic> voidedSale() => {
        'id': 's1',
        'sale_date': '2026-12-01T15:00:00Z',
        'sale_number': 'FA-000123',
        'status': 'voided',
        'receipt_type': 'fiscal_credit',
        'ncf': 'B0100000050',
        'total_amount': 2360,
        'tax_amount': 360,
        'clients': {'full_name': 'Cliente RNC', 'document_number': '131000001'},
        'void_credit_note_ncf': 'B0400000001',
        'void_credit_note_at': '2026-12-23T16:00:00Z',
        'void_fd': {'subtotal': 2000, 'tax_amount': 360, 'total_amount': 2360},
      };

  TaxesRepository repo({bool has129 = true}) {
    final http.Client mock = MockClient((request) async {
      final segments = request.url.pathSegments;
      final query = Uri.decodeComponent(request.url.query);
      if (segments.contains('rpc')) return _json(request, 'b1');
      final table = segments.last;
      if (table == 'sales' && query.contains('void_credit_note')) {
        if (!has129) {
          return _json(request, {
            'code': '42703',
            'message': 'column sales.void_credit_note_ncf does not exist',
          }, status: 400);
        }
        return _json(request, [voidedSale()]);
      }
      return _json(request, <Object>[]);
    });
    return TaxesRepository(
      SupabaseClient('https://db.test', 'anon', httpClient: mock),
    );
  }

  final december = TaxesDateRange(
    start: DateTime(2026, 12, 1),
    end: DateTime(2026, 12, 31),
  );

  test('la factura y su B04 se cancelan en el mes', () async {
    final data = await repo().fetchTaxes(december);
    expect(data.sales, hasLength(2));
    final invoice = data.sales.singleWhere((s) => !s.isCreditNote);
    final note = data.sales.singleWhere((s) => s.isCreditNote);

    expect(invoice.ncf, 'B0100000050');
    expect(invoice.totalAmount, 2360);
    // Sus pagos se borraron al anular: cuenta como efectivo.
    expect(invoice.paymentBreakdown, {'cash': 2360});

    expect(note.ncf, 'B0400000001');
    expect(note.modifiedNcf, 'B0100000050');
    expect(note.totalAmount, -2360);
    expect(note.taxAmount, -360);
    expect(note.saleDate, DateTime.utc(2026, 12, 23, 16));

    expect(data.kpis.salesCount, 1);
    expect(data.kpis.salesTotal, 0);
    expect(data.kpis.salesTax, 0);
  });

  test('sin la migración 129 el 607 sale como antes', () async {
    final data = await repo(has129: false).fetchTaxes(december);
    expect(data.sales, isEmpty);
  });
}

http.Response _json(http.Request request, Object? body, {int status = 200}) =>
    http.Response(
      jsonEncode(body),
      status,
      headers: {'content-type': 'application/json; charset=utf-8'},
      request: request,
    );
