import '../data/cash_closure_pdf_builder.dart';
import '../data/cash_register_repository.dart';

/// Manda por correo el cierre de [session] (cerrada): el mismo PDF de
/// "Imprimir 80mm", completo, a los correos de Configuración. Devuelve a
/// quién se mandó; lanza con el motivo si no se pudo.
///
/// Recibe el repositorio y la sucursal ya leídos (no `ref`): al cerrar caja
/// corre sin esperar y la pantalla puede cambiar mientras tanto.
Future<List<String>> sendClosureByEmail({
  required CashRegisterRepository repository,
  required CashSessionEntity session,
  String? branchName,
}) async {
  final report = await repository.fetchClosureReport(session);
  final pdf = await const CashClosurePdfBuilder().build(
    session: session,
    report: report,
    widthMm: 80,
    branchName: branchName,
  );
  return repository.emailClosure(cashSessionId: session.id, pdf: pdf);
}

/// "Exception: motivo" → "motivo".
String closureEmailError(Object error) =>
    error.toString().replaceFirst('Exception: ', '');
