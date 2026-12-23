import '../data/sales_history_repository.dart'
    show ReturnCreditNoteInfo, VoidSaleResult;

/// ¿La devolución de esta venta lleva nota de crédito B04? Sí si la venta
/// tenía NCF de papel (migración 124). Las e-CF van por E34, no por aquí.
bool returnCarriesB04(String? originalNcf) => RegExp(r'^B(01|02|14|15|16)')
    .hasMatch((originalNcf ?? '').trim().toUpperCase());

/// Al anular, ¿se pregunta si va nota de crédito B04? Solo con comprobante
/// de papel que el cliente usa con su RNC: crédito fiscal (B01), régimen
/// especial (B14) y gubernamental (B15). La B02 de consumo se anula como
/// siempre, sin preguntar.
bool voidAsksCreditNote(String? ncf) =>
    RegExp(r'^B(01|14|15)').hasMatch((ncf ?? '').trim().toUpperCase());

/// Qué pasó con la nota de crédito al anular, para decírselo al usuario.
String voidResultMessage(VoidSaleResult result) {
  final ncf = result.ncf;
  if (result.kind == 'B04') {
    final modified = result.modifiedNcf;
    return 'Venta anulada y stock devuelto. Nota de crédito $ncf emitida'
        '${modified == null ? '' : ' (anula el $modified)'}.';
  }
  if (result.kind != 'E34') return 'Venta anulada y stock devuelto.';
  if (result.issued) {
    return 'Venta anulada y stock devuelto. Nota de crédito $ncf emitida; '
        'se envía a la DGII.';
  }
  final why = switch (result.status) {
    'no_sequence' => result.reason == 'agotada'
        ? 'La secuencia E34 está agotada. Agrega una nueva en '
            'Configuración › NCF y anula el comprobante desde Comprobantes '
            'para emitirla.'
        : 'No hay secuencia E34 activa. Agrégala en Configuración › NCF y '
            'anula el comprobante desde Comprobantes para emitirla.',
    'uncertain' => 'La DGII todavía no confirma la factura electrónica. '
        'Cuando la confirme, anula el comprobante desde Comprobantes para '
        'emitir la E34.',
    'not_applicable' => switch (result.reason) {
        'no_enviado' => 'La factura electrónica nunca se envió a la DGII: '
            'no lleva E34.',
        'rechazado' => 'La DGII rechazó la factura electrónica: no lleva E34.',
        _ => 'Este comprobante no lleva E34.',
      },
    _ => 'No se encontró el comprobante electrónico de esta venta.',
  };
  return 'Venta anulada y stock devuelto, pero no se emitió la nota de '
      'crédito E34. $why';
}

/// Por qué a esta devolución no se le puede asignar B04, o null si se puede.
String? returnB04Blocker(ReturnCreditNoteInfo info) {
  final ncf = info.ncf;
  if (ncf != null) {
    return 'La devolución ${info.returnNumber} ya tiene el comprobante $ncf.';
  }
  final saleNumber = info.originalSaleNumber;
  if (saleNumber == null) {
    return 'La devolución ${info.returnNumber} no está ligada a una factura: '
        'no hay NCF que modificar.';
  }
  if (!returnCarriesB04(info.originalNcf)) {
    final original = info.originalNcf ?? '';
    if (original.toUpperCase().startsWith('E')) {
      return 'La factura $saleNumber es electrónica ($original): la '
          'devolución no lleva B04.';
    }
    return 'La factura $saleNumber no tiene NCF de papel (B01/B02…): la '
        'devolución no lleva B04.';
  }
  return null;
}

/// El B04 sale con la fecha de la devolución: si es de un mes anterior, va
/// en el 607 de ese mes (que quizá ya se envió).
bool returnB04IsLate(DateTime? returnDate, DateTime now) {
  if (returnDate == null) return false;
  final local = returnDate.toLocal();
  return local.year != now.year || local.month != now.month;
}
