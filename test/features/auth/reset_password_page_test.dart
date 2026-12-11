import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show AuthException;

import 'package:flutter_app/features/auth/data/auth_repository.dart';
import 'package:flutter_app/features/auth/presentation/auth_providers.dart';
import 'package:flutter_app/features/auth/presentation/reset_password_page.dart';

class _FakeAuthRepository implements AuthRepository {
  final verified = <String>[];
  final passwords = <String>[];
  Object? verifyError;
  Object? updateError;

  @override
  Future<void> verifyPasswordReset(String tokenHash) async {
    verified.add(tokenHash);
    if (verifyError != null) throw verifyError!;
  }

  @override
  Future<void> updatePassword(String password) async {
    passwords.add(password);
    final error = updateError;
    updateError = null; // falla solo una vez
    if (error != null) throw error;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _pump(
  WidgetTester tester,
  _FakeAuthRepository repository,
  String location,
) async {
  final router = GoRouter(
    initialLocation: location,
    routes: [
      GoRoute(
        path: resetPasswordRoute,
        builder: (_, state) => ResetPasswordPage(
          tokenHash: state.uri.queryParameters['token_hash'],
        ),
      ),
      GoRoute(path: '/panel', builder: (_, _) => const Text('PANEL')),
      GoRoute(path: '/login', builder: (_, _) => const Text('LOGIN')),
    ],
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [authRepositoryProvider.overrideWithValue(repository)],
      child: MaterialApp.router(routerConfig: router),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _fillAndSave(WidgetTester tester, String password) async {
  await tester.enterText(
    find.widgetWithText(TextFormField, 'Contraseña nueva'),
    password,
  );
  await tester.enterText(
    find.widgetWithText(TextFormField, 'Repite la contraseña'),
    password,
  );
  await tester.tap(find.text('Guardar contraseña'));
  await tester.pumpAndSettle();
}

void main() {
  const link = '$resetPasswordRoute?token_hash=pkce_abc&type=recovery';

  testWidgets('sin token_hash: enlace no válido', (tester) async {
    final repository = _FakeAuthRepository();
    await _pump(tester, repository, resetPasswordRoute);

    expect(find.text('Enlace no válido'), findsOneWidget);
    await tester.tap(find.text('Ir al login'));
    await tester.pumpAndSettle();
    expect(find.text('LOGIN'), findsOneWidget);
  });

  testWidgets('canjea el enlace al guardar, cambia la clave y entra',
      (tester) async {
    final repository = _FakeAuthRepository();
    await _pump(tester, repository, link);

    // Abrir la página no gasta el enlace.
    expect(repository.verified, isEmpty);

    await _fillAndSave(tester, ' nueva123 ');

    expect(repository.verified, ['pkce_abc']);
    expect(repository.passwords, ['nueva123']);
    expect(find.text('PANEL'), findsOneWidget);
  });

  testWidgets('las dos contraseñas deben coincidir', (tester) async {
    final repository = _FakeAuthRepository();
    await _pump(tester, repository, link);

    await tester.enterText(
      find.widgetWithText(TextFormField, 'Contraseña nueva'),
      'nueva123',
    );
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Repite la contraseña'),
      'otra1234',
    );
    await tester.tap(find.text('Guardar contraseña'));
    await tester.pumpAndSettle();

    expect(find.text('Las contraseñas no coinciden'), findsOneWidget);
    expect(repository.verified, isEmpty);
  });

  testWidgets('enlace vencido o usado: lo dice y no cambia la clave',
      (tester) async {
    final repository = _FakeAuthRepository()
      ..verifyError = const AuthException(
        'Token has expired or is invalid',
        statusCode: '403',
        code: 'otp_expired',
      );
    await _pump(tester, repository, link);

    await _fillAndSave(tester, 'nueva123');

    expect(find.text('Enlace no válido'), findsOneWidget);
    expect(repository.passwords, isEmpty);
  });

  testWidgets('clave igual a la anterior: avisa y reintenta sin re-canjear',
      (tester) async {
    final repository = _FakeAuthRepository()
      ..updateError = const AuthException(
        'New password should be different from the old password.',
        statusCode: '422',
        code: 'same_password',
      );
    await _pump(tester, repository, link);

    await _fillAndSave(tester, 'vieja123');
    expect(
      find.text('La contraseña nueva debe ser distinta a la anterior.'),
      findsOneWidget,
    );

    await _fillAndSave(tester, 'nueva123');
    expect(repository.verified, ['pkce_abc']);
    expect(repository.passwords, ['vieja123', 'nueva123']);
    expect(find.text('PANEL'), findsOneWidget);
  });
}
