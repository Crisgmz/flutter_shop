import 'dart:convert';
import 'dart:typed_data';

import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../shared/formatters/formatters.dart';
import '../../../shared/services/staff_names.dart';

import 'cash_change.dart';
import 'open_cash_session.dart';

/// Valor del filtro de caja que significa "no recortar por caja".
const kAllCashRegisters = '__all__';

class CashSessionEntity {
  CashSessionEntity({
    required this.id,
    required this.status,
    required this.openedAt,
    required this.openingAmount,
    required this.expectedAmount,
    required this.closingAmount,
    required this.differenceAmount,
    required this.notes,
    required this.closedAt,
    this.cashRegisterId,
    this.openedBy,
    this.closedBy,
    this.closingBreakdown = const <int, int>{},
  });

  final String id;
  final String status;
  final DateTime openedAt;
  final DateTime? closedAt;
  final double openingAmount;
  final double expectedAmount;
  final double? closingAmount;
  final double? differenceAmount;
  final String? notes;

  /// Caja sobre la que se abrió la sesión. Null para sesiones legacy
  /// abiertas antes del migration de cash_registers.
  final String? cashRegisterId;

  /// Usuario que abrió la sesión. Se usa para rotular la fila con el nombre
  /// del cajero cuando la lista mezcla varios (vista admin/supervisor).
  final String? openedBy;

  /// Usuario que cerró la sesión. En una caja compartida no tiene por qué
  /// ser quien la abrió: el turno se entrega con la sesión abierta.
  final String? closedBy;

  /// Conteo del cierre por denominación (migración 85). Vacío en las sesiones
  /// cerradas antes de que se guardara el desglose.
  final Map<int, int> closingBreakdown;

  bool get isOpen => status == 'open';

  /// El cierre a ciegas dura mientras la caja está abierta: lo que protege es
  /// que el cajero no sepa si sobra antes de declarar su conteo. Ya cerrada,
  /// el cuadre completo se ve e imprime con permiso o sin él.
  bool showsReconciliation({required bool canViewLive}) =>
      canViewLive || !isOpen;

  /// Quién trabajó la sesión, para rotular la fila: el que la abrió y, si la
  /// cerró otro, también ese ("cajera2 → cajera1").
  String staffLabel(Map<String, String> namesById) {
    final opener = namesById[openedBy] ?? 'Cajero';
    if (closedBy == null || closedBy == openedBy) return opener;
    return '$opener → ${namesById[closedBy] ?? 'Cajero'}';
  }

  factory CashSessionEntity.fromMap(Map<String, dynamic> map) {
    return CashSessionEntity(
      id: (map['id'] ?? '').toString(),
      status: (map['status'] ?? '').toString(),
      openedAt:
          DateTime.tryParse((map['opened_at'] ?? '').toString()) ??
          DateTime.fromMillisecondsSinceEpoch(0),
      closedAt: map['closed_at'] == null
          ? null
          : DateTime.tryParse(map['closed_at'].toString()),
      openingAmount: _toDouble(map['opening_amount']),
      expectedAmount: _toDouble(map['expected_amount']),
      closingAmount: map['closing_amount'] == null
          ? null
          : _toDouble(map['closing_amount']),
      closingBreakdown: _parseBreakdown(map['closing_breakdown']),
      differenceAmount: map['difference_amount'] == null
          ? null
          : _toDouble(map['difference_amount']),
      notes: map['notes']?.toString(),
      cashRegisterId: _nullIfEmpty(map['cash_register_id']?.toString()),
      openedBy: _nullIfEmpty(map['opened_by']?.toString()),
      closedBy: _nullIfEmpty(map['closed_by']?.toString()),
    );
  }
}

/// Columnas de `cash_sessions` que lee [CashSessionEntity.fromMap].
const _sessionColumns =
    'id, status, opened_at, closed_at, opening_amount, expected_amount, '
    'closing_amount, difference_amount, closing_breakdown, notes, '
    'cash_register_id, opened_by, closed_by';

class CashSessionMetrics {
  CashSessionMetrics({
    required this.totalPayments,
    required this.cashPayments,
    required this.totalExpenses,
    required this.cashExpenses,
    this.cardPayments = 0,
    this.transferPayments = 0,
    this.otherPayments = 0,
    this.creditNotePayments = 0,
    this.salesTotal = 0,
    this.changeGiven = 0,
    this.cashWithdrawnForChange = 0,
    this.cashRefunds = 0,
    this.creditGenerated = 0,
    this.cashDeposits = 0,
    this.cashWithdrawals = 0,
    this.cashAdjustments = 0,
    this.byCashier = const [],
    this.sales = const [],
  });

  final double totalPayments;
  final double cashPayments;
  final double cardPayments;
  final double transferPayments;

  /// "Otro" = todo lo que no es efectivo / tarjeta / transferencia / crédito
  /// ni nota de crédito.
  final double otherPayments;

  /// Parte de las ventas pagada con saldo a favor (método `credit_note`). No
  /// es dinero que entra: el cliente ya lo tenía por una devolución.
  final double creditNotePayments;
  final double totalExpenses;
  final double cashExpenses;

  /// Total vendido en la sesión (suma de total_amount de las ventas).
  final double salesTotal;

  /// Cambio total devuelto al cliente (columna `sales.change_amount`). Es un
  /// dato contable del ticket, NO el efectivo que sale de la gaveta: cuando el
  /// cliente paga de más en efectivo, ese efectivo ya entró en `cashPayments`.
  final double changeGiven;

  /// Efectivo que realmente SALE de la gaveta por concepto de cambio: solo
  /// ocurre cuando el exceso vino por tarjeta o transferencia. Es informativo
  /// (tarjeta "Efectivo sacado de caja"); no entra en el esperado.
  final double cashWithdrawnForChange;

  /// Devoluciones reembolsadas EN EFECTIVO contra esta sesión (tabla
  /// `returns`, filas con `refund_method = 'cash'`). Sale de la gaveta.
  final double cashRefunds;

  /// Crédito generado en el turno: total de las ventas no anuladas de la
  /// sesión menos lo cobrado de esas ventas dentro de la misma sesión. No es
  /// un `payment` con método 'credit' (cuando la venta va a crédito no se
  /// inserta pago), por eso se calcula aparte.
  ///
  /// Se calcula así, y no con `balance_due`, para que el cierre sea estable en
  /// el tiempo: los abonos posteriores bajan `balance_due` y cambiaban el
  /// número al reimprimir un cierre ya cerrado.
  final double creditGenerated;

  /// Efectivo METIDO a mano en la gaveta durante el turno: movimientos
  /// `deposit` + `opening_top_up` de `cash_register_movements`. El refuerzo de
  /// apertura es una reposición de fondo, así que entra igual que un depósito.
  final double cashDeposits;

  /// Sangrías: movimientos `withdrawal` de `cash_register_movements`. Se
  /// guarda en positivo; en el esperado se resta.
  final double cashWithdrawals;

  /// Ajustes manuales (`adjustment`). El check de la tabla obliga a
  /// `amount > 0` y el trigger SQL los suma, así que aquí también suman
  /// (sobrante declarado por el cajero).
  final double cashAdjustments;

  /// Lo que hizo cada usuario dentro de la sesión, de mayor a menor venta.
  /// En una caja compartida es lo único que dice quién vendió y quién cobró
  /// el efectivo: la sesión la abre uno y la puede cerrar otro.
  final List<CashierSessionTotals> byCashier;

  /// Cada venta sin anular de la sesión, en el orden en que se hizo
  /// ("Detalle de ventas" del cierre). Suma [salesTotal].
  final List<CashSessionSale> sales;

  double get netPayments => _round2(totalPayments - totalExpenses);

  /// "Ingreso efectivo": el efectivo cobrado que SE QUEDA en la gaveta.
  /// `cashPayments` guarda lo que el cliente ENTREGÓ (2,000 por una venta de
  /// 800); aquí se le quita la devuelta que salió de ese mismo efectivo
  /// (`changeGiven − cashWithdrawnForChange`), así que da 800.
  ///
  /// Cuadra con las tarjetas: apertura + cashIncome − cashWithdrawnForChange
  /// − cashExpenses − cashRefunds + depósitos + ajustes − sangrías = esperado.
  double get cashIncome =>
      _round2(cashPayments - (changeGiven - cashWithdrawnForChange));

