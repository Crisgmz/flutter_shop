import 'package:flutter/material.dart';

import '../../../core/theme/tokens.dart';
import '../../../shared/responsive/responsive_layout.dart';
import '../../../shared/services/dgii_lookup_service.dart';
import '../../../shared/widgets/app_snackbar.dart';
import '../data/suppliers_repository.dart';

/// Formulario completo de proveedor (alta y edición). Devuelve un
/// [SupplierInput] al guardar; quien lo abre decide qué hacer con él. Lo usan
/// la pantalla de Proveedores y Nueva compra (alta sin salir de la compra).
class SupplierFormDialog extends StatefulWidget {
  const SupplierFormDialog({super.key, this.initial});

  final SupplierEntity? initial;

  @override
  State<SupplierFormDialog> createState() => _SupplierFormDialogState();
}

class _SupplierFormDialogState extends State<SupplierFormDialog> {
  final _formKey = GlobalKey<FormState>();

  late final TextEditingController _legalNameController;
  late final TextEditingController _tradeNameController;
  late final TextEditingController _rncController;
  late final TextEditingController _contactController;
  late final TextEditingController _phoneController;
  late final TextEditingController _secondaryPhoneController;
  late final TextEditingController _emailController;
  late final TextEditingController _addressController;
  late final TextEditingController _cityController;
  late final TextEditingController _provinceController;
  late final TextEditingController _postalCodeController;
  late final TextEditingController _documentNumberController;
  late final TextEditingController _paymentTermsController;
  late final TextEditingController _commentsController;

  String _documentType = 'rnc';
  bool _isActive = true;

  final _dgii = DgiiLookupService();
  bool _rncLookupLoading = false;

  static const _docTypes = ['rnc', 'cedula', 'pasaporte', 'otro'];

  @override
  void initState() {
    super.initState();
    final s = widget.initial;

    _legalNameController = TextEditingController(text: s?.legalName ?? '');
    _tradeNameController = TextEditingController(text: s?.tradeName ?? '');
    _rncController = TextEditingController(text: s?.rnc ?? '');
    _contactController = TextEditingController(text: s?.contactName ?? '');
    _phoneController = TextEditingController(text: s?.phone ?? '');
    _secondaryPhoneController = TextEditingController(text: s?.secondaryPhone ?? '');
    _emailController = TextEditingController(text: s?.email ?? '');
    _addressController = TextEditingController(text: s?.address ?? '');
    _cityController = TextEditingController(text: s?.city ?? '');
    _provinceController = TextEditingController(text: s?.province ?? '');
    _postalCodeController = TextEditingController(text: s?.postalCode ?? '');
    _documentNumberController = TextEditingController(text: s?.documentNumber ?? '');
    _paymentTermsController = TextEditingController(
      text: (s?.paymentTermsDays ?? 0).toString(),
    );
    _commentsController = TextEditingController(text: s?.comments ?? '');

    _documentType = s?.documentType ?? 'rnc';
    _isActive = s?.isActive ?? true;
  }

  @override
  void dispose() {
    _legalNameController.dispose();
    _tradeNameController.dispose();
    _rncController.dispose();
    _contactController.dispose();
    _phoneController.dispose();
    _secondaryPhoneController.dispose();
    _emailController.dispose();
    _addressController.dispose();
    _cityController.dispose();
    _provinceController.dispose();
    _postalCodeController.dispose();
    _documentNumberController.dispose();
    _paymentTermsController.dispose();
    _commentsController.dispose();
    super.dispose();
  }

