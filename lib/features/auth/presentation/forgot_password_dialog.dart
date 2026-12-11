import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show AuthException;

import '../../../core/theme/tokens.dart';
import 'auth_providers.dart';

/// "¿Olvidaste tu contraseña?" del login: pide el correo y manda el enlace
/// para crear una contraseña nueva (pantalla `/restablecer-clave`).
class ForgotPasswordDialog extends ConsumerStatefulWidget {
  const ForgotPasswordDialog({super.key, this.initialEmail = ''});

  final String initialEmail;

  @override
  ConsumerState<ForgotPasswordDialog> createState() =>
      _ForgotPasswordDialogState();
}

class _ForgotPasswordDialogState extends ConsumerState<ForgotPasswordDialog> {
  late final _emailController = TextEditingController(
    text: widget.initialEmail,
  );
  final _formKey = GlobalKey<FormState>();

  bool _sending = false;
  String? _sentTo;
  String? _error;

  @override
  void dispose() {
    _emailController.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    if (!_formKey.currentState!.validate()) return;
    final email = _emailController.text.trim();
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      await ref.read(authRepositoryProvider).sendPasswordReset(
            email: email,
            // El enlace del correo vuelve a este mismo sitio (cada dominio
            // del SaaS recibe el suyo). Fuera del navegador no hay origen.
            redirectTo: kIsWeb ? Uri.base.origin : null,
          );
      if (mounted) setState(() => _sentTo = email);
    } catch (error) {
      if (mounted) setState(() => _error = _sendErrorMessage(error));
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final sentTo = _sentTo;
    return AlertDialog(
      title: const Text('Restablecer contraseña'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 380),
        child: sentTo != null
            ? Text(
                'Listo. Si $sentTo tiene una cuenta, le llegará un correo '
                'con un enlace para crear una contraseña nueva.\n\n'
                'Revisa también la carpeta de correo no deseado (spam).',
              )
            : Form(
                key: _formKey,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text(
                      'Escribe el correo con el que entras al sistema y te '
                      'enviaremos un enlace para crear una contraseña nueva.',
                    ),
                    const SizedBox(height: AppTokens.s16),
                    TextFormField(
                      controller: _emailController,
                      autofocus: true,
                      enabled: !_sending,
                      keyboardType: TextInputType.emailAddress,
                      textInputAction: TextInputAction.send,
                      onFieldSubmitted: (_) => _sending ? null : _send(),
                      decoration: const InputDecoration(labelText: 'Correo'),
                      validator: (value) {
                        final text = value?.trim() ?? '';
                        if (text.isEmpty) return 'Ingresa el correo';
                        if (!text.contains('@')) return 'Correo inválido';
                        return null;
                      },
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
      actions: sentTo != null
          ? [
              FilledButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('Entendido'),
              ),
            ]
          : [
              TextButton(
                onPressed: _sending ? null : () => Navigator.of(context).pop(),
                child: const Text('Cancelar'),
              ),
              FilledButton(
                onPressed: _sending ? null : _send,
                child: _sending
                    ? const SizedBox(
                        height: 18,
                        width: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Text('Enviar enlace'),
              ),
            ],
    );
  }
}

String _sendErrorMessage(Object error) {
  if (error is AuthException && error.statusCode == '429') {
    return 'Ya se pidió un enlace hace poco. Espera unos minutos y vuelve '
        'a intentarlo.';
  }
  return 'No se pudo enviar el correo ahora mismo. Intenta más tarde o '
      'pídele al administrador que te cambie la contraseña desde Usuarios.';
}