  /// Lo cobrado en el turno sin las devueltas (columna "Vendido" de las cajas
  /// abiertas). `totalPayments` incluye el sobrepago que se devolvió.
  double get netCollected => _round2(totalPayments - changeGiven);

  /// Efectivo esperado = apertura + cobros en efectivo − gastos en efectivo
  /// − cambio entregado − devoluciones pagadas en efectivo
  /// + depósitos/ajustes manuales − sangrías.
  ///
  /// OJO: aquí va `changeGiven` (el cambio TOTAL del ticket), NO
  /// `cashWithdrawnForChange`. No "arreglar" esto cambiando un campo por el
  /// otro: `cashPayments` ya incluye el efectivo que el cliente entregó de
  /// más, así que restar el cambio completo devuelve el neto correcto. Si se
  /// restara solo el efectivo sacado de la gaveta, el esperado quedaría
  /// inflado por el sobrepago en efectivo.
  ///
  /// Los movimientos manuales (depósitos y sangrías) SÍ mueven la gaveta y por
  /// eso entran aquí: antes se ignoraban y el cajero cargaba con la
  /// diferencia. Ver `_fetchSessionMetrics` para el detalle de por qué esos
  /// movimientos no duplican devoluciones ni gastos.
  double expectedCashFromOpening(double openingAmount) {
    return _round2(
      openingAmount +
          cashPayments -
          cashExpenses -
          changeGiven -
          cashRefunds +
          cashDeposits +
          cashAdjustments -
          cashWithdrawals,
    );
  }
}

/// Ventas y efectivo de un usuario dentro de una sesión de caja.
///
/// Las ventas (cantidad, total, devuelta) se le cargan a quien hizo la venta
/// (`sales.created_by`); el efectivo cobrado, a quien registró el pago
/// (`payments.created_by`), porque un abono desde Cobros lo puede cobrar otro.
/// La suma de [cashIncome] de todos da el `cashIncome` de la sesión.
class CashierSessionTotals {
  const CashierSessionTotals({
    required this.userId,
    required this.salesCount,
    required this.salesTotal,
    required this.cashIncome,
  });

  /// Vacío si la fila no guardó usuario.
  final String userId;
  final int salesCount;
  final double salesTotal;

  /// Efectivo que se quedó en la gaveta por este usuario: lo cobrado en
  /// efectivo menos la devuelta de sus ventas (misma fórmula que
  /// [CashSessionMetrics.cashIncome]).
  final double cashIncome;
}

/// Una venta del "Detalle de ventas" del cierre: número, con qué se pagó y
/// su total.
class CashSessionSale {
  const CashSessionSale({
    required this.saleNumber,
    required this.amounts,
    required this.total,
    this.soldAt,
  });

  final String saleNumber;

  /// Hora de la venta (`sales.created_at`).
  final DateTime? soldAt;

  /// Cuánto entró por cada método (`payment_method`) dentro de la sesión, en
  /// el orden del primer pago. El vuelto ya está descontado y lo que quedó
  /// pendiente va como `credit`: los montos suman [total].
  final Map<String, double> amounts;
  final double total;

  List<String> get methods => amounts.keys.toList(growable: false);

  /// "Efectivo", "Tarjeta"… y con varios métodos abreviado, como lo pidió
  /// el cliente: "Efec + Tar", "Efec + Trans".
  String get methodLabel => switch (amounts.length) {
        0 => '—',
        1 => paymentMethodLabel(amounts.keys.single),
        _ => amounts.keys.map(paymentMethodShortLabel).join(' + '),
      };
}

/// Ver [CashRegisterRepository.fetchClosureReport].
class CashClosureReport {
  const CashClosureReport({
    required this.metrics,
    required this.movements,
    required this.staffNames,
    this.registerName,
  });

  final CashSessionMetrics metrics;
  final List<CashMovementEntity> movements;

  /// Nombre de la caja de la sesión. Null en sesiones viejas sin caja.
  final String? registerName;

  /// Nombre por id de usuario (quien abrió, cerró y cada cajero de
  /// `metrics.byCashier`).
  final Map<String, String> staffNames;

  String nameOf(String? userId) {
    if (userId == null || userId.isEmpty) return 'Sin usuario';
    return staffNames[userId] ?? 'Cajero';
  }
}

class CashRegisterData {
  CashRegisterData({
    required this.openSession,
    required this.openMetrics,
    required this.recentSessions,
    this.pettyCashExpensesToday = 0,
    this.expectedByOpenSessionId = const {},
    this.cashierNameBySessionId = const {},
    this.registerNameBySessionId = const {},
  });

  final CashSessionEntity? openSession;
  final CashSessionMetrics? openMetrics;
  final List<CashSessionEntity> recentSessions;

  /// Quién trabajó cada sesión de `recentSessions`
  /// ([CashSessionEntity.staffLabel]). Se llena para todos: con la caja
  /// compartida también la lista del cajero trae sesiones de sus compañeros.
  final Map<String, String> cashierNameBySessionId;

  /// Nombre de la caja de cada sesión de `recentSessions` (paso 8 del lote
  /// del 11 dic). Las sesiones viejas sin caja no están en el mapa.
  final Map<String, String> registerNameBySessionId;

  /// Esperado REAL (fórmula completa de `expectedCashFromOpening`) por cada
  /// sesión ABIERTA de `recentSessions`.
  ///
  /// `cash_sessions.expected_amount` no sirve mientras la sesión está abierta:
  /// el trigger SQL solo mantiene apertura + movimientos manuales, no ve
  /// ventas, gastos ni devoluciones. Mostrar ese valor en la tabla daba dos
  /// "Esperado" distintos del mismo turno. Al cerrar, `closeSession` graba el
  /// cálculo completo, así que en las sesiones cerradas el valor de la base sí
  /// es el bueno.
  ///
  /// Si el cálculo de alguna sesión falla, esa sesión queda fuera del mapa: la
  /// UI muestra un guión en vez de un número parcial.
  final Map<String, double> expectedByOpenSessionId;

  /// Total de gastos de CAJA CHICA registrados hoy en la sucursal. Informativo:
  /// los gastos se manejan en Caja Chica, no en la sesión de la caja principal.
  final double pettyCashExpensesToday;
}

/// Vista enriquecida de una caja para el panel del dueño: incluye nombre del
/// cajero y las métricas de la sesión (pagos, gastos, esperado).
class CashSessionOverview {
  CashSessionOverview({
    required this.session,
    required this.cashierName,
    required this.cashierId,
    required this.metrics,
    this.registerName,
  });

  final CashSessionEntity session;
  final String cashierName;

  /// Null en sesiones viejas sin caja.
  final String? registerName;
  final String cashierId;
  final CashSessionMetrics metrics;

  double get expectedCash =>
      metrics.expectedCashFromOpening(session.openingAmount);
}

/// Caja física/lógica configurada en una sucursal. Cada caja puede tener
/// varios usuarios asignados (cash_register_users) que pueden operarla.
class CashRegisterEntity {
  CashRegisterEntity({
    required this.id,
    required this.name,
    required this.isActive,
    required this.assignedUserIds,
  });

  final String id;
  final String name;
  final bool isActive;
  final List<String> assignedUserIds;

  factory CashRegisterEntity.fromMap(
    Map<String, dynamic> map,
    List<String> assignedUserIds,
  ) {
    return CashRegisterEntity(
      id: (map['id'] ?? '').toString(),
      name: (map['name'] ?? '').toString(),
      isActive: map['is_active'] != false,
      assignedUserIds: List<String>.unmodifiable(assignedUserIds),
    );
  }
}

/// Una sesión abierta del usuario actual con su info de caja asociada.
/// Útil para el picker cuando hay múltiples sesiones abiertas.
class MyOpenCashSession {
  MyOpenCashSession({
    required this.sessionId,
    required this.cashRegisterId,
    required this.registerName,
    required this.openedAt,
    required this.openingAmount,
  });

  final String sessionId;
  final String? cashRegisterId;
  final String registerName;
  final DateTime openedAt;
  final double openingAmount;

