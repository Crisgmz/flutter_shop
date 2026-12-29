import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/theme/tokens.dart';
import '../../../shared/formatters/formatters.dart';
import '../data/sales_history_repository.dart';
import 'sales_history_providers.dart';
import '../../../shared/widgets/empty_state.dart';

/// Corrige una devolución (migración 126, admin o supervisor): quitar líneas
/// que el cliente no devolvió, bajar cantidades, corregir precios, cambiar
/// Efectivo ↔ Nota de crédito y las notas. No agrega líneas: lo que faltó se
/// devuelve con otra devolución.
///
/// Guarda él mismo (así un error de la base se ve aquí sin perder lo
/// escrito) y devuelve el resultado; null si se cancela.
class ReturnEditDialog extends ConsumerStatefulWidget {
  const ReturnEditDialog({super.key, required this.returnId});

  final String returnId;

  @override
  ConsumerState<ReturnEditDialog> createState() => _ReturnEditDialogState();
}

const _methodLabels = <String, String>{
  'cash': 'Efectivo',
  'credit_note': 'Nota de crédito o consumir',
  'card': 'Tarjeta',
  'transfer': 'Transferencia',
};

class _ReturnEditDialogState extends ConsumerState<ReturnEditDialog> {
  SalesHistoryDetail? _detail;
  final _lines = <_EditLine>[];
  final _notes = TextEditingController();
  String _method = 'cash';
  String? _loadError;
  String? _error;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final detail = await ref
          .read(salesHistoryRepositoryProvider)
          .fetchReturnDetail(widget.returnId);
      if (!mounted) return;
      if (detail == null) {
        setState(() => _loadError = 'No se encontró la devolución.');
        return;
      }
      setState(() {
        _detail = detail;
        _lines.addAll(detail.items.map(_EditLine.new));
        _notes.text = detail.sale.notes ?? '';
        _method = detail.paymentMethod ?? 'cash';
      });
    } catch (e) {
      if (mounted) setState(() => _loadError = loadErrorMessage('No se pudo cargar', e));
    }
  }

  @override
  void dispose() {
    for (final line in _lines) {
      line.dispose();
    }
    _notes.dispose();
    super.dispose();
  }

  bool get _hasClient => (_detail?.sale.clientId ?? '').isNotEmpty;

  double get _newTotal => _lines
      .where((l) => l.keep)
      .fold(0, (sum, l) => sum + (l.quantity ?? 0) * (l.unitPrice ?? 0));

  /// Primer problema que impide guardar, o null.
  String? _validate() {
    final kept = _lines.where((l) => l.keep).toList();
    if (kept.isEmpty) {
      return 'La devolución tiene que quedarse con al menos un artículo.';
    }
    for (final line in kept) {
      final name = line.item.description;
      final qty = line.quantity;
      if (qty == null || qty <= 0 || qty > line.item.quantity + 0.0005) {
        return 'Cantidad de "$name": mayor que 0 y no más de '
            '${_fmtQty(line.item.quantity)}.';
      }
      final price = line.unitPrice;
      if (price == null || price <= 0) {
        return 'El precio de "$name" debe ser mayor que 0. Si el cliente no '
            'lo devolvió, desmarca la línea.';
      }
      if (line.imeis.length > qty) {
        return '"$name" tiene ${line.imeis.length} IMEI(s) marcados para '
            '${_fmtQty(qty)} unidad(es).';
      }
    }
    if (_method == 'credit_note' && !_hasClient) {
      return 'La nota de crédito necesita un cliente.';
    }
    return null;
  }

  Future<void> _save() async {
    final problem = _validate();
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final result = await ref.read(salesHistoryRepositoryProvider).editReturn(
            returnId: widget.returnId,
            lines: [
              for (final line in _lines.where((l) => l.keep))
                ReturnEditLine(
                  id: line.item.id,
                  quantity: line.quantity!,
                  unitPrice: line.unitPrice!,
                  imeis: line.imeis.toList(growable: false),
                ),
            ],
            refundMethod: _method,
            notes: _notes.text.trim(),
          );
      if (mounted) Navigator.of(context).pop(result);
    } on PostgrestException catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = e.message;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = 'No se pudo guardar: $e';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final detail = _detail;
    final methods = <String>{
      'cash',
      'credit_note',
      // Un método viejo (tarjeta, transferencia) se puede dejar como está.
      if (detail?.paymentMethod != null) detail!.paymentMethod!,
    };

    return AlertDialog(
      title: Text(
        detail == null
            ? 'Editar devolución'
            : 'Editar devolución ${detail.sale.saleNumber}',
      ),
      content: SizedBox(
        width: 640,
        child: _loadError != null
            ? Text(_loadError!)
            : detail == null
                ? const Padding(
                    padding: EdgeInsets.all(AppTokens.s24),
                    child: Center(child: CircularProgressIndicator()),
                  )
                : SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Text(
                          'Desmarca lo que el cliente NO devolvió: sale del '
                          'inventario. Para devolver algo más, haz otra '
                          'devolución.',
                          style: TextStyle(color: AppTokens.mutedForeground),
                        ),
                        const SizedBox(height: AppTokens.s12),
                        for (final line in _lines) ...[
                          _LineEditor(
                            line: line,
                            enabled: !_saving,
                            onChanged: () => setState(() => _error = null),
                          ),
                          const SizedBox(height: AppTokens.s8),
                        ],
                        const SizedBox(height: AppTokens.s8),
                        const Text('Reembolso'),
                        const SizedBox(height: AppTokens.s6),
                        SegmentedButton<String>(
                          segments: [
                            for (final method in methods)
                              ButtonSegment(
                                value: method,
                                enabled: method != 'credit_note' || _hasClient,
                                label: Text(_methodLabels[method] ?? method),
                              ),
                          ],
                          selected: {_method},
                          onSelectionChanged: _saving
                              ? null
                              : (value) => setState(() {
                                    _method = value.first;
                                    _error = null;
                                  }),
                        ),
                        if (!_hasClient)
                          const Padding(
                            padding: EdgeInsets.only(top: AppTokens.s4),
                            child: Text(
                              'Sin cliente no se puede dar nota de crédito.',
                              style: TextStyle(
                                color: AppTokens.mutedForeground,
                                fontSize: 12,
                              ),
                            ),
                          ),
                        const SizedBox(height: AppTokens.s12),
                        TextField(
                          controller: _notes,
                          enabled: !_saving,
                          maxLines: 2,
                          decoration: const InputDecoration(
                            labelText: 'Notas',
                          ),
                        ),
                        const SizedBox(height: AppTokens.s12),
                        Text(
                          'Total: ${money(_newTotal)}  '
                          '(antes ${money(detail.sale.totalAmount.abs())})',
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        if (_error != null) ...[
                          const SizedBox(height: AppTokens.s12),
                          Text(
                            _error!,
                            style: const TextStyle(color: AppTokens.destructive),
                          ),
                        ],
                      ],
                    ),
                  ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(),
          child: const Text('Cancelar'),
        ),
        FilledButton(
          onPressed: _saving || detail == null ? null : _save,
          child: _saving
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('Guardar'),
        ),
      ],
    );
  }
}

