import 'package:flutter_app/features/settings/data/app_settings.dart';
import 'package:flutter_test/flutter_test.dart';

/// Correos para los cierres de caja (migración 116). Mismo criterio que
/// `parseRecipients` de la función `send-cash-closure`.
void main() {
  test('separa por coma, punto y coma o espacio; limpia y no repite', () {
    expect(
      parseEmailList(
        ' Dueno@Negocio.com, contador@negocio.com;dueno@negocio.com\nmalo, @x.com ',
      ),
      ['dueno@negocio.com', 'contador@negocio.com'],
    );
  });

  test('vacío o sin configurar = no se manda', () {
    expect(const AppSettings({}).cashClosureEmails, isEmpty);
    expect(
      const AppSettings({'cash_closure_emails': '  '}).cashClosureEmails,
      isEmpty,
    );
  });

  test('máximo 5', () {
    final many = List.generate(8, (i) => 'c$i@x.com').join(',');
    expect(parseEmailList(many), hasLength(5));
  });
}
