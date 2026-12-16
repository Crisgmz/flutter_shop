import 'package:flutter/material.dart';

import '../../../core/theme/tokens.dart';

/// Imprime el cierre: papel de 58 u 80 mm y, en un clic, con o sin el detalle
/// de ventas (pedido del cliente, 16 dic 2026: en vez de un ajuste en
/// Configuración, elegirlo al imprimir).
///
/// Cada botón llama [onPrint] en su propio clic, sin esperas antes: en la web
/// el navegador exige el gesto del usuario para abrir la ventana de
/// impresión.
class ClosurePrintDialog extends StatefulWidget {
  const ClosurePrintDialog({
    super.key,
    required this.onPrint,
    this.title = 'Imprimir cierre',
    this.message,
    this.extraAction,
    this.closeOnPrint = true,
  });

  final void Function(double widthMm, bool withSalesDetail) onPrint;
  final String title;
  final String? message;

  /// Otro botón al pie (p. ej. "Imprimir desglose" al cerrar la caja).
  final Widget? extraAction;

  /// Al cerrar la caja el cuadro se queda abierto para sacar también el
  /// desglose; desde el historial se cierra al imprimir.
  final bool closeOnPrint;

  @override
  State<ClosurePrintDialog> createState() => _ClosurePrintDialogState();
}

class _ClosurePrintDialogState extends State<ClosurePrintDialog> {
  double _widthMm = 80;

  void _print(bool withSalesDetail) {
    widget.onPrint(_widthMm, withSalesDetail);
    if (widget.closeOnPrint) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.message != null) ...[
            Text(widget.message!),
            const SizedBox(height: AppTokens.s12),
          ],
          SegmentedButton<double>(
            segments: const [
              ButtonSegment(value: 80, label: Text('80 mm')),
              ButtonSegment(value: 58, label: Text('58 mm')),
            ],
            selected: {_widthMm},
            onSelectionChanged: (s) => setState(() => _widthMm = s.first),
            showSelectedIcon: false,
          ),
          const SizedBox(height: AppTokens.s16),
          OutlinedButton.icon(
            onPressed: () => _print(false),
            icon: const Icon(Icons.receipt_outlined, size: 18),
            label: const Text('Imprimir sin detalle de ventas'),
          ),
          const SizedBox(height: AppTokens.s8),
          FilledButton.icon(
            onPressed: () => _print(true),
            icon: const Icon(Icons.receipt_long, size: 18),
            label: const Text('Imprimir con detalle de ventas'),
          ),
        ],
      ),
      actions: [
        if (widget.extraAction != null) widget.extraAction!,
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(widget.closeOnPrint ? 'Cancelar' : 'Listo'),
        ),
      ],
    );
  }
}
