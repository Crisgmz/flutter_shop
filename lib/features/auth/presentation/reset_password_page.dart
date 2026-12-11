import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show AuthException;

import '../../../core/config/env.dart';
import '../../../core/theme/tokens.dart';
import '../../../shared/widgets/app_snackbar.dart';
import 'auth_providers.dart';

/// Ruta del enlace del correo. La plantilla `web/correo/recuperar-clave.html`
/// la escribe tal cual: si cambia aquí, cambia allá.
const resetPasswordRoute = '/restablecer-clave';

/// Destino del enlace de "¿Olvidaste tu contraseña?":
/// `/#/restablecer-clave?token_hash=...&type=recovery`.
///
/// El enlace se canjea al guardar (no al abrir la página), así un lector de
/// correo que visite el enlace antes que la persona no lo gasta.
class ResetPasswordPage extends ConsumerStatefulWidget {
  const ResetPasswordPage({super.key, this.tokenHash});

  final String? tokenHash;

  @override
  ConsumerState<ResetPasswordPage> createState() => _ResetPasswordPageState();
}

class _ResetPasswordPageState extends ConsumerState<ResetPasswordPage> {
  final _passwordController = TextEditingController();
  final _confirmController = TextEditingController();
  final _formKey = GlobalKey<FormState>();

  bool _showPassword = false;
  bool _saving = false;

  /// El enlace ya se canjeó: si guardar la contraseña falla (p. ej. igual a
  /// la anterior), se reintenta solo el cambio.
  bool _verified = false;

  /// El enlace venció, ya se usó o no trae el código.
  late bool _linkDead = (widget.tokenHash ?? '').isEmpty;
  String? _error;

  @override
  void dispose() {
    _passwordController.dispose();
    _confirmController.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    final repository = ref.read(authRepositoryProvider);
    try {
      if (!_verified) {
        try {
          await repository.verifyPasswordReset(widget.tokenHash!);
        } on AuthException {
          if (mounted) setState(() => _linkDead = true);
          return;
        }
        _verified = true;
      }
      // Igual que el login, que entra con la clave sin espacios a los lados.
      await repository.updatePassword(_passwordController.text.trim());
      if (!mounted) return;
      AppSnackBar.success(context, 'Contraseña cambiada. Ya estás dentro.');
      context.go('/panel');
    } catch (error) {
      if (mounted) setState(() => _error = _updateErrorMessage(error));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return Scaffold(
      body: DecoratedBox(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [AppTokens.authBlue, AppTokens.authBlueDark],
          ),
        ),
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(AppTokens.s16),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(AppTokens.s24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        Env.appName,
                        textAlign: TextAlign.center,
                        style: textTheme.headlineSmall?.copyWith(
                          fontWeight: FontWeight.w800,
                          color: AppTokens.authBlue,
                          letterSpacing: 0.5,
                        ),
                      ),
                      const SizedBox(height: AppTokens.s8),
                      Text(
                        _linkDead
                            ? 'Enlace no válido'
                            : 'Crea tu contraseña nueva',
                        textAlign: TextAlign.center,
                        style: textTheme.bodyMedium,
                      ),
                      const SizedBox(height: AppTokens.s24),
                      if (_linkDead) ..._deadLink() else _form(),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _deadLink() => [
        const Text(
          'Este enlace venció o ya se usó. En el login toca '
          '"¿Olvidaste tu contraseña?" para recibir uno nuevo.',
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: AppTokens.s20),
        FilledButton(
          onPressed: () => context.go('/login'),
          child: const Text('Ir al login'),
        ),
      ];

  Widget _form() {
    return Form(
      key: _formKey,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextFormField(
            controller: _passwordController,
            obscureText: !_showPassword,
            autofocus: true,
            enabled: !_saving,
            textInputAction: TextInputAction.next,
            decoration: InputDecoration(
              labelText: 'Contraseña nueva',
              suffixIcon: IconButton(
                icon: Icon(
                  _showPassword
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined,
                ),
                tooltip: _showPassword ? 'Ocultar' : 'Mostrar',
                onPressed: () =>
                    setState(() => _showPassword = !_showPassword),
              ),
            ),
            validator: (value) {
              if ((value ?? '').trim().length < 6) {
                return 'Mínimo 6 caracteres';
              }
              return null;
            },
          ),
          const SizedBox(height: AppTokens.s12),
          TextFormField(
            controller: _confirmController,
            obscureText: !_showPassword,
            enabled: !_saving,
            textInputAction: TextInputAction.done,
            onFieldSubmitted: (_) => _saving ? null : _save(),
            decoration: const InputDecoration(labelText: 'Repite la contraseña'),
            validator: (value) {
              if ((value ?? '').trim() != _passwordController.text.trim()) {
                return 'Las contraseñas no coinciden';
              }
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
          const SizedBox(height: AppTokens.s20),
          FilledButton(
            onPressed: _saving ? null : _save,
            child: _saving
                ? const SizedBox(
                    height: 18,
                    width: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: AppTokens.primaryForeground,
                    ),
                  )
                : const Text('Guardar contraseña'),
          ),
        ],
      ),
    );
  }
}

String _updateErrorMessage(Object error) {
  if (error is AuthException) {
    switch (error.code) {
      case 'same_password':
        return 'La contraseña nueva debe ser distinta a la anterior.';
      case 'weak_password':
        return 'Esa contraseña es muy débil. Prueba con una más larga.';
    }
  }
  return 'No se pudo guardar la contraseña. Intenta de nuevo.';
}
