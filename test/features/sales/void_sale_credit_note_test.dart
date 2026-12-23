import 'dart:convert';

import 'package:flutter_app/features/printing/data/printing.dart';
import 'package:flutter_app/features/sales/data/sales_history_repository.dart';
import 'package:flutter_app/features/sales/data/sales_repository.dart';
import 'package:flutter_app/features/sales/presentation/credit_note_rules.dart';
// http llega con supabase_flutter; solo se usa para simular PostgREST.
// ignore: depend_on_referenced_packages
import 'package:http/http.dart' as http;
// ignore: depend_on_referenced_packages
import 'package:http/testing.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Anular venta con nota de crédito (migración 129): E34 sola en e-CF, B04 a
/// pedido en B01/B14/B15.
void main() {
  group('devolución en el POS', () {
    test('factura con NCF de papel lleva B04', () {
      expect(returnCarriesB04('B0200000070'), isTrue);
      expect(returnCarriesB04('B0100000050'), isTrue);
      expect(returnCarriesB04('E320000000011'), isFalse);
      expect(returnCarriesB04(null), isFalse);
    });

    SalesRepository stock(List<Map<String, dynamic>> rows) => SalesRepository(
          SupabaseClient(
            'https://db.test',
            'anon',
            httpClient: MockClient(
              (request) async => request.url.pathSegments.contains('rpc')
                  ? _json(request, 'b1')
                  : _json(request, rows),
            ),
          ),
        );

    test('secuencia B04 con números: disponible', () async {
      expect(
        await stock([
          {'prefix': 'E34', 'remaining': 10, 'is_expired': false},
          {'prefix': 'B04', 'remaining': 47, 'is_expired': false},
        ]).b04SequenceAvailable(),
        isTrue,
      );
    });

    test('solo E34, o B04 agotada o vencida: no disponible', () async {
      expect(
        await stock([
          {'prefix': 'E34', 'remaining': 10, 'is_expired': false},
        ]).b04SequenceAvailable(),
        isFalse,
      );
      expect(
        await stock([
          {'prefix': 'B04', 'remaining': 0, 'is_expired': false},
          {'prefix': 'B04', 'remaining': 9, 'is_expired': true},
        ]).b04SequenceAvailable(),
        isFalse,
      );
    });
  });

  group('asignar B04 a una devolución', () {
    ReturnCreditNoteInfo info({
      String? ncf,
      String? saleNumber = 'FA-000234',
      String? originalNcf = 'B0100000523',
    }) =>
        ReturnCreditNoteInfo(
          returnNumber: 'NC-00029',
          ncf: ncf,
          originalSaleNumber: saleNumber,
          originalNcf: originalNcf,
        );

    test('factura B01 sin B04: se puede', () {
      expect(returnB04Blocker(info()), isNull);
    });

    test('ya tiene, sin factura, factura sin NCF o electrónica: no', () {
      expect(returnB04Blocker(info(ncf: 'B0400000004')), contains('ya tiene'));
      expect(
        returnB04Blocker(info(saleNumber: null, originalNcf: null)),
        contains('no está ligada a una factura'),
      );
      expect(
        returnB04Blocker(info(originalNcf: null)),
        contains('no tiene NCF de papel'),
      );
      expect(
        returnB04Blocker(info(originalNcf: 'E310000000010')),
        contains('electrónica'),
      );
    });

    test('devolución de otro mes: se avisa del 607', () {
      final now = DateTime(2026, 12, 23);
      expect(returnB04IsLate(DateTime(2026, 12, 2), now), isFalse);
      expect(returnB04IsLate(DateTime(2026, 11, 30), now), isTrue);
      expect(returnB04IsLate(DateTime(2025, 12, 10), now), isTrue);
      expect(returnB04IsLate(null, now), isFalse);
    });

    SalesHistoryRepository assigner({required bool has129}) =>
        SalesHistoryRepository(
          SupabaseClient(
            'https://db.test',
            'anon',
            httpClient: MockClient((request) async {
              if (!has129) {
                return _json(request, {
                  'code': 'PGRST202',
                  'message': 'Could not find the function',
                }, status: 404);
              }
              expect(request.url.pathSegments.last,
                  'assign_return_credit_note');
              expect(jsonDecode(request.body), {'p_return_id': 'r1'});
              return _json(request, {
                'ncf': 'B0400000004',
                'ncf_modificado': 'B0100000523',
              });
            }),
          ),
        );

    test('con la 129 devuelve el B04', () async {
      expect(
        await assigner(has129: true).assignReturnCreditNote('r1'),
        'B0400000004',
      );
    });

    test('sin la 129 lo dice', () async {
      await expectLater(
        assigner(has129: false).assignReturnCreditNote('r1'),
        throwsA(
          isA<Exception>().having(
            (e) => e.toString(),
            'mensaje',
            contains('migración 129'),
          ),
        ),
      );
    });
  });

  group('a quién se le pregunta por la B04', () {
    test('B01, B14 y B15 sí', () {
      expect(voidAsksCreditNote('B0100000050'), isTrue);
      expect(voidAsksCreditNote(' b1400000001 '), isTrue);
      expect(voidAsksCreditNote('B1500000001'), isTrue);
    });

    test('consumo, electrónica y sin NCF no', () {
      expect(voidAsksCreditNote('B0200000070'), isFalse);
      expect(voidAsksCreditNote('E310000000010'), isFalse);
      expect(voidAsksCreditNote(''), isFalse);
      expect(voidAsksCreditNote(null), isFalse);
    });
  });

  group('mensaje del resultado', () {
    test('B04 emitida dice cuál y qué anula', () {
      final result = VoidSaleResult.fromMap({
        'credit_note': {
          'kind': 'B04',
          'status': 'issued',
          'ncf': 'B0400000001',
          'ncf_modificado': 'B0100000050',
        },
      });
      expect(result.issued, isTrue);
      expect(
        voidResultMessage(result),
        'Venta anulada y stock devuelto. Nota de crédito B0400000001 '
        'emitida (anula el B0100000050).',
      );
    });

    test('E34 emitida va a la DGII', () {
      final result = VoidSaleResult.fromMap({
        'credit_note': {
          'kind': 'E34',
          'status': 'issued',
          'ncf': 'E340000000001',
        },
      });
      expect(voidResultMessage(result), contains('E340000000001 emitida'));
      expect(voidResultMessage(result), contains('DGII'));
    });

    test('sin secuencia E34 dice dónde agregarla', () {
      final result = VoidSaleResult.fromMap({
        'credit_note': {'kind': 'E34', 'status': 'no_sequence'},
      });
      expect(result.issued, isFalse);
      expect(voidResultMessage(result), contains('no se emitió'));
      expect(voidResultMessage(result), contains('Configuración › NCF'));
    });

    test('e-CF nunca enviada no lleva E34', () {
      final result = VoidSaleResult.fromMap({
        'credit_note': {
          'kind': 'E34',
          'status': 'not_applicable',
          'reason': 'no_enviado',
        },
      });
      expect(voidResultMessage(result), contains('nunca se envió'));
    });

    test('sin nota de crédito, el mensaje de siempre', () {
      final result = VoidSaleResult.fromMap({'sale_id': 's1'});
      expect(result.kind, isNull);
      expect(voidResultMessage(result), 'Venta anulada y stock devuelto.');
    });
  });

  group('impresión de la B04', () {
    test('anulada con B04: nota de crédito con montos del comprobante',
        () async {
      final log = <String>[];
      final job = await _printRepo(voided: true, log: log)
          .prepareCompletedSalePrintJob(saleId: 's1', voidCreditNote: true);
      expect(job, isNotNull);
      final doc = job!.document;
      expect(doc.documentType, PrintDocumentType.creditNote);
      expect(printDocumentTitle(doc), 'NOTA DE CRÉDITO');
      expect(doc.ncf, 'B0400000001');
      expect(doc.notes, contains('NCF modificado: B0100000050'));
      expect(doc.notes, contains('FA-000123'));
      expect(doc.totals.total, 1180);
      expect(doc.totals.tax, 180);
      // Se piden las columnas de la 129 solo en este caso.
      expect(
        log.firstWhere((q) => q.startsWith('sales?')),
        contains('void_credit_note_ncf'),
      );
    });

    test('venta no anulada: no hay nota que imprimir', () async {
      final job = await _printRepo(voided: false)
          .prepareCompletedSalePrintJob(saleId: 's1', voidCreditNote: true);
      expect(job, isNull);
    });

    test('la factura normal no pide las columnas de la 129', () async {
      final log = <String>[];
      final job = await _printRepo(voided: false, log: log)
          .prepareCompletedSalePrintJob(saleId: 's1');
      expect(job, isNotNull);
      expect(job!.document.documentType, isNot(PrintDocumentType.creditNote));
      expect(
        log.firstWhere((q) => q.startsWith('sales?')),
        isNot(contains('void_credit_note')),
      );
    });
  });

  group('repositorio', () {
    (SalesHistoryRepository, List<(String, Map<String, dynamic>)>) repo({
      required bool has129,
    }) {
      final calls = <(String, Map<String, dynamic>)>[];
      final http.Client mock = MockClient((request) async {
        final name = request.url.pathSegments.last;
        final body = request.body.isEmpty
            ? <String, dynamic>{}
            : Map<String, dynamic>.from(jsonDecode(request.body) as Map);
        calls.add((name, body));
        if (name == 'void_sale_with_credit_note' && !has129) {
          return _json(request, {
            'code': 'PGRST202',
            'message': 'Could not find the function',
          }, status: 404);
        }
        if (name == 'void_sale_with_stock_return') {
          return _json(request, null);
        }
        return _json(request, {
          'sale_id': 's1',
          'credit_note': {
            'kind': 'B04',
            'status': 'issued',
            'ncf': 'B0400000001',
            'ncf_modificado': 'B0100000050',
          },
        });
      });
      return (
        SalesHistoryRepository(
          SupabaseClient('https://db.test', 'anon', httpClient: mock),
        ),
        calls,
      );
    }

    test('con la 129 pide la B04 y la devuelve', () async {
      final (history, calls) = repo(has129: true);
      final result = await history.voidSale('s1', issueCreditNote: true);
      expect(calls.map((c) => c.$1), ['void_sale_with_credit_note']);
      expect(calls.single.$2, {
        'p_sale_id': 's1',
        'p_issue_credit_note': true,
      });
      expect(result.kind, 'B04');
      expect(result.ncf, 'B0400000001');
      expect(result.modifiedNcf, 'B0100000050');
    });

    test('sin la 129 anula como antes', () async {
      final (history, calls) = repo(has129: false);
      final result = await history.voidSale('s1');
      expect(calls.map((c) => c.$1), [
        'void_sale_with_credit_note',
        'void_sale_with_stock_return',
      ]);
      expect(result.kind, isNull);
    });

    test('sin la 129 no anula si se pidió la B04', () async {
      final (history, calls) = repo(has129: false);
      await expectLater(
        history.voidSale('s1', issueCreditNote: true),
        throwsA(
          isA<Exception>().having(
            (e) => e.toString(),
            'mensaje',
            contains('migración 129'),
          ),
        ),
      );
      expect(calls.map((c) => c.$1), ['void_sale_with_credit_note']);
    });
  });
}