  factory MyOpenCashSession.fromMap(Map<String, dynamic> map) {
    return MyOpenCashSession(
      sessionId: (map['id'] ?? '').toString(),
      cashRegisterId: _nullIfEmpty(map['cash_register_id']?.toString()),
      registerName: (map['register_name'] ?? 'Caja sin asignar').toString(),
      openedAt:
          DateTime.tryParse((map['opened_at'] ?? '').toString()) ??
              DateTime.fromMillisecondsSinceEpoch(0),
      openingAmount: _toDouble(map['opening_amount']),
    );
  }
}

class OpenCashInput {
  OpenCashInput({required this.openingAmount, this.notes, this.cashRegisterId});

  final double openingAmount;
  final String? notes;

  /// Caja sobre la que se abre la sesión. Requerido cuando la sucursal
  /// tiene cajas configuradas. Si es null, cae al flujo legacy (sesión
  /// sin caja asignada).
  final String? cashRegisterId;
}

/// Movimiento manual de efectivo dentro de la sesión activa.
class CashMovementInput {
  CashMovementInput({
    required this.movementType,
    required this.amount,
    this.reason,
    this.notes,
  });

  /// 'deposit' | 'withdrawal' | 'adjustment' | 'opening_top_up'.
  final String movementType;
  final double amount;
  final String? reason;
  final String? notes;
}

class CashMovementEntity {
  CashMovementEntity({
    required this.id,
    required this.movementType,
    required this.amount,
    required this.occurredAt,
    this.reason,
    this.notes,
    this.performedBy,
  });

  factory CashMovementEntity.fromMap(Map<String, dynamic> map) {
    return CashMovementEntity(
      id: (map['id'] ?? '').toString(),
      movementType: (map['movement_type'] ?? '').toString(),
      amount: _toDouble(map['amount']),
      occurredAt:
          DateTime.tryParse((map['occurred_at'] ?? '').toString()) ??
              DateTime.now(),
      reason: map['reason']?.toString(),
      notes: map['notes']?.toString(),
      performedBy: map['performed_by']?.toString(),
    );
  }

  final String id;

  /// 'deposit' | 'withdrawal' | 'adjustment' | 'opening_top_up'.
  final String movementType;
  final double amount;
  final DateTime occurredAt;
  final String? reason;
  final String? notes;
  final String? performedBy;

  /// Delta con signo: positivo si suma a la caja, negativo si resta.
  double get signedAmount {
    switch (movementType) {
      case 'deposit':
      case 'opening_top_up':
      case 'adjustment':
        return amount;
      case 'withdrawal':
        return -amount;
      default:
        return 0;
    }
  }

  String get typeLabel {
    switch (movementType) {
      case 'deposit':
        return 'Depósito';
      case 'withdrawal':
        return 'Sangría';
      case 'adjustment':
        return 'Ajuste';
      case 'opening_top_up':
        return 'Refuerzo de apertura';
      default:
        return movementType;
    }
  }
}

class CloseCashInput {
  CloseCashInput({
    required this.closingAmount,
    this.notes,
    this.denominations = const <int, int>{},
  });

  final double closingAmount;
  final String? notes;

  /// Desglose del conteo: denominación → cantidad de billetes/monedas. Sirve
  /// para imprimir el comprobante de efectivo contado que firma el cajero.
  final Map<int, int> denominations;
}

class CashRegisterRepository {
  CashRegisterRepository(this._client);

  final SupabaseClient _client;

  /// Vista para admin/supervisor: TODAS las cajas abiertas de la sucursal
  /// (no solo la propia) con nombre del cajero y métricas. Útil para que el
  /// dueño vea cuánto lleva vendido cada uno.
  Future<List<CashSessionOverview>> fetchOpenSessionsOverview() async {
    final branchId = await _currentBranchId();
    if (branchId == null) return const [];

    final sessionRows = await _client
        .from('cash_sessions')
        .select(_sessionColumns)
        .eq('branch_id', branchId)
        .eq('status', 'open')
        .order('opened_at', ascending: false);

    if (sessionRows.isEmpty) return const [];

    // Nombres de cajeros y de cajas en una sola llamada cada uno.
    final namesById = await fetchStaffNames(_client, [
      for (final r in sessionRows) ((r as Map)['opened_by'] ?? '').toString(),
    ]);
    final registerNames = await _fetchRegisterNames([
      for (final r in sessionRows) (r as Map)['cash_register_id']?.toString(),
    ]);

    // Métricas por sesión (en serie — pocos cajeros normalmente).
    final overviews = <CashSessionOverview>[];
    for (final raw in sessionRows) {
      final row = Map<String, dynamic>.from(raw as Map);
      final session = CashSessionEntity.fromMap(row);
      final cashierId = (row['opened_by'] ?? '').toString();
      final metrics = await _fetchSessionMetrics(session.id, branchId);
      overviews.add(
        CashSessionOverview(
          session: session,
          cashierId: cashierId,
          cashierName: namesById[cashierId] ?? 'Cajero',
          metrics: metrics,
          registerName: registerNames[session.cashRegisterId],
        ),
      );
    }
    return overviews;
  }

  /// [activeSessionId]: la caja que el usuario tiene seleccionada en el POS
  /// (`activeCashSessionIdProvider`). Cuando un mismo usuario tiene varias
  /// cajas abiertas a la vez, el cuadre/movimientos/cierre deben operar sobre
  /// ESA caja, no sobre "la última abierta". Si es null o ya no está abierta,
  /// cae a la última sesión abierta del usuario.
  /// [registerFilter]: caja por la que se recortan las "Sesiones recientes".
  /// `null` = seguir la caja que el usuario tiene activa en el POS (default:
  /// estando en la caja 1 no deben salir los cierres de la caja 2);
  /// [kAllCashRegisters] = no recortar.
  ///
  /// [allCashiers]: `true` para admin/supervisor, que deben ver los cierres de
  /// todos los cajeros de la sucursal. Un cajero solo ve los suyos.
  Future<CashRegisterData> fetchData({
    String? activeSessionId,
    String? registerFilter,
    bool allCashiers = false,
  }) async {
    final branchId = await _currentBranchId();
    if (branchId == null) {
      return CashRegisterData(
        openSession: null,
        openMetrics: null,
        recentSessions: const [],
      );
    }

    final openSession =
        await _fetchActiveOrLatestOpenSession(branchId, activeSessionId);
    // Sin caja activa (ni elección manual) no hay caja por la cual recortar:
    // se muestran todas en vez de dejar el panel vacío.
    final registerId = switch (registerFilter) {
      kAllCashRegisters => null,
      null => openSession?.cashRegisterId,
      final id => id,
    };
    final recentSessions = await _fetchRecentSessions(
      branchId,
      cashRegisterId: registerId,
      allCashiers: allCashiers,
    );
    final staffNames = await fetchStaffNames(_client, [
      for (final s in recentSessions) ...[s.openedBy, s.closedBy],
    ]);
    final cashierNameBySessionId = {
      for (final s in recentSessions) s.id: s.staffLabel(staffNames),
    };
    final registerNames = await _fetchRegisterNames([
      for (final s in recentSessions) s.cashRegisterId,
    ]);
    final registerNameBySessionId = {
      for (final s in recentSessions) s.id: ?registerNames[s.cashRegisterId],
    };
    final pettyCashExpensesToday = await _fetchPettyCashExpensesToday(branchId);

    CashSessionMetrics? metrics;
    if (openSession != null) {
      metrics = await _fetchSessionMetrics(openSession.id, branchId);
    }

    // Esperado real de las sesiones abiertas de la lista. La sesión activa ya
    // tiene sus métricas calculadas arriba, así que se reutilizan; las demás
    // (un mismo usuario puede tener varias cajas abiertas) se calculan aparte.
    // Normalmente son una o dos filas, no una tabla entera.
    final expectedByOpenSessionId = <String, double>{};
    if (openSession != null && metrics != null) {
      expectedByOpenSessionId[openSession.id] =
          metrics.expectedCashFromOpening(openSession.openingAmount);
    }
    for (final session in recentSessions) {
      if (!session.isOpen) continue;
      if (expectedByOpenSessionId.containsKey(session.id)) continue;
      try {
        final sessionMetrics = await _fetchSessionMetrics(session.id, branchId);
        expectedByOpenSessionId[session.id] =
            sessionMetrics.expectedCashFromOpening(session.openingAmount);
      } catch (_) {
        // Sin métricas no se inventa un número: la fila muestra un guión.
      }
    }

    return CashRegisterData(
      openSession: openSession,
      openMetrics: metrics,
      recentSessions: recentSessions,
      pettyCashExpensesToday: pettyCashExpensesToday,
      expectedByOpenSessionId: Map.unmodifiable(expectedByOpenSessionId),
      cashierNameBySessionId: cashierNameBySessionId,
      registerNameBySessionId: registerNameBySessionId,
    );
  }

