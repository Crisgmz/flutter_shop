import '../../../shared/formatters/formatters.dart';

/// Devuelta más alta que el cobro acepta. Nadie da RD$ 100,000 de devuelta
/// en una caja: un número así es un código de barras que la pistola escribió
/// en el campo del monto.
const kMaxCashChange = 100000.0;

/// Por qué no se puede cobrar con estos pagos, o `null` si se puede. [due] es
/// lo que cubren los métodos (el total menos el saldo a favor); cada línea es
/// (método, monto).
///
/// BEBEDIZO (25 dic 2026): con el cuadro de cobro abierto, la pistola escribió
/// el código de un Four Loko (849806001220) en el campo de Tarjeta y se cobró.
/// Quedó una "devuelta" de RD$ 849 mil millones; el esperado de la caja dio
/// −1.55 billones, que no cabe en la base, y la caja no se pudo cerrar.
///
/// - Solo el efectivo da devuelta: tarjeta, transferencia y "otro" no pueden
///   pasar de lo que se debe.
/// - Una devuelta mayor que [kMaxCashChange] es un monto mal escrito.
String? paymentLinesProblem({
  required double due,
  required Iterable<({String method, double amount})> lines,
}) {
  var cash = 0.0;
  var other = 0.0;
  for (final line in lines) {
    if (line.amount <= 0) continue;
    if (line.method == 'cash') {
      cash += line.amount;
    } else {
      other += line.amount;
    }
  }
  if (other > due + 0.005) {
    return 'Tarjeta, transferencia u otro no pueden pasar del total '
        '(${money(due)}): la devuelta solo sale del efectivo. '
        'Revisa el monto.';
  }
  final change = cash + other - due;
  if (change > kMaxCashChange) {
    return 'La devuelta de ${money(change)} es demasiado alta. Revisa el '
        'monto: puede que se haya escaneado un código en el campo.';
  }
  return null;
}