/// Estado de una línea en el editor.
class _EditLine {
  _EditLine(this.item)
      : qty = TextEditingController(text: _fmtQty(item.quantity)),
        price = TextEditingController(text: item.unitPrice.toStringAsFixed(2)),
        imeis = {...item.imeis};

  final SalesHistoryItem item;
  bool keep = true;
  final TextEditingController qty;
  final TextEditingController price;
  final Set<String> imeis;

  double? get quantity => _parse(qty.text);
  double? get unitPrice => _parse(price.text);

  void dispose() {
    qty.dispose();
    price.dispose();
  }
}

class _LineEditor extends StatelessWidget {
  const _LineEditor({
    required this.line,
    required this.enabled,
    required this.onChanged,
  });

  final _EditLine line;
  final bool enabled;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    final item = line.item;
    final decimals = FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'));
    return StatefulBuilder(
      builder: (context, setLocal) {
        void changed(VoidCallback fn) {
          setLocal(fn);
          onChanged();
        }

        return Container(
          padding: const EdgeInsets.all(AppTokens.s8),
          decoration: BoxDecoration(
            border: Border.all(color: AppTokens.border),
            borderRadius: BorderRadius.circular(AppTokens.radiusS),
            color: line.keep ? null : AppTokens.muted,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Checkbox(
                    value: line.keep,
                    onChanged: enabled
                        ? (value) => changed(() => line.keep = value ?? false)
                        : null,
                  ),
                  Expanded(
                    child: Text(
                      item.description,
                      style: TextStyle(
                        decoration:
                            line.keep ? null : TextDecoration.lineThrough,
                      ),
                    ),
                  ),
                  Text(
                    'Devuelto: ${_fmtQty(item.quantity)} × '
                    '${money(item.unitPrice)}',
                    style: const TextStyle(
                      color: AppTokens.mutedForeground,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
              if (line.keep) ...[
                Row(
                  children: [
                    const SizedBox(width: AppTokens.s8),
                    SizedBox(
                      width: 110,
                      child: TextField(
                        controller: line.qty,
                        enabled: enabled,
                        inputFormatters: [decimals],
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        decoration: const InputDecoration(
                          labelText: 'Cantidad',
                          isDense: true,
                        ),
                        onChanged: (_) => changed(() {}),
                      ),
                    ),
                    const SizedBox(width: AppTokens.s8),
                    SizedBox(
                      width: 140,
                      child: TextField(
                        controller: line.price,
                        enabled: enabled,
                        inputFormatters: [decimals],
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        decoration: const InputDecoration(
                          labelText: 'Precio',
                          isDense: true,
                        ),
                        onChanged: (_) => changed(() {}),
                      ),
                    ),
                    const Spacer(),
                    Text(
                      money((line.quantity ?? 0) * (line.unitPrice ?? 0)),
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ],
                ),
                if (item.imeis.isNotEmpty) ...[
                  const SizedBox(height: AppTokens.s6),
                  Wrap(
                    spacing: AppTokens.s6,
                    runSpacing: AppTokens.s4,
                    children: [
                      for (final imei in item.imeis)
                        FilterChip(
                          label: Text(imei),
                          selected: line.imeis.contains(imei),
                          onSelected: enabled
                              ? (selected) => changed(() {
                                    selected
                                        ? line.imeis.add(imei)
                                        : line.imeis.remove(imei);
                                    // Una unidad por equipo: la cantidad
                                    // sigue a los IMEIs marcados.
                                    if (item.imeis.length ==
                                        item.quantity.round()) {
                                      line.qty.text =
                                          line.imeis.length.toString();
                                    }
                                  })
                              : null,
                        ),
                    ],
                  ),
                ],
              ],
            ],
          ),
        );
      },
    );
  }
}

double? _parse(String text) =>
    double.tryParse(text.trim().replaceAll(',', '.'));

String _fmtQty(double value) => value == value.roundToDouble()
    ? value.toInt().toString()
    : value.toStringAsFixed(3);