  /// Nombre de cada caja por id, aunque esté desactivada: los cierres viejos
  /// siguen apuntando a ella.
  Future<Map<String, String>> _fetchRegisterNames(
    Iterable<String?> registerIds,
  ) async {
    final ids = {
      for (final id in registerIds)
        if (id != null && id.isNotEmpty) id,
    };
    if (ids.isEmpty) return const {};
    final rows = await _client
        .from('cash_registers')
        .select('id, name')
        .inFilter('id', ids.toList());
    return {
      for (final r in rows)
        ((r as Map)['id'] ?? '').toString(): (r['name'] ?? '').toString(),
    };
  }

  /// Suma los gastos de CAJA CHICA registrados hoy en la sucursal. Es solo
  /// informativo para la tarjeta "Gastos" de la Caja: los gastos se llevan en
  /// Caja Chica, no en la sesión de la caja principal.
  Future<double> _fetchPettyCashExpensesToday(String branchId) async {
    final now = DateTime.now();
    final start = DateTime(now.year, now.month, now.day);
    final end = start.add(const Duration(days: 1));
    try {
      final rows = await _client
          .from('petty_cash_movements')
          .select('amount')
          .eq('branch_id', branchId)
          .eq('movement_type', 'expense')
          .gte('occurred_at', start.toUtc().toIso8601String())
          .lt('occurred_at', end.toUtc().toIso8601String());
      return _round2(
        rows.fold<double>(
          0,
          (sum, item) => sum + _toDouble((item as Map)['amount']),
        ),
      );
    } catch (_) {
      // Si la tabla de caja chica no existe aún en este entorno, no romper.
      return 0;
    }
  }

  Future<void> openSession(OpenCashInput input) async {
    final branchId = await _currentBranchId();
    if (branchId == null) {
      throw Exception('No hay sucursal asignada para este usuario.');
    }

    final userId = _client.auth.currentUser?.id;
    if (userId == null) {
      throw Exception('Sesión inválida. Inicia sesión de nuevo.');
    }

    final existing = await _fetchOpenSession(branchId);
    if (existing != null) {
      throw Exception('Ya existe una sesión de caja abierta.');
    }

    final openingAmount = _round2(input.openingAmount);

    await _client.from('cash_sessions').insert({
      'branch_id': branchId,
      'opened_by': userId,
      'status': 'open',
      'opened_at': DateTime.now().toUtc().toIso8601String(),
      'opening_amount': openingAmount,
      'expected_amount': openingAmount,
      'notes': _nullIfEmpty(input.notes),
    });
  }

  /// [cashSessionId]: la caja activa que se está cerrando. Si es null, cierra
  /// la última abierta del usuario (compatibilidad). Esto evita cerrar la
  /// caja equivocada cuando hay varias abiertas a la vez.
  Future<void> closeSession(CloseCashInput input, {String? cashSessionId}) async {
    final branchId = await _currentBranchId();
    if (branchId == null) {
      throw Exception('No hay sucursal asignada para este usuario.');
    }

    final userId = _client.auth.currentUser?.id;
    if (userId == null) {
      throw Exception('Sesión inválida. Inicia sesión de nuevo.');
    }

    final openSession =
        await _fetchActiveOrLatestOpenSession(branchId, cashSessionId);
    if (openSession == null) {
      throw Exception('No hay una sesión de caja abierta.');
    }

    // El cierre reescribe `expected_amount` con el cálculo completo de Dart.
    // El trigger `apply_cash_register_movement` solo mantiene apertura +
    // movimientos manuales (no ve ventas, gastos ni devoluciones), así que ese
    // valor parcial se reemplaza a propósito. Desde este arreglo el término de
    // movimientos de las dos fórmulas coincide.
    final metrics = await _fetchSessionMetrics(openSession.id, branchId);
    final expected = metrics.expectedCashFromOpening(openSession.openingAmount);
    final closingAmount = _round2(input.closingAmount);
    final difference = _round2(closingAmount - expected);

    await _client
        .from('cash_sessions')
        .update({
          'status': 'closed',
          'closed_by': userId,
          'closed_at': DateTime.now().toUtc().toIso8601String(),
          'expected_amount': expected,
          'closing_amount': closingAmount,
          'difference_amount': difference,
          // Desglose por denominación: sin esto el comprobante que firma el
          // cajero solo se puede imprimir en el momento del cierre.
          'closing_breakdown': input.denominations.isEmpty
              ? null
              : {
                  for (final entry in input.denominations.entries)
                    entry.key.toString(): entry.value,
                },
          'notes': _nullIfEmpty(input.notes) ?? openSession.notes,
        })
        .eq('id', openSession.id)
        .eq('branch_id', branchId);
  }

  /// Sesión que opera la pantalla de Caja: la caja ACTIVA del POS si sigue
  /// abierta; si no, la que abrió el usuario o la abierta en una de sus cajas
  /// ([findOpenCashSessionRow]).
  Future<CashSessionEntity?> _fetchActiveOrLatestOpenSession(
    String branchId,
    String? activeSessionId,
  ) async {
    final row = await findOpenCashSessionRow(
      _client,
      branchId: branchId,
      activeSessionId: activeSessionId,
      columns: _sessionColumns,
    );
    return row == null ? null : CashSessionEntity.fromMap(row);
  }

  Future<CashSessionEntity?> _fetchOpenSession(String branchId) =>
      _fetchActiveOrLatestOpenSession(branchId, null);

  /// Sesiones para el panel "Sesiones recientes".
  ///
  /// [cashRegisterId] recorta a una sola caja (null = todas). [allCashiers]
  /// levanta el filtro por usuario: sin él un admin que nunca abrió caja veía
  /// el panel vacío aunque sus cajeros tuvieran cierres.
  Future<List<CashSessionEntity>> _fetchRecentSessions(
    String branchId, {
    String? cashRegisterId,
    bool allCashiers = false,
  }) async {
    final userId = _client.auth.currentUser?.id;
    if (userId == null) return const [];
    var query = _client
        .from('cash_sessions')
        .select(_sessionColumns)
        .eq('branch_id', branchId);
    if (!allCashiers) {
      // Caja compartida: el historial es el de SUS cajas, abra quien abra.
      // Antes filtraba por `opened_by` y a cada cajero le salía el cierre de
      // la sesión que abrió aunque la hubiera trabajado y cerrado el
      // compañero (y no le salía la que él cerró). Lo abierto o cerrado por
      // él se sigue incluyendo por las sesiones viejas sin caja.
      final registerIds = await myCashRegisterIds(_client);
      query = query.or(
        [
          'opened_by.eq.$userId',
          'closed_by.eq.$userId',
          if (registerIds.isNotEmpty)
            'cash_register_id.in.(${registerIds.join(',')})',
        ].join(','),
      );
    }
    if (cashRegisterId != null) {
      query = query.eq('cash_register_id', cashRegisterId);
    }
    final rows = await query
        .order('opened_at', ascending: false)
        .limit(allCashiers ? 50 : 15);

    return rows
        .map(
          (item) =>
              CashSessionEntity.fromMap(Map<String, dynamic>.from(item as Map)),
        )
        .toList(growable: false);
  }

  /// Todo lo que muestra o imprime el detalle de un cierre: métricas,
  /// movimientos manuales y el nombre de quien abrió, cerró y vendió.
  Future<CashClosureReport> fetchClosureReport(
    CashSessionEntity session,
  ) async {
    final movements = await fetchMovementsForSession(session.id);
    final metrics = await fetchSessionMetrics(session.id);
    final staffNames = await fetchStaffNames(_client, [
      session.openedBy,
      session.closedBy,
      for (final c in metrics.byCashier) c.userId,
    ]);
    final registerNames = await _fetchRegisterNames([session.cashRegisterId]);
    return CashClosureReport(
      metrics: metrics,
      movements: movements,
      staffNames: staffNames,
      registerName: registerNames[session.cashRegisterId],
    );
  }

