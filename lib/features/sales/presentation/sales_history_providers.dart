import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../auth/presentation/auth_providers.dart';
import '../data/sales_history_repository.dart';

final salesHistoryRepositoryProvider =
    Provider<SalesHistoryRepository>((ref) {
  final client = ref.watch(supabaseClientProvider);
  return SalesHistoryRepository(client);
});

/// Filtros activos en el historial (fecha + búsqueda + status).
final salesHistoryFilterProvider =
    StateProvider<SalesHistoryFilter>((ref) {
  return const SalesHistoryFilter();
});

/// Página actual (0-indexada). Cambia con los botones de paginación.
final salesHistoryPageIndexProvider = StateProvider<int>((ref) => 0);

/// Datos de la página actual (re-fetch cuando cambian filtros o índice).
/// Si el servidor corta por tiempo o se cae la conexión, reintenta solo
/// mientras la pantalla sigue "cargando" (pedido del dueño, 20 dic 2026:
/// nunca mostrar el 57014).
final salesHistoryPageProvider =
    FutureProvider.autoDispose<SalesHistoryPage>((ref) async {
  final repo = ref.watch(salesHistoryRepositoryProvider);
  final filter = ref.watch(salesHistoryFilterProvider);
  final index = ref.watch(salesHistoryPageIndexProvider);
  var disposed = false;
  ref.onDispose(() => disposed = true);
  return retryTransientLoad(
    () => repo.fetchPage(pageIndex: index, filter: filter),
    cancelled: () => disposed,
  );
});

/// Esperas entre intentos: 4 intentos en total.
const historyRetryDelays = [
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
  List<Duration> delays = historyRetryDelays,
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

/// Clave del detalle: id del documento + si es una devolución. El historial es
/// unificado, así que el id solo no alcanza para saber en qué tabla buscar.
typedef SalesHistoryDetailKey = ({String id, bool isReturn});

/// Detalle bajo demanda (venta o devolución).
final salesHistoryDetailProvider = FutureProvider.autoDispose
    .family<SalesHistoryDetail?, SalesHistoryDetailKey>((ref, key) async {
  final repo = ref.watch(salesHistoryRepositoryProvider);
  return key.isReturn
      ? repo.fetchReturnDetail(key.id)
      : repo.fetchDetail(key.id);
});