http.Response _json(http.Request request, Object? body, {int status = 200}) =>
    http.Response(
      body == null ? '' : jsonEncode(body),
      status,
      headers: {'content-type': 'application/json; charset=utf-8'},
      request: request,
    );

/// PostgREST simulado por tabla, para preparar la impresión de la B04.
SalesRepository _printRepo({required bool voided, List<String>? log}) {
  final http.Client mock = MockClient((request) async {
    final segments = request.url.pathSegments;
    final table = segments.last;
    log?.add('$table?${request.url.query}');
    if (segments.contains('rpc')) return _json(request, null);
    return _json(request, switch (table) {
      'sales' => [
          {
            'id': 's1',
            'branch_id': 'b1',
            'sale_number': 'FA-000123',
            'sale_date': '2026-12-01T15:00:00Z',
            'receipt_type': 'fiscal_credit',
            'status': voided ? 'voided' : 'completed',
            'ncf': 'B0100000050',
            'subtotal': 2000,
            'tax_amount': 360,
            'total_amount': 2360,
            'paid_amount': 2360,
            'balance_due': 0,
            'void_credit_note_id': voided ? 'fd9' : null,
            'void_credit_note_ncf': voided ? 'B0400000001' : null,
            'void_credit_note_at': voided ? '2026-12-23T16:00:00Z' : null,
          },
        ],
      // Una devolución con B04 ya rebajó 1,180: la nota es por el resto.
      'fiscal_documents' => [
          {'subtotal': 1000, 'tax_amount': 180, 'total_amount': 1180},
        ],
      'sale_items' => [
          {
            'description': 'Producto',
            'quantity': 2,
            'unit_price': 1180,
            'line_subtotal': 2000,
            'line_tax': 360,
            'line_total': 2360,
          },
        ],
      _ => <Object>[],
    });
  });
  return SalesRepository(
    SupabaseClient('https://db.test', 'anon', httpClient: mock),
  );
}