  /// Métricas (cobros, gastos, breakdown efectivo) para una sesión específica.
  /// Útil para mostrar el detalle de cualquier sesión, abierta o cerrada.
  Future<CashSessionMetrics> fetchSessionMetrics(String cashSessionId) async {
    final branchId = await _currentBranchId();
    if (branchId == null) {
      return CashSessionMetrics(
        totalPayments: 0,
        cashPayments: 0,
        totalExpenses: 0,
        cashExpenses: 0,
      );
    }
    return _fetchSessionMetrics(cashSessionId, branchId);
  }

  Future<CashSessionMetrics> _fetchSessionMetrics(
    String cashSessionId,
    String branchId,
  ) async {
    final payments = await _client
        .from('payments')
        // `sale_id` se necesita para saber cuánto de cada venta se cobró por
        // un método distinto al efectivo (ver "Efectivo sacado de caja").
        .select('sale_id, amount, payment_method, created_by')
        .eq('branch_id', branchId)
        .eq('cash_session_id', cashSessionId);

    final expenses = await _client
        .from('expenses')
        .select('amount, payment_method')
        .eq('branch_id', branchId)
        .eq('cash_session_id', cashSessionId);

    final totalPayments = _round2(
      payments.fold<double>(
        0,
        (sum, item) => sum + _toDouble((item as Map)['amount']),
      ),
    );

    double sumByMethod(bool Function(String m) test) => _round2(
          payments.fold<double>(0, (sum, item) {
            final row = item as Map;
            final method = (row['payment_method'] ?? '').toString();
            if (!test(method)) return sum;
            return sum + _toDouble(row['amount']);
          }),
        );

    final cashPayments = sumByMethod((m) => m == 'cash');
    final cardPayments = sumByMethod((m) => m == 'card');
    final transferPayments = sumByMethod((m) => m == 'transfer');
    // "Otro" = todo lo que no es efectivo/tarjeta/transferencia/crédito.
    // El crédito NO se suma aquí: se reporta aparte como `creditGenerated`.
    // La nota de crédito tampoco: no es dinero cobrado en el turno.
    final creditNotePayments = sumByMethod((m) => m == 'credit_note');
    final otherPayments = sumByMethod((m) =>
        m != 'cash' &&
        m != 'card' &&
        m != 'transfer' &&
        m != 'credit' &&
        m != 'credit_note');

    // Total vendido, cambio entregado (sobrepagos) y crédito generado por las
    // ventas de la sesión.
    final salesRows = await _client
        .from('sales')
        .select(
          'id, sale_number, total_amount, change_amount, balance_due, '
          'created_by, created_at',
        )
        .eq('branch_id', branchId)
        .eq('cash_session_id', cashSessionId)
        .neq('status', 'voided')
        .order('created_at');
    final salesTotal = _round2(salesRows.fold<double>(
        0, (sum, item) => sum + _toDouble((item as Map)['total_amount'])));
    final changeGiven = _round2(salesRows.fold<double>(
        0, (sum, item) => sum + _toDouble((item as Map)['change_amount'])));

    // Crédito generado en el turno = total de las ventas de esta sesión MENOS
    // lo que se cobró de esas mismas ventas DENTRO de esta sesión.
    //
    // A propósito NO se usa `sales.balance_due` (ni `status`): los dos siguen
    // mutando cuando el cliente abona días después en otra caja, así que
    // reimprimir un cierre YA CERRADO mostraba un crédito distinto al del día
    // y el documento dejaba de explicar de dónde salió la venta. Los pagos sí
    // quedan clavados a su `cash_session_id`, de modo que este número no
    // cambia nunca después del cierre.
    final collectedInSessionBySale = <String, double>{};
    for (final item in payments) {
      final row = item as Map;
      // Un pago con método 'credit' no es cobro: es la venta cargada a la
      // cuenta del cliente (mismo criterio que `otherPayments`).
      if ((row['payment_method'] ?? '').toString() == 'credit') continue;
      final saleId = (row['sale_id'] ?? '').toString();
      if (saleId.isEmpty) continue;
      collectedInSessionBySale[saleId] =
          (collectedInSessionBySale[saleId] ?? 0) + _toDouble(row['amount']);
    }
    var creditAccum = 0.0;
    for (final item in salesRows) {
      final row = item as Map;
      final total = _toDouble(row['total_amount']);
      final collected =
          collectedInSessionBySale[(row['id'] ?? '').toString()] ?? 0;
      // El cobro se topa al total de la venta: en un sobrepago el pago
      // registrado incluye el efectivo que se devolvió como cambio, y sin tope
      // ese exceso taparía el crédito de otra venta del turno.
      final pending = total - (collected > total ? total : collected);
      if (pending > 0) creditAccum += pending;
    }
    final creditGenerated = _round2(creditAccum);

    // Efectivo REALMENTE sacado de la gaveta por cambio. Solo sale efectivo
    // cuando el exceso lo pagó el cliente por tarjeta o transferencia; si pagó
    // de más en efectivo, ese efectivo ya entró en la gaveta y el neto es 0.
    // Por venta: clamp(pagos no-efectivo − total de la venta, 0, cambio).
    // Los pagos considerados son SOLO los de esta sesión de caja y los que
    // apuntan a esa venta, así que un abono posterior desde Cobros (que cae en
    // la sesión abierta en ese momento) no infla el cálculo. Además se ignoran
    // las ventas con saldo pendiente: una venta a crédito no devuelve cambio.
    final nonCashBySale = <String, double>{};
    for (final item in payments) {
      final row = item as Map;
      if ((row['payment_method'] ?? '').toString() == 'cash') continue;
      final saleId = (row['sale_id'] ?? '').toString();
      if (saleId.isEmpty) continue;
      nonCashBySale[saleId] =
          (nonCashBySale[saleId] ?? 0) + _toDouble(row['amount']);
    }
    final withdrawnBySale = <String, double>{};
    for (final item in salesRows) {
      final row = item as Map;
      final saleId = (row['id'] ?? '').toString();
      withdrawnBySale[saleId] = changeWithdrawnFromDrawer(
        total: _toDouble(row['total_amount']),
        change: _toDouble(row['change_amount']),
        nonCashPaid: nonCashBySale[saleId] ?? 0,
        balanceDue: _toDouble(row['balance_due']),
      );
    }
    final cashWithdrawnForChange = _round2(
      withdrawnBySale.values.fold<double>(0, (sum, v) => sum + v),
    );

    // Devoluciones de la sesión. Se cuentan UNA sola vez, por la tabla
    // `returns`: la migración 69 a propósito no inserta un movimiento de caja
    // por la devolución, así que no hay que leerlas también de
    // `cash_register_movements` o se restarían dos veces del esperado.
    //
    // Va en try/catch (igual que caja chica): si en algún entorno falta la
    // tabla o la columna `cash_session_id`/`refund_method`, el error de
    // PostgREST no puede tumbar la pantalla de Caja ni, peor, impedir CERRAR
    // el turno (`closeSession` también pasa por aquí).
    final cashRefunds = await _fetchCashRefunds(cashSessionId, branchId);

    // Movimientos manuales de efectivo de la sesión ("Agregar efectivo" y
    // "Sangría" de la pantalla de Caja). Son plata que entra o sale de la
    // gaveta sin pasar por una venta, así que tienen que entrar al esperado.
    //
    // POR QUÉ NO SE CUENTAN DOS VECES (revisado camino por camino con un grep
    // de inserts sobre lib/ y supabase/):
    //   · El ÚNICO punto de la app que inserta en `cash_register_movements` es
    //     `addMovement` de este mismo repositorio (los dos botones de Caja).
    //     Ningún RPC del backend inserta ahí.
    //   · Devoluciones → ya se cuentan por la tabla `returns` (`cashRefunds`).
    //     La migración 20260814_69 documenta a propósito que NO inserta un
    //     movimiento de caja por la devolución, justamente para no descontarla
    //     dos veces.
    //   · Gastos → ya se cuentan por la tabla `expenses` (`cashExpenses`). El
    //     módulo de Gastos solo escribe en `expenses`, y la caja chica vive en
    //     sus propias tablas `petty_cash_*`.
    // Aun así se descartan explícitamente las filas con
    // `reference_type` = 'return' | 'expense': si mañana alguien agrega un
    // flujo (o corre un script) que sí inserte el movimiento, el esperado no
    // debe restar el mismo billete dos veces.
    //
    // También va en try/catch, por lo mismo que las devoluciones: un dato
    // accesorio que no se pueda leer nunca debe dejar al cajero sin cerrar.
    final movements = await _fetchMovementTotals(cashSessionId, branchId);
    final cashDeposits = movements.deposits;
    final cashWithdrawals = movements.withdrawals;
    final cashAdjustments = movements.adjustments;

    final totalExpenses = _round2(
      expenses.fold<double>(
        0,
        (sum, item) => sum + _toDouble((item as Map)['amount']),
      ),
    );

    final cashExpenses = _round2(
      expenses.fold<double>(0, (sum, item) {
        final row = item as Map;
        final method = (row['payment_method'] ?? '').toString();
        if (method != 'cash') return sum;
        return sum + _toDouble(row['amount']);
      }),
    );

    return CashSessionMetrics(
      totalPayments: totalPayments,
      cashPayments: cashPayments,
      cardPayments: cardPayments,
      transferPayments: transferPayments,
      otherPayments: otherPayments,
      creditNotePayments: creditNotePayments,
      salesTotal: salesTotal,
      changeGiven: changeGiven,
      cashWithdrawnForChange: cashWithdrawnForChange,
      cashRefunds: cashRefunds,
      creditGenerated: creditGenerated,
      totalExpenses: totalExpenses,
      cashExpenses: cashExpenses,
      cashDeposits: cashDeposits,
      cashWithdrawals: cashWithdrawals,
      cashAdjustments: cashAdjustments,
      byCashier: cashierTotalsFor(
        sales: salesRows,
        payments: payments,
        withdrawnBySale: withdrawnBySale,
      ),
      sales: sessionSalesFor(sales: salesRows, payments: payments),
    );
  }

