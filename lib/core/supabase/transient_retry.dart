import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Esperas entre intentos: 4 intentos en total.
const transientRetryDelays = [
  Duration(seconds: 1),
  Duration(seconds: 2),
  Duration(seconds: 4),
];

/// El servidor cortó la consulta por tiempo (57014), respondió con error de
/// servidor, o la conexión se cayó: vale la pena reintentar.
bool isTransientLoadError(Object error) {
  if (error is PostgrestException) {
    // `code` es el SQLSTATE (42501, 57014…) o, si el servidor no respondió
    // con JSON, el estado HTTP: solo un 5xx de 3 dígitos es del servidor.
    final code = error.code ?? '';
    return code == '57014' || RegExp(r'^5\d\d$').hasMatch(code);
  }
  if (error is TimeoutException) return true;
  final text = error.toString();
  return text.contains('ClientException') || text.contains('Failed to fetch');
}

/// Corre [load] y, ante un error pasajero, lo repite tras cada espera de
/// [delays]. Otro tipo de error, o [cancelled] (la pantalla ya pidió otra
/// cosa), corta los reintentos.
Future<T> retryTransientLoad<T>(
  Future<T> Function() load, {
  List<Duration> delays = transientRetryDelays,
  bool Function()? cancelled,
}) async {
  for (var attempt = 0;; attempt++) {
    try {
      return await load();
    } catch (error) {
      if (attempt >= delays.length ||
          !isTransientLoadError(error) ||
          (cancelled?.call() ?? false)) {
        rethrow;
      }
      await Future<void>.delayed(delays[attempt]);
      if (cancelled?.call() ?? false) rethrow;
    }
  }
}

/// [retryTransientLoad] para el cuerpo de un provider: deja de reintentar
/// en cuanto el provider se descarta o se invalida (ya hay otra carga).
///
/// En horas pico la base corta consultas por tiempo (57014, PROLICOR en
/// Cobros, 28 dic 2026). La pantalla sigue en "cargando" mientras reintenta
/// en vez de enseñar el error.
Future<T> loadWithRetry<T>(Ref ref, Future<T> Function() load) {
  var disposed = false;
  ref.onDispose(() => disposed = true);
  return retryTransientLoad(load, cancelled: () => disposed);
}