  /// Consulta el RNC/cédula contra DGII y auto-completa nombre legal (razón
  /// social) y nombre comercial.
  Future<void> _lookupRnc() async {
    final raw = _rncController.text.trim();
    if (raw.isEmpty) {
      AppSnackBar.info(context, 'Escribe el RNC o cédula primero.');
      return;
    }
    setState(() => _rncLookupLoading = true);
    try {
      final info = await _dgii.lookupByRnc(raw);
      if (!mounted) return;
      if (info == null) {
        AppSnackBar.error(context, 'RNC/cédula no encontrado en DGII.');
        return;
      }
      setState(() {
        final legal = info.nombreRazonSocial ?? info.displayName;
        if (legal != null &&
            legal.isNotEmpty &&
            _legalNameController.text.trim().isEmpty) {
          _legalNameController.text = legal;
        }
        final comercial = info.nombreComercial;
        if (comercial != null &&
            comercial.isNotEmpty &&
            _tradeNameController.text.trim().isEmpty) {
          _tradeNameController.text = comercial;
        }
      });
      if (info.isActivo) {
        AppSnackBar.success(context, 'Encontrado: ${info.displayName ?? raw}');
      } else {
        AppSnackBar.info(
          context,
          'Encontrado (${info.estado ?? "estado desconocido"}): '
          '${info.displayName ?? raw}',
        );
      }
    } on InvalidRncException catch (e) {
      if (mounted) AppSnackBar.error(context, e.reason);
    } catch (e) {
      if (mounted) AppSnackBar.error(context, 'No se pudo consultar el RNC', e);
    } finally {
      if (mounted) setState(() => _rncLookupLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isMobile = ResponsiveLayout.isMobile(context);

    return AlertDialog(
      title: Text(widget.initial == null ? 'Nuevo proveedor' : 'Editar proveedor'),
      content: SizedBox(
        width: isMobile ? double.maxFinite : 600,
        child: Form(
          key: _formKey,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // — Identificación —
                _sectionHeader('Identificación'),
                TextFormField(
                  controller: _legalNameController,
                  decoration: const InputDecoration(labelText: 'Nombre legal *'),
                  validator: (v) =>
                      (v == null || v.trim().isEmpty) ? 'Requerido' : null,
                ),
                const SizedBox(height: 10),
                TextFormField(
                  controller: _tradeNameController,
                  decoration: const InputDecoration(labelText: 'Nombre comercial'),
                ),
                const SizedBox(height: 10),
                _formRow(isMobile, [
                  TextFormField(
                    controller: _rncController,
                    keyboardType: TextInputType.number,
                    onFieldSubmitted: (_) => _lookupRnc(),
                    decoration: InputDecoration(
                      labelText: 'RNC',
                      helperText: 'RNC (9) o cédula (11). Busca en DGII.',
                      suffixIcon: _rncLookupLoading
                          ? const Padding(
                              padding: EdgeInsets.all(10),
                              child: SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              ),
                            )
                          : IconButton(
                              tooltip: 'Buscar razón social en DGII',
                              icon: const Icon(Icons.search),
                              onPressed: _lookupRnc,
                            ),
                    ),
                  ),
                  DropdownButtonFormField<String>(
                    initialValue: _docTypes.contains(_documentType) ? _documentType : 'rnc',
                    decoration: const InputDecoration(labelText: 'Tipo documento adicional'),
                    items: _docTypes
                        .map((t) => DropdownMenuItem(value: t, child: Text(t.toUpperCase())))
                        .toList(growable: false),
                    onChanged: (v) => setState(() => _documentType = v ?? 'rnc'),
                  ),
                ]),
                const SizedBox(height: 10),
                TextFormField(
                  controller: _documentNumberController,
                  decoration: const InputDecoration(labelText: 'Número de documento adicional'),
                ),

                // — Contacto —
                _sectionHeader('Contacto'),
                TextFormField(
                  controller: _contactController,
                  decoration: const InputDecoration(labelText: 'Persona de contacto'),
                ),
                const SizedBox(height: 10),
                _formRow(isMobile, [
                  TextFormField(
                    controller: _phoneController,
                    decoration: const InputDecoration(labelText: 'Teléfono principal'),
                  ),
                  TextFormField(
                    controller: _secondaryPhoneController,
                    decoration: const InputDecoration(labelText: 'Teléfono secundario'),
                  ),
                ]),
                const SizedBox(height: 10),
                TextFormField(
                  controller: _emailController,
                  decoration: const InputDecoration(labelText: 'Correo'),
                  validator: (v) {
                    if (v == null || v.trim().isEmpty) return null;
                    if (!v.contains('@')) return 'Correo inválido';
                    return null;
                  },
                ),

                // — Ubicación —
                _sectionHeader('Ubicación'),
                TextFormField(
                  controller: _addressController,
                  decoration: const InputDecoration(labelText: 'Dirección'),
                ),
                const SizedBox(height: 10),
                _formRow(isMobile, [
                  TextFormField(
                    controller: _cityController,
                    decoration: const InputDecoration(labelText: 'Ciudad'),
                  ),
                  TextFormField(
                    controller: _provinceController,
                    decoration: const InputDecoration(labelText: 'Provincia'),
                  ),
                ]),
                const SizedBox(height: 10),
                TextFormField(
                  controller: _postalCodeController,
                  decoration: const InputDecoration(labelText: 'Código postal'),
                ),

                // — Condiciones comerciales —
                _sectionHeader('Condiciones comerciales'),
                TextFormField(
                  controller: _paymentTermsController,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'Días de crédito',
                    hintText: '0 = pago inmediato',
                  ),
                  validator: (v) {
                    if (v == null || v.trim().isEmpty) return null;
                    if (int.tryParse(v.trim()) == null) return 'Debe ser un número';
                    return null;
                  },
                ),
                const SizedBox(height: 10),
                TextFormField(
                  controller: _commentsController,
                  maxLines: 2,
                  decoration: const InputDecoration(labelText: 'Comentarios'),
                ),
                const SizedBox(height: 8),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  value: _isActive,
                  onChanged: (v) => setState(() => _isActive = v),
                  title: const Text('Activo'),
                ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancelar'),
        ),
        FilledButton(onPressed: _submit, child: const Text('Guardar')),
      ],
    );
  }

  Widget _sectionHeader(String label) {
    return Padding(
      padding: const EdgeInsets.only(top: 16, bottom: 8),
      child: Text(
        label,
        style: const TextStyle(
          fontWeight: FontWeight.w700,
          fontSize: 12,
          letterSpacing: 0.5,
          color: AppTokens.mutedForeground,
        ),
      ),
    );
  }

  Widget _formRow(bool isMobile, List<Widget> children) {
    if (isMobile) {
      return Column(
        children: children
            .expand((w) => [w, const SizedBox(height: 10)])
            .toList()
          ..removeLast(),
      );
    }
    return Row(
      children: children
          .expand((w) => [Expanded(child: w), const SizedBox(width: 10)])
          .toList()
        ..removeLast(),
    );
  }

  void _submit() {
    if (!_formKey.currentState!.validate()) return;

    Navigator.of(context).pop(
      SupplierInput(
        id: widget.initial?.id,
        legalName: _legalNameController.text,
        tradeName: _tradeNameController.text,
        rnc: _rncController.text,
        contactName: _contactController.text,
        phone: _phoneController.text,
        secondaryPhone: _secondaryPhoneController.text,
        email: _emailController.text,
        address: _addressController.text,
        city: _cityController.text,
        province: _provinceController.text,
        postalCode: _postalCodeController.text,
        documentType: _documentType,
        documentNumber: _documentNumberController.text,
        paymentTermsDays: int.tryParse(_paymentTermsController.text.trim()) ?? 0,
        comments: _commentsController.text,
        isActive: _isActive,
      ),
    );
  }
}
