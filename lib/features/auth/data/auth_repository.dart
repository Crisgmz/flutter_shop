import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/config/env.dart';

class AuthRepository {
  AuthRepository(this._client);

  final SupabaseClient _client;

  Session? get currentSession => _client.auth.currentSession;

  Stream<AuthState> get authStateChanges => _client.auth.onAuthStateChange;

  Future<void> signInWithPassword({
    required String email,
    required String password,
  }) async {
    await _client.auth.signInWithPassword(email: email, password: password);
  }

  /// Crea cuenta + empresa nueva en un solo flujo (Fase 2 multi-tenant):
  ///   1) `auth.signUp` — crea el usuario en Supabase.
  ///   2) Si Supabase devolvió sesión (email-confirm OFF), llama al RPC
  ///      `bootstrap_new_company` que crea atomicamente company, sucursal,
  ///      profile (admin) y app_settings.
  ///   3) Si la sesión no viene en signUp (email-confirm ON), se devuelve
  ///      `needsEmailConfirmation = true` y el bootstrap queda para cuando
  ///      el usuario confirme y haga login por primera vez.
  Future<SignUpResult> signUpAndBootstrap({
    required String email,
    required String password,
    required String companyName,
    String? fullName,
    String? phone,
  }) async {
    final response = await _client.auth.signUp(
      email: email,
      password: password,
    );

    if (response.user == null) {
      throw Exception('No se pudo crear la cuenta.');
    }

    // Si Supabase no devolvió sesión, el email-confirm está activo.
    if (response.session == null) {
      return SignUpResult(needsEmailConfirmation: true);
    }

    try {
      await _bootstrap(companyName, fullName, phone);
    } catch (e) {
      // Si el bootstrap falla, dejamos al usuario logueado pero sin company.
      // El router lo va a mandar a /onboarding cuando detecte que falta el
      // profile.
      rethrow;
    }
    return SignUpResult(needsEmailConfirmation: false);
  }

  /// Llama al RPC bootstrap. Se usa cuando el usuario ya tenía sesión
  /// (email-confirm OFF entró directamente, o vuelve a entrar después de
  /// confirmar email).
  Future<void> bootstrapCompany({
    required String companyName,
    String? fullName,
    String? phone,
  }) async {
    await _bootstrap(companyName, fullName, phone);
  }

  Future<void> _bootstrap(
    String companyName,
    String? fullName,
    String? phone,
  ) async {
    final result = await _client.rpc(
      'bootstrap_new_company',
      params: _bootstrapParams(companyName, fullName, phone),
    );
    await _applyNewCompanySettings(result);
  }

  /// Interruptores de Configuración con los que nace una cuenta nueva en esta
  /// app. Van aparte porque cambiar el default de la columna también cambiaría
  /// las cuentas nuevas de shop-plus (misma base).
  static const newCompanySettings = <String, Object>{
    // "Trabajar con IMEI / números de serie" (pedido del dueño, 11 dic 2026).
    'inv_imei_mode': true,
    // "Seleccionar persona de ventas durante la venta": el selector de
    // vendedor sale en el POS (pedido del dueño, 16 dic 2026).
    'emp_pick_seller_during_sale': true,
    // "Precio incluye ITBIS": el producto nuevo arranca en "ITBIS incluido
    // en el precio"; "aparte" se escoge a mano (pedido del dueño, 21 dic).
    'tax_default_price_includes_tax': true,
  };

  /// La cuenta ya quedó creada: si esto falla no se tumba el registro, el
  /// dueño lo puede prender en Configuración.
  Future<void> _applyNewCompanySettings(Object? bootstrapResult) async {
    final id = bootstrapResult is Map
        ? bootstrapResult['app_settings_id']
        : null;
    if (id == null) return;
    try {
      await _client
          .from('app_settings')
          .update({
            ...newCompanySettings,
            'updated_by': _client.auth.currentUser?.id,
          })
          .eq('id', id);
    } catch (_) {}
  }

  /// En Busi Pos la sucursal nace con el nombre de la compañía; en Shop+,
  /// "Sucursal principal" (el default de la función).
  static Map<String, dynamic> _bootstrapParams(
    String companyName,
    String? fullName,
    String? phone,
  ) => {
    'p_company_name': companyName,
    if (Env.syncsCompanyAndBranchName) 'p_branch_name': companyName,
    'p_full_name': fullName,
    'p_phone': phone,
  };

  /// Manda el correo de "Olvidé mi contraseña". La plantilla del servidor
  /// (`web/correo/recuperar-clave.html`) arma el enlace con [redirectTo]
  /// (el origen de esta app) + `/#/restablecer-clave?token_hash=...`.
  /// Si el correo no tiene cuenta, el servidor responde igual (no lo revela).
  Future<void> sendPasswordReset({
    required String email,
    String? redirectTo,
  }) async {
    await _client.auth.resetPasswordForEmail(email, redirectTo: redirectTo);
  }

  /// Canjea el enlace del correo por la sesión del dueño de la cuenta. Sirve
  /// una sola vez y en cualquier navegador (no depende de dónde se pidió).
  Future<void> verifyPasswordReset(String tokenHash) async {
    await _client.auth.verifyOTP(
      type: OtpType.recovery,
      tokenHash: tokenHash,
    );
  }

  Future<void> updatePassword(String password) async {
    await _client.auth.updateUser(UserAttributes(password: password));
  }

  Future<void> signOut() async {
    await _client.auth.signOut();
  }
}

class SignUpResult {
  const SignUpResult({required this.needsEmailConfirmation});
  final bool needsEmailConfirmation;
}