  /// Devoluciones reembolsadas en efectivo contra la sesión. Devuelve 0 si la
  /// consulta falla (tabla o columna ausente en algún entorno): es un dato
  /// accesorio y no puede tumbar la pantalla de Caja ni bloquear el cierre.
  Future<double> _fetchCashRefunds(
    String cashSessionId,
    String branchId,
  ) async {
    // Solo sale de la gaveta `cash_refund_amount`: si la venta original tenía
    // deuda, lo devuelto primero la rebaja y el resto es lo que se entrega.
    // Antes se restaba el total y el esperado quedaba corto.
    double sumCash(List<dynamic> rows) => _round2(rows.fold<double>(0, (sum, item) {
          final row = item as Map;
          if ((row['refund_method'] ?? '').toString() != 'cash') return sum;
          return sum + _toDouble(row['cash_refund_amount'] ?? row['total_amount']);
        }));
    try {
      final rows = await _client
          .from('returns')
          .select('total_amount, cash_refund_amount, refund_method')
          .eq('branch_id', branchId)
          .eq('cash_session_id', cashSessionId);
      return sumCash(rows);
    } catch (_) {
      // Base sin la columna `cash_refund_amount`: el criterio de antes.
      try {
        final rows = await _client
            .from('returns')
            .select('total_amount, refund_method')
            .eq('branch_id', branchId)
            .eq('cash_session_id', cashSessionId);
        return sumCash(rows);
      } catch (_) {
        return 0;
      }
    }
  }

  /// Totales de movimientos manuales de la sesión (depósitos, sangrías y
  /// ajustes). Devuelve ceros si la consulta falla, por la misma razón que
  /// `_fetchCashRefunds`.
  Future<({double deposits, double withdrawals, double adjustments})>
      _fetchMovementTotals(String cashSessionId, String branchId) async {
    try {
      final rows = await _client
          .from('cash_register_movements')
          .select('movement_type, amount, reference_type')
          .eq('branch_id', branchId)
          .eq('cash_session_id', cashSessionId);

      var depositsAccum = 0.0;
      var withdrawalsAccum = 0.0;
      var adjustmentsAccum = 0.0;
      for (final item in rows) {
        final row = item as Map;
        final reference = (row['reference_type'] ?? '').toString();
        if (reference == 'return' || reference == 'expense') continue;
        final amount = _toDouble(row['amount']);
        final type = (row['movement_type'] ?? '').toString();
        if (type == 'deposit' || type == 'opening_top_up') {
          // 'opening_top_up' es reposición del fondo de apertura: entra igual
          // que un depósito (el trigger SQL lo suma con el mismo signo).
          depositsAccum += amount;
        } else if (type == 'withdrawal') {
          withdrawalsAccum += amount;
        } else if (type == 'adjustment') {
          adjustmentsAccum += amount;
        }
      }
      return (
        deposits: _round2(depositsAccum),
        withdrawals: _round2(withdrawalsAccum),
        adjustments: _round2(adjustmentsAccum),
      );
    } catch (_) {
      return (deposits: 0.0, withdrawals: 0.0, adjustments: 0.0);
    }
  }

  /// Registra un movimiento manual de efectivo en la sesión activa.
  /// El trigger SQL ajusta `cash_sessions.expected_amount` automáticamente.
  /// [cashSessionId]: la caja activa sobre la que se registra el movimiento.
  /// Si es null, usa la última abierta del usuario (compatibilidad). Pasar la
  /// caja activa evita que un depósito/sangría caiga en otra caja del mismo
  /// usuario cuando tiene varias abiertas.
  Future<void> addMovement(
    CashMovementInput input, {
    String? cashSessionId,
  }) async {
    final branchId = await _currentBranchId();
    if (branchId == null) {
      throw Exception('No hay sucursal asignada para este usuario.');
    }
    final userId = _client.auth.currentUser?.id;
    if (userId == null) {
      throw Exception('Sesión inválida. Inicia sesión de nuevo.');
    }
    final openSession =
        await _fetchActiveOrLatestOpenSession(branchId, cashSessionId);
    if (openSession == null) {
      throw Exception(
        'No hay una sesión de caja abierta. Abre la caja primero.',
      );
    }
    if (input.amount <= 0) {
      throw Exception('El monto debe ser mayor que cero.');
    }

    await _client.from('cash_register_movements').insert({
      'branch_id': branchId,
      'cash_session_id': openSession.id,
      'movement_type': input.movementType,
      'amount': _round2(input.amount),
      'reason': _nullIfEmpty(input.reason),
      'notes': _nullIfEmpty(input.notes),
      'performed_by': userId,
    });
  }

  Future<List<CashMovementEntity>> fetchMovementsForSession(
    String cashSessionId,
  ) async {
    final branchId = await _currentBranchId();
    if (branchId == null) return const [];

    final rows = await _client
        .from('cash_register_movements')
        .select(
          'id, movement_type, amount, reason, notes, occurred_at, performed_by',
        )
        .eq('branch_id', branchId)
        .eq('cash_session_id', cashSessionId)
        .order('occurred_at', ascending: false);

    return rows
        .map((item) => CashMovementEntity.fromMap(
              Map<String, dynamic>.from(item as Map),
            ))
        .toList(growable: false);
  }

  /// Sella un cierre Z fiscal (inmutable) para una sesión de caja cerrada.
  /// Llama al RPC `seal_fiscal_z_closure` que valida que la sesión esté
  /// cerrada y que no exista ya un cierre Z primario para ella.
  /// Devuelve el UUID del cierre Z creado.
  Future<String> sealFiscalZClosure(String cashSessionId) async {
    final branchId = await _currentBranchId();
    if (branchId == null) {
      throw Exception('No hay sucursal asignada.');
    }
    final result = await _client.rpc(
      'seal_fiscal_z_closure',
      params: {
        'p_branch_id': branchId,
        'p_cash_session_id': cashSessionId,
      },
    );
    if (result == null) {
      throw Exception('No se pudo sellar el cierre Z.');
    }
    return result.toString();
  }

  Future<String?> currentOpenSessionId() async {
    final branchId = await _currentBranchId();
    if (branchId == null) return null;

    final openSession = await _fetchOpenSession(branchId);
    return openSession?.id;
  }

  Future<String?> _currentBranchId() async {
    final result = await _client.rpc('current_branch_id');
    if (result == null) return null;
    final value = result.toString();
    return value.isEmpty ? null : value;
  }

