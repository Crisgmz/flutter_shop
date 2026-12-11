import 'package:flutter_app/features/printing/data/printing_models.dart';
import 'package:flutter_test/flutter_test.dart';

/// Paso 6: en facturas y tickets sale el "Nombre de la compañía" de
/// Configuración, no el de la sucursal.
void main() {
  test('manda el nombre de la compañía', () {
    expect(
      documentBusinessName(
        companyName: ' CHOCO LIQUOR ',
        branchName: 'Sucursal principal',
      ),
      'CHOCO LIQUOR',
    );
  });

  test('sin nombre de compañía queda el de la sucursal, como antes', () {
    expect(
      documentBusinessName(companyName: '  ', branchName: 'Tienda Centro'),
      'Tienda Centro',
    );
    expect(documentBusinessName(branchName: 'Tienda Centro'), 'Tienda Centro');
  });

  test('sin ninguno: "Sucursal"', () {
    expect(documentBusinessName(), 'Sucursal');
  });
}