  // ── cash_registers (catálogo de cajas configurables por sucursal) ─────

  /// Trae todas las cajas activas de la sucursal con sus usuarios asignados.
  /// Una sesión por id (la recién cerrada, para mandarla por correo).
  Future<CashSessionEntity?> fetchSession(String cashSessionId) async {
    final row = await _client
        .from('cash_sessions')
        .select(_sessionColumns)
        .eq('id', cashSessionId)
        .maybeSingle();
    return row == null ? null : CashSessionEntity.fromMap(row);
  }

  /// Manda el PDF del cierre a los correos de Configuración con la función
  /// `send-cash-closure` (migración 116). Los destinatarios los pone el
  /// servidor, no la app. Devuelve a quién se mandó.
  Future<List<String>> emailClosure({
    required String cashSessionId,
    required Uint8List pdf,
  }) async {
    try {
      final response = await _client.functions.invoke(
        'send-cash-closure',
        body: {
          'cash_session_id': cashSessionId,
          'pdf_base64': base64Encode(pdf),
        },
      );
      final sentTo = (response.data as Map?)?['sent_to'];
      return sentTo is List
          ? sentTo.map((e) => e.toString()).toList(growable: false)
          : const [];
    } on FunctionException catch (error) {
      final details = error.details;
      final message = details is Map ? details['error']?.toString() : null;
      throw Exception(message ?? 'No se pudo enviar el cierre por correo.');
    }
  }

  Future<List<CashRegisterEntity>> fetchCashRegisters() async {
    final branchId = await _currentBranchId();
    if (branchId == null) return const [];

    final registerRows = await _client
        .from('cash_registers')
        .select('id, name, is_active')
        .eq('branch_id', branchId)
        .eq('is_active', true)
        .order('name');

    if (registerRows.isEmpty) return const [];

    final registerIds = [
      for (final r in registerRows) ((r as Map)['id'] ?? '').toString(),
    ];

    final assignRows = await _client
        .from('cash_register_users')
        .select('cash_register_id, user_id, is_active')
        .inFilter('cash_register_id', registerIds)
        .eq('is_active', true);

    final byRegister = <String, List<String>>{
      for (final id in registerIds) id: <String>[],
    };
    for (final raw in assignRows) {
      final row = Map<String, dynamic>.from(raw as Map);
      final crId = (row['cash_register_id'] ?? '').toString();
      final uid = (row['user_id'] ?? '').toString();
      if (crId.isEmpty || uid.isEmpty) continue;
      byRegister[crId]?.add(uid);
    }

    return [
      for (final raw in registerRows)
        CashRegisterEntity.fromMap(
          Map<String, dynamic>.from(raw as Map),
          byRegister[((raw)['id'] ?? '').toString()] ?? const [],
        ),
    ];
  }

  /// Trae solo las cajas a las que el usuario actual está asignado y que
  /// están activas. Útil para el picker de "abrir caja".
  Future<List<CashRegisterEntity>> fetchMyCashRegisters() async {
    final userId = _client.auth.currentUser?.id;
    if (userId == null) return const [];
    final all = await fetchCashRegisters();
    return all
        .where((cr) => cr.assignedUserIds.contains(userId))
        .toList(growable: false);
  }

  /// Trae las sesiones de caja ABIERTAS a las que el usuario actual tiene
  /// acceso (cajas a las que está asignado vía cash_register_users), sin
  /// importar quién las abrió, más cualquier sesión propia (incluidas las
  /// legacy sin caja). Así, si el admin ya abrió una caja, el cajero la ve
  /// abierta y entra a ELLA en vez de abrir otra encima (2 cuadres).
  /// Une con cash_registers para obtener el nombre de cada caja.
  Future<List<MyOpenCashSession>> fetchMyOpenSessions() async {
    final branchId = await _currentBranchId();
    final userId = _client.auth.currentUser?.id;
    if (branchId == null || userId == null) return const [];

    // Cajas a las que el usuario está asignado.
    final myRegisters = await fetchMyCashRegisters();
    final myRegisterIds = myRegisters.map((cr) => cr.id).toList();

    final query = _client
        .from('cash_sessions')
        .select('id, cash_register_id, opened_at, opening_amount')
        .eq('branch_id', branchId)
        .eq('status', 'open');

    final filtered = myRegisterIds.isEmpty
        // Sin cajas asignadas → solo sus propias sesiones (modo legacy).
        ? query.eq('opened_by', userId)
        // Sesiones de mis cajas (de quien sea) + mis propias sesiones.
        : query.or(
            'cash_register_id.in.(${myRegisterIds.join(',')}),'
            'opened_by.eq.$userId',
          );

    final sessionRows = await filtered.order('opened_at', ascending: false);

    if (sessionRows.isEmpty) return const [];

    final registerNames = await _fetchRegisterNames([
      for (final r in sessionRows) (r as Map)['cash_register_id']?.toString(),
    ]);

    return sessionRows
        .map((raw) {
          final row = Map<String, dynamic>.from(raw as Map);
          final registerId = (row['cash_register_id'] ?? '').toString();
          row['register_name'] = registerNames[registerId] ?? 'Caja sin asignar';
          return MyOpenCashSession.fromMap(row);
        })
        .toList(growable: false);
  }

  /// Crea una caja nueva sin usuarios asignados todavía.
  Future<CashRegisterEntity> createCashRegister(String name) async {
    final branchId = await _currentBranchId();
    if (branchId == null) {
      throw Exception('No hay sucursal asignada.');
    }
    final trimmed = name.trim();
    if (trimmed.isEmpty) {
      throw Exception('El nombre de la caja es requerido.');
    }
    final row = await _client
        .from('cash_registers')
        .insert({
          'branch_id': branchId,
          'name': trimmed,
          'is_active': true,
        })
        .select('id, name, is_active')
        .single();
    return CashRegisterEntity.fromMap(Map<String, dynamic>.from(row), const []);
  }

  Future<void> renameCashRegister({
    required String cashRegisterId,
    required String newName,
  }) async {
    final trimmed = newName.trim();
    if (trimmed.isEmpty) {
      throw Exception('El nombre de la caja es requerido.');
    }
    await _client
        .from('cash_registers')
        .update({'name': trimmed})
        .eq('id', cashRegisterId);
  }

  /// Soft-delete: la marca inactiva (queda fuera del picker, pero las
  /// sesiones históricas siguen apuntando a ella).
  Future<void> deactivateCashRegister(String cashRegisterId) async {
    await _client
        .from('cash_registers')
        .update({'is_active': false})
        .eq('id', cashRegisterId);
  }

  /// Reemplaza la lista de usuarios con permiso de usar una caja: agrega
  /// los que faltan y BORRA los que sobran ([cashRegisterUsersDiff]).
  ///
  /// Antes los quitaba con `update is_active = false`, pero la tabla no tiene
  /// política de UPDATE: la base ignoraba el cambio sin dar error y quitar el
  /// permiso nunca funcionó (paso 7 del lote del 11 dic; en prod las 169
  /// filas seguían activas). La de DELETE sí existe para admin y supervisor.
  /// Las sesiones apuntan a la caja, no a esta fila: borrarla no pierde
  /// historial.
  Future<void> setCashRegisterUsers({
    required String cashRegisterId,
    required List<String> userIds,
  }) async {
    final existingRows = await _client
        .from('cash_register_users')
        .select('user_id, is_active')
        .eq('cash_register_id', cashRegisterId);
    final diff = cashRegisterUsersDiff(
      existing: {
        for (final r in existingRows)
          ((r as Map)['user_id'] ?? '').toString(): r['is_active'] == true,
      },
      wanted: userIds,
    );

    if (diff.toDelete.isNotEmpty) {
      final deleted = await _client
          .from('cash_register_users')
          .delete()
          .eq('cash_register_id', cashRegisterId)
          .inFilter('user_id', diff.toDelete.toList())
          .select('user_id');
      // Sin permiso la base no borra ni avisa: se comprueba aquí.
      if (deleted.length < diff.toDelete.length) {
        throw Exception('No tienes permiso para quitar usuarios de esta caja.');
      }
    }
    if (diff.toInsert.isNotEmpty) {
      await _client.from('cash_register_users').insert([
        for (final uid in diff.toInsert)
          {'cash_register_id': cashRegisterId, 'user_id': uid, 'is_active': true},
      ]);
    }
  }

  /// Abre una sesión sobre una caja específica vía RPC con validación de
  /// permiso. Reemplaza al INSERT directo cuando la sucursal tiene cajas
  /// configuradas. Devuelve el UUID de la cash_session creada.
  Future<String> openSessionForRegister(OpenCashInput input) async {
    if (input.cashRegisterId == null || input.cashRegisterId!.isEmpty) {
      throw Exception('Tienes que elegir una caja.');
    }
    final result = await _client.rpc(
      'open_cash_session_for_register',
      params: {
        'p_cash_register_id': input.cashRegisterId,
        'p_opening_amount': _round2(input.openingAmount),
        'p_notes': _nullIfEmpty(input.notes),
      },
    );
    if (result == null) {
      throw Exception('No se pudo abrir la sesión.');
    }
    return result.toString();
  }
}

String? _nullIfEmpty(String? value) {
  if (value == null) return null;
  final trimmed = value.trim();
  return trimmed.isEmpty ? null : trimmed;
}

double _toDouble(dynamic value) {
  if (value == null) return 0;
  if (value is double) return value;
  if (value is int) return value.toDouble();
  return double.tryParse(value.toString()) ?? 0;
}

/// `closing_breakdown` llega como {"2000": 45, ...}: claves string en JSON.
Map<int, int> _parseBreakdown(dynamic raw) {
  if (raw is! Map) return const <int, int>{};
  final result = <int, int>{};
  raw.forEach((key, value) {
    final denom = int.tryParse(key.toString());
    final qty = value is int ? value : int.tryParse(value.toString());
    if (denom != null && qty != null && qty > 0) result[denom] = qty;
  });
  return result;
}

double _round2(double value) => (value * 100).roundToDouble() / 100;

/// Reparte una sesión por usuario ([CashierSessionTotals]).
///
/// [sales]: filas de `sales` sin anular (`id, total_amount, change_amount,
/// created_by`). [payments]: filas de `payments` de la sesión
/// (`amount, payment_method, created_by`). [withdrawnBySale]: efectivo que
/// salió de la gaveta por la devuelta de cada venta
/// ([changeWithdrawnFromDrawer]).
///
/// Por usuario: efectivo cobrado − (devuelta de sus ventas − lo que de esa
/// devuelta salió de la gaveta). Sumado da [CashSessionMetrics.cashIncome].
List<CashierSessionTotals> cashierTotalsFor({
  required List<dynamic> sales,
  required List<dynamic> payments,
  required Map<String, double> withdrawnBySale,
}) {
  final byUser = <String, _CashierAccum>{};
  _CashierAccum of(Map row) => byUser.putIfAbsent(
    (row['created_by'] ?? '').toString(),
    _CashierAccum.new,
  );
  for (final item in sales) {
    final row = item as Map;
    final withdrawn = withdrawnBySale[(row['id'] ?? '').toString()] ?? 0;
    of(row)
      ..salesCount += 1
      ..salesTotal += _toDouble(row['total_amount'])
      ..cashIncome -= _toDouble(row['change_amount']) - withdrawn;
  }
  for (final item in payments) {
    final row = item as Map;
    if ((row['payment_method'] ?? '').toString() != 'cash') continue;
    of(row).cashIncome += _toDouble(row['amount']);
  }
  return [
    for (final entry in byUser.entries)
      CashierSessionTotals(
        userId: entry.key,
        salesCount: entry.value.salesCount,
        salesTotal: _round2(entry.value.salesTotal),
        cashIncome: _round2(entry.value.cashIncome),
      ),
  ]..sort((a, b) => b.salesTotal.compareTo(a.salesTotal));
}

/// Qué filas de `cash_register_users` borrar e insertar para que la caja
/// quede con [wanted]. [existing]: user_id → is_active.
///
/// Las inactivas (de antes) se borran aunque se quieran: sin política de
/// UPDATE no se pueden reactivar, así que se vuelven a insertar.
({Set<String> toDelete, Set<String> toInsert}) cashRegisterUsersDiff({
  required Map<String, bool> existing,
  required Iterable<String> wanted,
}) {
  final want = wanted.where((id) => id.isNotEmpty).toSet();
  final active = {
    for (final e in existing.entries)
      if (e.value && e.key.isNotEmpty) e.key,
  };
  final keep = active.intersection(want);
  return (
    toDelete: existing.keys.where((id) => id.isNotEmpty).toSet().difference(keep),
    toInsert: want.difference(keep),
  );
}

class _CashierAccum {
  int salesCount = 0;
  double salesTotal = 0;
  double cashIncome = 0;
}

/// "Detalle de ventas" del cierre ([CashSessionSale]), en el orden de
/// [sales].
///
/// [sales]: filas de `sales` sin anular (`id, sale_number, total_amount,
/// created_at`).
/// [payments]: filas de `payments` de la sesión (`sale_id, amount,
/// payment_method`). Lo que no se cobró en la sesión sale como Crédito, con
/// el mismo criterio que [CashSessionMetrics.creditGenerated].
List<CashSessionSale> sessionSalesFor({
  required List<dynamic> sales,
  required List<dynamic> payments,
}) {
  final orderBySale = <String, List<String>>{};
  final paidBySale = <String, Map<String, double>>{};
  for (final item in payments) {
    final row = item as Map;
    final saleId = (row['sale_id'] ?? '').toString();
    if (saleId.isEmpty) continue;
    final method = (row['payment_method'] ?? '').toString();
    final order = orderBySale.putIfAbsent(saleId, () => []);
    if (!order.contains(method)) order.add(method);
    if (method != 'credit') {
      final paid = paidBySale.putIfAbsent(saleId, () => {});
      paid[method] = (paid[method] ?? 0) + _toDouble(row['amount']);
    }
  }
  final result = <CashSessionSale>[];
  for (final item in sales) {
    final row = item as Map;
    final saleId = (row['id'] ?? '').toString();
    final total = _toDouble(row['total_amount']);
    final paid = {...?paidBySale[saleId]};
    final collected = paid.values.fold<double>(0, (s, v) => s + v);

    // En un sobrepago el pago registrado incluye el vuelto: se descuenta
    // primero del efectivo (el vuelto se da en efectivo) y, si no alcanza,
    // de los demás métodos. Así cada venta suma su total.
    var excess = collected - total;
    for (final method in ['cash', ...paid.keys.where((m) => m != 'cash')]) {
      if (excess <= 0.005) break;
      final amount = paid[method];
      if (amount == null) continue;
      final cut = amount < excess ? amount : excess;
      paid[method] = amount - cut;
      excess -= cut;
    }
    final pending = total - (collected > total ? total : collected);

    final order = [...?orderBySale[saleId]];
    if (pending > 0.005 && !order.contains('credit')) order.add('credit');
    final amounts = <String, double>{};
    for (final method in order) {
      final amount = method == 'credit' ? pending : (paid[method] ?? 0);
      if (amount > 0.005) amounts[method] = _round2(amount);
    }
    result.add(
      CashSessionSale(
        saleNumber: (row['sale_number'] ?? '').toString(),
        soldAt: DateTime.tryParse((row['created_at'] ?? '').toString()),
        amounts: amounts,
        total: _round2(total),
      ),
    );
  }
  return result;
}

/// "Resumen por método de pago" del detalle de ventas: cuánto entró por
/// cada método sumando las ventas del turno (Efectivo, Tarjeta,
/// Transferencia… y al final Crédito). Suma lo mismo que las ventas.
Map<String, double> salesTotalsByMethod(Iterable<CashSessionSale> sales) {
  const order = ['cash', 'card', 'transfer', 'mobile', 'other', 'credit_note'];
  final totals = <String, double>{};
  for (final sale in sales) {
    for (final entry in sale.amounts.entries) {
      totals[entry.key] = (totals[entry.key] ?? 0) + entry.value;
    }
  }
  // Métodos desconocidos antes de Crédito, que siempre va al final.
  int rank(String m) {
    if (m == 'credit') return order.length + 1;
    final i = order.indexOf(m);
    return i < 0 ? order.length : i;
  }

  final methods = totals.keys.toList()
    ..sort((a, b) => rank(a).compareTo(rank(b)));
  return {for (final m in methods) m: _round2(totals[m]!)};
}
