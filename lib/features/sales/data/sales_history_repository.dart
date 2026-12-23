import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/supabase/select_in.dart';
import 'sales_repository.dart' show SalePaymentLine;

export 'sales_repository.dart' show SalePaymentLine;

/// Resultado de reescribir la forma de cobro de una venta ([SalesHistoryRepository.setSalePayments]).
class SalePaymentsResult {
  const SalePaymentsResult({
    required this.status,
    required this.paidAmount,
    required this.balanceDue,
  });

  final String status;
  final double paidAmount;
  final double balanceDue;

  /// La venta quedó con saldo: aparece en Cuentas por cobrar.
  bool get isCredit => balanceDue > 0;
}

class SalesHistoryRow {
  SalesHistoryRow({
    required this.id,
    required this.branchId,
    required this.saleNumber,
    required this.saleDate,
    required this.status,
    required this.receiptType,
    required this.totalAmount,
    required this.paidAmount,
    required this.balanceDue,
    required this.itemsCount,
    this.entryKind = 'sale',
    this.ncf,
    this.clientId,
    this.clientName,
    this.cashierName,
    this.cashRegisterName,
    this.profit = 0,
    this.paymentMethod,
    this.notes,
    this.dueDate,
    this.proformaNumber,
  });

  final String id;
  final String branchId;
  final String saleNumber;
  final DateTime saleDate;
  final String status;
  final String receiptType;
  final double totalAmount;
  final double paidAmount;
  final double balanceDue;
  final int itemsCount;

  /// `'sale'` o `'return'` — de qué tabla viene la fila en la vista
  /// `public.sales_history_entries`. Las devoluciones traen los montos ya
  /// negados desde la vista.
  final String entryKind;

  final String? ncf;
  final String? clientId;
  final String? clientName;
  final String? cashierName;
  final String? cashRegisterName;
  final double profit;
  final String? paymentMethod;
  final String? notes;
  final DateTime? dueDate;

  /// Número PRF de la proforma (migración 110). Se queda aunque la proforma
  /// ya se haya convertido en comprobante.
  final String? proformaNumber;

  bool get isReturn => entryKind == 'return';

  /// Proforma todavía sin comprobante fiscal: se puede convertir.
  bool get isProforma => receiptType == 'proforma';

  factory SalesHistoryRow.fromMap(Map<String, dynamic> map) {
    final rawDue = map['due_date']?.toString();
    // `doc_number`/`doc_date` vienen de la vista unificada; `sale_number`/
    // `sale_date` de las consultas directas a `sales` (detalle).
    final number = map['doc_number'] ?? map['sale_number'];
    final date = map['doc_date'] ?? map['sale_date'];
    return SalesHistoryRow(
      id: (map['id'] ?? '').toString(),
      branchId: (map['branch_id'] ?? '').toString(),
      saleNumber: (number ?? '-').toString(),
      saleDate:
          DateTime.tryParse((date ?? '').toString()) ??
          DateTime.fromMillisecondsSinceEpoch(0),
      status: (map['status'] ?? '').toString(),
      receiptType: (map['receipt_type'] ?? '').toString(),
      totalAmount: _d(map['total_amount']),
      paidAmount: _d(map['paid_amount']),
      balanceDue: _d(map['balance_due']),
      itemsCount: _i(map['items_count']),
      entryKind: (map['entry_kind'] ?? 'sale').toString(),
      ncf: _s(map['ncf']),
      clientId: _s(map['client_id']),
      clientName: _s(map['client_name']),
      cashierName: _s(map['cashier_name']),
      cashRegisterName: _s(map['cash_register_name']),
      profit: _d(map['profit']),
      paymentMethod: _s(map['payment_method']),
      notes: _s(map['notes']),
      dueDate: rawDue == null || rawDue.isEmpty
          ? null
          : DateTime.tryParse(rawDue),
      proformaNumber: _s(map['proforma_number']),
    );
  }
}

class SalesHistoryPage {
  SalesHistoryPage({
    required this.rows,
    required this.hasMore,
  });

  final List<SalesHistoryRow> rows;
  final bool hasMore;
}

class SalesHistoryFilter {
  const SalesHistoryFilter({
    this.from,
    this.to,
    this.search = '',
    this.statuses = const <String>[],
    this.cashRegisterId,
    this.proformaOnly = false,
  });

  final DateTime? from;
  final DateTime? to;
  final String search;
  final List<String> statuses;

  /// Solo las facturas proforma que todavía no tienen comprobante.
  final bool proformaOnly;

  /// Caja (cash_register) cuyos documentos se quieren ver. `null` = todas.
  final String? cashRegisterId;

  SalesHistoryFilter copyWith({
    DateTime? from,
    DateTime? to,
    String? search,
    List<String>? statuses,
    String? cashRegisterId,
    bool? proformaOnly,
    bool clearFrom = false,
    bool clearTo = false,
    bool clearCashRegister = false,
  }) {
    return SalesHistoryFilter(
      from: clearFrom ? null : (from ?? this.from),
      to: clearTo ? null : (to ?? this.to),
      search: search ?? this.search,
      statuses: statuses ?? this.statuses,
      cashRegisterId:
          clearCashRegister ? null : (cashRegisterId ?? this.cashRegisterId),
      proformaOnly: proformaOnly ?? this.proformaOnly,
    );
  }
}

/// Consulta de `sales_history_entries` ya resuelta para un filtro: la caja
/// traducida a sus sesiones y la búsqueda a condiciones `or` (exacta) o a
/// texto parcial. Se arma una vez y sirve para todas las páginas (ver
/// `_prepareQuery`).
class _EntriesQuery {
  const _EntriesQuery({
    required this.branchId,
    required this.filter,
    this.sessionIds,
    this.search,
    this.partialText,
  });

  final String branchId;
  final SalesHistoryFilter filter;
  final List<String>? sessionIds;
  final List<String>? search;

  /// Búsqueda parcial (número, NCF o IMEI): va por la función de la
  /// migración 123.
  final String? partialText;

  _EntriesQuery withSearch(List<String> conditions) => _EntriesQuery(
        branchId: branchId,
        filter: filter,
        sessionIds: sessionIds,
        search: conditions,
      );

  _EntriesQuery withPartialText(String text) => _EntriesQuery(
        branchId: branchId,
        filter: filter,
        sessionIds: sessionIds,
        partialText: text,
      );
}

class SalesHistoryRepository {
  SalesHistoryRepository(this._client);

  final SupabaseClient _client;

  /// Tamaño de página estándar para la lista de ventas anteriores.
  static const pageSize = 25;

  /// Tope de documentos del PDF del historial ([fetchAll]).
  static const exportMaxRows = 5000;

  /// Trae una página del historial UNIFICADO (ventas + devoluciones) desde la
  /// vista `public.sales_history_entries`, con filtros y enriquecimiento
  /// (conteo de líneas, cliente, cajero, caja, ganancia, método de cobro).
  ///
  /// Las filas de devolución llegan con los montos ya NEGADOS desde la vista.
  Future<SalesHistoryPage> fetchPage({
    required int pageIndex,
    SalesHistoryFilter filter = const SalesHistoryFilter(),
  }) async {
    final branchId = await _currentBranchId();
    final query =
        branchId == null ? null : await _prepareQuery(branchId, filter);
    if (query == null) {
      return SalesHistoryPage(rows: const [], hasMore: false);
    }

    final from = pageIndex * pageSize;
    // Se pide 1 de más para saber si hay otra página.
    final rows = await _fetchEntries(query, from, from + pageSize);
    final hasMore = rows.length > pageSize;
    final page = hasMore ? rows.sublist(0, pageSize) : rows;
    return SalesHistoryPage(
      rows: await _enrich(query.branchId, page),
      hasMore: hasMore,
    );
  }

  /// TODO el historial del filtro, no solo la página en pantalla: es lo que
  /// lleva el PDF. Se trae de 1000 en 1000 (el tope por petición del
  /// servidor) hasta [maxRows]; `hasMore` avisa si quedaron documentos fuera.
  Future<SalesHistoryPage> fetchAll({
    SalesHistoryFilter filter = const SalesHistoryFilter(),
    int maxRows = exportMaxRows,
  }) async {
    final branchId = await _currentBranchId();
    final query =
        branchId == null ? null : await _prepareQuery(branchId, filter);
    if (query == null) {
      return SalesHistoryPage(rows: const [], hasMore: false);
    }

    const chunk = 1000;
    final rows = <Map<String, dynamic>>[];
    while (true) {
      final from = rows.length;
      // Hasta maxRows + 1: la fila de más dice si el filtro tiene más.
      final to = (from + chunk < maxRows + 1 ? from + chunk : maxRows + 1) - 1;
      final batch = await _fetchEntries(query, from, to);
      rows.addAll(batch);
      if (batch.length < to - from + 1 || rows.length > maxRows) break;
    }
    final hasMore = rows.length > maxRows;
    final kept = hasMore ? rows.sublist(0, maxRows) : rows;
    return SalesHistoryPage(
      rows: await _enrich(query.branchId, kept),
      hasMore: hasMore,
    );
  }

  /// Traduce el filtro a lo que entiende la vista: la caja a sus sesiones y
  /// la búsqueda a condiciones `or`. `null` = el filtro no puede dar nada
  /// (caja que nunca abrió sesión, proforma que no existe).
  Future<_EntriesQuery?> _prepareQuery(
    String branchId,
    SalesHistoryFilter filter,
  ) async {
    // Filtro por caja: los documentos guardan `cash_session_id`, así que se
    // traducen las sesiones de esa caja a ids.
    List<String>? sessionIds;
    final registerId = filter.cashRegisterId;
    if (registerId != null && registerId.isNotEmpty) {
      sessionIds = await _sessionIdsForRegister(
        branchId: branchId,
        cashRegisterId: registerId,
        filter: filter,
      );
      if (sessionIds.isEmpty) return null;
    }
    final base = _EntriesQuery(
      branchId: branchId,
      filter: filter,
      sessionIds: sessionIds,
    );

    // Búsqueda: con la RLS, Postgres no puede usar índices para `ilike` ni
    // para el IMEI (`@>`): esas búsquedas recorren todo el historial y en un
    // negocio grande morían por tiempo (57014). Un número de documento o un
    // NCF completo se busca EXACTO, que sí va por índice; solo si no aparece
    // se busca parcial, por la función de la migración 123.
    final search = filter.search.trim();
    if (search.isEmpty) return base;
    if (_proformaPattern.hasMatch(search)) {
      // PRF-000001 no está en la vista: se busca la venta por su número de
      // proforma y se trae por id.
      final saleId = await _saleIdForProforma(branchId, search);
      return saleId == null ? null : base.withSearch(['id.eq.$saleId']);
    }
    if (_exactDocPattern.hasMatch(search) || _ncfPattern.hasMatch(search)) {
      final upper = search.toUpperCase();
      final exact = base.withSearch(['doc_number.eq.$upper', 'ncf.eq.$upper']);
      if ((await _fetchEntries(exact, 0, 0)).isNotEmpty) return exact;
    }
    return base.withPartialText(search);
  }

  /// Filas [from]..[to] (inclusive) de la vista, de la más nueva a la más
  /// vieja.
  Future<List<Map<String, dynamic>>> _fetchEntries(
    _EntriesQuery q,
    int from,
    int to,
  ) async {
    final filter = q.filter;
    final partialText = q.partialText;
    if (partialText != null) {
      if (_searchRpcAvailable) {
        try {
          return await _fetchEntriesFiltered(q, from, to, search: partialText);
        } on PostgrestException catch (e) {
          // Sin la migración 123 se busca en la vista como antes.
          if (e.code != 'PGRST202' && e.code != '42883') rethrow;
          _searchRpcAvailable = false;
        }
      }
      q = q.withSearch(await _partialSearchConditions(q.branchId, partialText));
    } else if (q.search == null &&
        (filter.statuses.isNotEmpty ||
            filter.proformaOnly ||
            q.sessionIds != null) &&
        _filteredRpcAvailable) {
      try {
        return await _fetchEntriesFiltered(q, from, to);
      } on PostgrestException catch (e) {
        // Sin la migración 121 se lee la vista como antes.
        if (e.code != 'PGRST202' && e.code != '42883') rethrow;
        _filteredRpcAvailable = false;
      }
    }
    var query = _client
        .from('sales_history_entries')
        .select(
          'entry_kind, id, branch_id, doc_number, doc_date, status, '
          'receipt_type, ncf, subtotal, tax_amount, total_amount, '
          'paid_amount, balance_due, due_date, client_id, cashier_id, '
          'cash_session_id, notes, refund_method',
        )
        .eq('branch_id', q.branchId);
    // Nota: las ventas anuladas (voided) SÍ se incluyen — deben quedar en el
    // historial marcadas como "Anulada", no desaparecer.

    if (filter.from != null) {
      query = query.gte('doc_date', filter.from!.toIso8601String());
    }
    if (filter.to != null) {
      // incluir todo el día
      query = query.lte('doc_date', _endOfDay(filter.to!));
    }
    if (filter.statuses.isNotEmpty) {
      query = query.inFilter('status', filter.statuses);
    }
    // `receipt_type` es texto en la vista: no falla aunque la migración
    // 110 no haya corrido (simplemente no hay proformas).
    if (filter.proformaOnly) {
      query = query.eq('receipt_type', 'proforma');
    }
    if (q.search != null) {
      query = query.or(q.search!.join(','));
    }
    if (q.sessionIds != null) {
      query = query.inFilter('cash_session_id', q.sessionIds!);
    }
    final rows = await query.order('doc_date', ascending: false).range(from, to);
    return rows
        .map((row) => Map<String, dynamic>.from(row as Map))
        .toList(growable: false);
  }

  /// `false` cuando la base no tiene la migración 121.
  bool _filteredRpcAvailable = true;

  /// `false` cuando la base no tiene la migración 123 (búsqueda parcial).
  bool _searchRpcAvailable = true;

  /// Filtro por estado, proformas o caja (sin búsqueda). Por la vista, la RLS
  /// revisaba el acceso venta por venta antes de poder filtrar: "Pendientes"
  /// recorría todo el historial y moría por tiempo (57014, PROLICOR); la caja
  /// sola tardaba 1.2 s. La función revisa el acceso una vez (migración 121).
  /// Con [search], también la búsqueda parcial: "023168" tardaba 4 s
  /// (migración 123). Sin búsqueda no se manda `p_search`, para que funcione
  /// con la 121 sola.
  Future<List<Map<String, dynamic>>> _fetchEntriesFiltered(
    _EntriesQuery q,
    int from,
    int to, {
    String? search,
  }) async {
    final filter = q.filter;
    final rows = await _client.rpc(
      'sales_history_entries_filtered',
      params: {
        'p_branch_id': q.branchId,
        'p_statuses': filter.statuses.isEmpty ? null : filter.statuses,
        'p_from': filter.from?.toIso8601String(),
        'p_to': filter.to == null ? null : _endOfDay(filter.to!),
        'p_proforma_only': filter.proformaOnly,
        'p_session_ids': q.sessionIds,
        'p_offset': from,
        'p_limit': to - from + 1,
        'p_search': ?search,
      },
    );
    return (rows as List)
        .map((row) => Map<String, dynamic>.from(row as Map))
        .toList(growable: false);
  }

  static String _endOfDay(DateTime day) =>
      DateTime(day.year, day.month, day.day, 23, 59, 59).toIso8601String();

  /// Completa las filas de la vista con lo que no trae: líneas, cliente,
  /// cajero, caja, ganancia, método de cobro y número de proforma. Todo se
  /// pide por id en grupos (`selectIn`): con cientos de documentos, un solo
  /// `in.(...)` pasaba el largo de URL y el navegador decía "Failed to fetch".
  Future<List<SalesHistoryRow>> _enrich(
    String branchId,
    List<Map<String, dynamic>> page,
  ) async {
    if (page.isEmpty) return const [];

    bool isReturnRow(Map<String, dynamic> m) =>
        (m['entry_kind'] ?? 'sale').toString() == 'return';
    List<String> idsOf(Iterable<Map<String, dynamic>> rows, String key) => rows
        .map((m) => m[key]?.toString() ?? '')
        .where((id) => id.isNotEmpty)
        .toSet()
        .toList(growable: false);

    final saleIds = idsOf(page.where((m) => !isReturnRow(m)), 'id');
    final returnIds = idsOf(page.where(isReturnRow), 'id');

    // Líneas y costo: las ventas viven en sale_items, las devoluciones en
    // return_items.
    final saleStats = await _loadItemStats('sale_items', 'sale_id', saleIds);
    final returnStats =
        await _loadItemStats('return_items', 'return_id', returnIds);
    final itemsCount = {...saleStats.counts, ...returnStats.counts};
    final cogsById = {...saleStats.cogs, ...returnStats.cogs};

    final clientsById =
        await _loadNamesById('clients', idsOf(page, 'client_id'));
    final cashiersById =
        await _loadNamesById('profiles', idsOf(page, 'cashier_id'));
    final registerBySession =
        await _loadRegisterNames(idsOf(page, 'cash_session_id'));
    final methodBySale = await _loadPaymentMethods(saleIds);
    final proformaNumbers = await _loadProformaNumbers(
      idsOf(
        page.where((m) => (m['receipt_type'] ?? '').toString() == 'proforma'),
        'id',
      ),
    );

    return page.map((m) {
      final id = (m['id'] ?? '').toString();
      final isReturn = isReturnRow(m);
      final clientId = m['client_id']?.toString();
      final cashierId = m['cashier_id']?.toString();
      final sessionId = m['cash_session_id']?.toString();
      m['items_count'] = itemsCount[id] ?? 0;
      m['client_name'] =
          clientId == null ? null : clientsById[clientId];
      m['cashier_name'] =
          cashierId == null ? null : cashiersById[cashierId];
      m['cash_register_name'] =
          sessionId == null ? null : registerBySession[sessionId];
      // Venta: ganancia = subtotal − COGS. Devolución: el subtotal ya viene
      // NEGADO desde la vista, así que sumar el costo devuelto deja la
      // ganancia en negativo (que es lo correcto: se revierte la utilidad).
      //
      // Una venta ANULADA no dejó utilidad: se cobró y se devolvió. Antes daba
      // igual porque anular borraba sus líneas y el COGS salía 0 — o sea que
      // la fila mostraba `subtotal − 0`, la ganancia completa de una venta que
      // no existió. Desde la migración 88 las líneas se conservan, así que hay
      // que decirlo explícitamente en vez de depender de que no hubiera datos.
      final cogs = cogsById[id] ?? 0;
      final subtotal = _d(m['subtotal']);
      final isVoided = (m['status'] ?? '').toString() == 'voided';
      m['profit'] = isVoided
          ? 0.0
          : (isReturn ? subtotal + cogs : subtotal - cogs);
      // En una devolución el "cobro" es por dónde salió el reembolso.
      m['payment_method'] =
          isReturn ? _s(m['refund_method']) : methodBySale[id];
      m['proforma_number'] = proformaNumbers[id];
      return SalesHistoryRow.fromMap(m);
    }).toList(growable: false);
  }

  /// Sesiones (cash_sessions) de una caja, para traducir "caja 1" a los
  /// `cash_session_id` que llevan las ventas y devoluciones.
  ///
  /// Se acota al rango de fechas del filtro cuando lo hay: una caja acumula
  /// una sesión por día y por cajero, y mandar años de ids en la URL sería
  /// una consulta enorme. Sin rango se toman las 500 sesiones más recientes,
  /// que es mucho más de lo que cubre el historial paginado en pantalla.
  Future<List<String>> _sessionIdsForRegister({
    required String branchId,
    required String cashRegisterId,
    required SalesHistoryFilter filter,
  }) async {
    var query = _client
        .from('cash_sessions')
        .select('id')
        .eq('branch_id', branchId)
        .eq('cash_register_id', cashRegisterId);

    if (filter.to != null) {
      final endOfDay = DateTime(
        filter.to!.year,
        filter.to!.month,
        filter.to!.day,
        23,
        59,
        59,
      );
      query = query.lte('opened_at', endOfDay.toIso8601String());
    }
    if (filter.from != null) {
      // Una sesión abierta antes del rango puede seguir facturando dentro de
      // él: solo se descartan las que ya habían cerrado antes de empezar.
      query = query.or(
        'closed_at.is.null,closed_at.gte.${filter.from!.toIso8601String()}',
      );
    }

    final rows = await query.order('opened_at', ascending: false).limit(500);
    return rows
        .map((row) => ((row as Map)['id'] ?? '').toString())
        .where((id) => id.isNotEmpty)
        .toList(growable: false);
  }

  /// Ids (de venta y de devolución) que contienen un IMEI dado. Usa los índices
  /// GIN `sale_items_imeis_gin` / `return_items_imeis_gin`.
  /// Número de venta o devolución completo: `FA-014294`, `DV-00012`.
  static final _exactDocPattern = RegExp(r'^[A-Za-z0-9]{1,10}-\d{1,9}$');

  /// Número de proforma: `PRF-000001` (también `prf 12`, `PRF12`).
  static final _proformaPattern = RegExp(r'^[Pp][Rr][Ff][\s-]*(\d{1,9})$');

  /// NCF completo: `B0200001271`, `E320000000123`.
  static final _ncfPattern = RegExp(r'^[BbEe]\d{10,12}$');

  /// Parece IMEI o serial: letras y números sin guiones ni espacios, 8+.
  /// Un número corto o con guion es casi siempre un documento, y buscarlo
  /// como IMEI recorría todas las líneas de venta del negocio.
  static final _imeiPattern = RegExp(r'^[A-Za-z0-9]{8,}$');

  /// Búsqueda parcial: número de documento o NCF que contengan el texto, más
  /// los documentos con ese IMEI si el texto parece uno.
  Future<List<String>> _partialSearchConditions(
    String branchId,
    String search,
  ) async {
    final conditions = <String>[
      'doc_number.ilike.%$search%',
      'ncf.ilike.%$search%',
    ];
    if (_imeiPattern.hasMatch(search) && !_ncfPattern.hasMatch(search)) {
      final ids = await _resolveIdsByImei(branchId, search);
      if (ids.isNotEmpty) {
        conditions.add('id.in.(${ids.join(",")})');
      }
    }
    return conditions;
  }

  Future<List<String>> _resolveIdsByImei(String branchId, String imei) async {
    final ids = <String>{};

    final saleRows = await _client
        .from('sale_items')
        .select('sale_id')
        .eq('branch_id', branchId)
        .contains('imeis', [imei]);
    for (final raw in saleRows) {
      final id = (raw as Map)['sale_id']?.toString();
      if (id != null && id.isNotEmpty) ids.add(id);
    }

    final returnRows = await _client
        .from('return_items')
        .select('return_id')
        .eq('branch_id', branchId)
        .contains('imeis', [imei]);
    for (final raw in returnRows) {
      final id = (raw as Map)['return_id']?.toString();
      if (id != null && id.isNotEmpty) ids.add(id);
    }

    return ids.toList(growable: false);
  }

  /// Edita la venta completa: reemplaza items, ajusta stock y recalcula
  /// totales. Vía RPC `edit_sale_transactional` para que todo ocurra en una
  /// sola transacción del backend.
  ///
  /// `items` debe ser una lista de mapas con: product_id, description,
  /// quantity, unit_price, `discount_amount` e `imeis`.
  ///
  /// El descuento viaja en MONTO, igual que en checkout/hold (migraciones 76 y
  /// 77). El RPC todavía acepta `discount_pct` como fallback, pero mandarlo
  /// desde aquí perdía plata: en productos con ITBIS incluido el porcentaje
  /// reconstruido leía el impuesto como descuento y bajaba el total al guardar.
  ///
  /// `imeis` NO es opcional en la práctica: el RPC devuelve al inventario los
  /// IMEIs de las líneas viejas antes de borrarlas y solo los vuelve a sacar
  /// si el payload nuevo los trae. Si se omiten, los equipos ya entregados
  /// quedan disponibles y se pueden vender a un segundo cliente.
  Future<SalesEditResult> editSale({
    required String saleId,
    required List<Map<String, dynamic>> items,
    String? clientId,
    bool clearClient = false,
    String? notes,
    bool clearNotes = false,
  }) async {
    final result = await _client.rpc(
      'edit_sale_transactional',
      params: {
        'p_sale_id': saleId,
        'p_items': items,
        'p_client_id': clientId,
        'p_clear_client': clearClient,
        'p_notes': notes,
        'p_clear_notes': clearNotes,
      },
    );
    final map = Map<String, dynamic>.from(result as Map);
    return SalesEditResult(
      saleId: (map['sale_id'] ?? saleId).toString(),
      subtotal: _d(map['subtotal']),
      taxAmount: _d(map['tax_amount']),
      totalAmount: _d(map['total_amount']),
      paidAmount: _d(map['paid_amount']),
      balanceDue: _d(map['balance_due']),
      itemsCount: _i(map['items_count']),
    );
  }

  /// Si la base ya tiene `edit_sale_with_payments` (migración 127).
  bool _editWithPaymentsAvailable = true;

  /// Edita la venta y reescribe su forma de cobro en UNA transacción
  /// (migración 127). Antes eran dos llamadas: con un solo pago con nota de
  /// crédito la edición lo subía al total nuevo y el saldo a favor la
  /// rechazaba antes de llegar al reparto (saldo a favor + diferencia).
  /// Sin la 127 se hace como antes, en dos llamadas.
  Future<(SalesEditResult, SalePaymentsResult)> editSaleWithPayments({
    required String saleId,
    required List<Map<String, dynamic>> items,
    required List<SalePaymentLine> payments,
    String? clientId,
    bool clearClient = false,
    String? notes,
    bool clearNotes = false,
  }) async {
    if (_editWithPaymentsAvailable) {
      try {
        final result = await _client.rpc(
          'edit_sale_with_payments',
          params: {
            'p_sale_id': saleId,
            'p_items': items,
            'p_client_id': clientId,
            'p_clear_client': clearClient,
            'p_notes': notes,
            'p_clear_notes': clearNotes,
            'p_payments':
                payments.map((p) => p.toJson()).toList(growable: false),
          },
        );
        final map = Map<String, dynamic>.from(result as Map);
        return (
          SalesEditResult(
            saleId: (map['sale_id'] ?? saleId).toString(),
            subtotal: _d(map['subtotal']),
            taxAmount: _d(map['tax_amount']),
            totalAmount: _d(map['total_amount']),
            paidAmount: _d(map['paid_amount']),
            balanceDue: _d(map['balance_due']),
            itemsCount: _i(map['items_count']),
          ),
          SalePaymentsResult(
            status: (map['status'] ?? '').toString(),
            paidAmount: _d(map['paid_amount']),
            balanceDue: _d(map['balance_due']),
          ),
        );
      } on PostgrestException catch (e) {
        if (e.code != 'PGRST202' && e.code != '42883') rethrow;
        _editWithPaymentsAvailable = false;
      }
    }
    final edit = await editSale(
      saleId: saleId,
      items: items,
      clientId: clientId,
      clearClient: clearClient,
      notes: notes,
      clearNotes: clearNotes,
    );
    final paid = await setSalePayments(saleId: saleId, payments: payments);
    return (edit, paid);
  }

  /// Anula una venta y devuelve el stock + borra los pagos asociados.
  /// Llama al RPC `void_sale_with_stock_return` que hace todo atómicamente
  /// dentro de una transacción. El trigger trg_sale_items_stock se encarga
  /// de sumar el stock devuelto al producto.
  Future<void> voidSaleWithStockReturn(String saleId) async {
    await _client.rpc(
      'void_sale_with_stock_return',
      params: {'p_sale_id': saleId},
    );
  }

  /// Anula la venta (stock, IMEIs y pagos, como [voidSaleWithStockReturn]) y
  /// dice qué nota de crédito quedó (migración 129): la E34 de una e-CF sale
  /// sola; con [issueCreditNote] una venta B01/B02/B14/B15/B16 saca su B04.
  /// Sin secuencia B04 la base no anula nada y lanza el aviso.
  ///
  /// Sin la migración 129 anula como antes, salvo que se pida la B04: eso no
  /// se puede hacer sin ella.
  Future<VoidSaleResult> voidSale(
    String saleId, {
    bool issueCreditNote = false,
  }) async {
    try {
      final result = await _client.rpc(
        'void_sale_with_credit_note',
        params: {
          'p_sale_id': saleId,
          'p_issue_credit_note': issueCreditNote,
        },
      );
      return VoidSaleResult.fromMap(
        result is Map ? Map<String, dynamic>.from(result) : const {},
      );
    } on PostgrestException catch (e) {
      if (e.code != 'PGRST202' && e.code != '42883') rethrow;
      if (issueCreditNote) {
        throw Exception(
          'Falta actualizar la base (migración 129) para emitir la nota de '
          'crédito B04. La venta no se anuló.',
        );
      }
      await voidSaleWithStockReturn(saleId);
      return const VoidSaleResult();
    }
  }

  /// Actualiza notas y/o cliente de una venta. No toca items ni totales.
  Future<void> updateSaleMetadata({
    required String saleId,
    String? notes,
    String? clientId,
    bool clearClient = false,
  }) async {
    final branchId = await _currentBranchId();
    if (branchId == null) {
      throw Exception('No hay sucursal asignada.');
    }
    final patch = <String, dynamic>{};
    if (notes != null) {
      final trimmed = notes.trim();
      patch['notes'] = trimmed.isEmpty ? null : trimmed;
    }
    if (clearClient) {
      patch['client_id'] = null;
    } else if (clientId != null) {
      patch['client_id'] = clientId;
    }
    if (patch.isEmpty) return;

    await _client
        .from('sales')
        .update(patch)
        .eq('id', saleId)
        .eq('branch_id', branchId);
  }

  /// Detalle de una venta con sus items, para mostrar en el viewer / edit.
  Future<SalesHistoryDetail?> fetchDetail(String saleId) async {
    final branchId = await _currentBranchId();
    if (branchId == null) return null;

    final saleRows = await _client
        .from('sales')
        .select(
          'id, branch_id, sale_number, sale_date, status, receipt_type, '
          'ncf, subtotal, tax_amount, total_amount, paid_amount, '
          'balance_due, due_date, client_id, cashier_id, notes',
        )
        .eq('id', saleId)
        .eq('branch_id', branchId)
        .limit(1);
    if (saleRows.isEmpty) return null;
    final sale = Map<String, dynamic>.from(saleRows.first as Map);

    final itemRows = await _client
        .from('sale_items')
        .select(
          'id, product_id, description, quantity, unit_price, '
          'discount_amount, tax_rate, line_subtotal, line_tax, line_total, '
          // Los IMEIs de la línea son obligatorios al editar: el RPC los
          // devuelve al inventario y solo los vuelve a sacar si el payload
          // nuevo los trae. Sin esta columna la edición libera los equipos.
          'imeis',
        )
        .eq('sale_id', saleId)
        .order('created_at');

    final clientId = sale['client_id']?.toString();
    String? clientName;
    if (clientId != null && clientId.isNotEmpty) {
      final clientRows = await _client
          .from('clients')
          .select('full_name')
          .eq('id', clientId)
          .limit(1);
      if (clientRows.isNotEmpty) {
        clientName =
            (clientRows.first as Map)['full_name']?.toString();
      }
    }

    // TODAS las filas de pago de la venta: el editor necesita el desglose
    // completo para poder corregirlo sin aplastar un pago mixto.
    final paymentRows = await _client
        .from('payments')
        .select('payment_method, amount')
        .eq('sale_id', saleId)
        .eq('branch_id', branchId)
        .order('created_at');

    final payments = paymentRows
        .map((row) {
          final item = Map<String, dynamic>.from(row as Map);
          return SalesHistoryPayment(
            method: (item['payment_method'] ?? 'cash').toString(),
            amount: _d(item['amount']),
          );
        })
        .toList(growable: false);

    // Método primario (el primero registrado), que es lo que muestran el
    // listado y la reimpresión cuando no hace falta el desglose.
    final paymentMethod = payments.isEmpty ? null : payments.first.method;

    return SalesHistoryDetail(
      sale: SalesHistoryRow.fromMap({
        ...sale,
        'client_name': clientName,
        'items_count': itemRows.length,
      }),
      items: itemRows
          .map((row) => SalesHistoryItem.fromMap(
                Map<String, dynamic>.from(row as Map),
              ))
          .toList(growable: false),
      subtotal: _d(sale['subtotal']),
      taxAmount: _d(sale['tax_amount']),
      paymentMethod: paymentMethod,
      payments: payments,
    );
  }

  /// Detalle de una DEVOLUCIÓN con sus líneas, para el mismo visor del
  /// historial. Los montos se devuelven en positivo (es lo que se reintegró);
  /// la fila del listado es la que los muestra negados.
  Future<SalesHistoryDetail?> fetchReturnDetail(String returnId) async {
    final branchId = await _currentBranchId();
    if (branchId == null) return null;

    final rows = await _client
        .from('returns')
        .select(
          'id, branch_id, return_number, return_date, client_id, cashier_id, '
          'notes, subtotal, tax_amount, total_amount, refund_method',
        )
        .eq('id', returnId)
        .eq('branch_id', branchId)
        .limit(1);
    if (rows.isEmpty) return null;
    final ret = Map<String, dynamic>.from(rows.first as Map);

    final itemRows = await _client
        .from('return_items')
        .select(
          'id, product_id, description, quantity, unit_price, tax_rate, '
          'line_subtotal, line_tax, line_total, imeis',
        )
        .eq('branch_id', branchId)
        .eq('return_id', returnId)
        .order('created_at');

    final clientId = ret['client_id']?.toString();
    String? clientName;
    if (clientId != null && clientId.isNotEmpty) {
      final clientRows = await _client
          .from('clients')
          .select('full_name')
          .eq('id', clientId)
          .limit(1);
      if (clientRows.isNotEmpty) {
        clientName = (clientRows.first as Map)['full_name']?.toString();
      }
    }

    final total = _d(ret['total_amount']);
    return SalesHistoryDetail(
      sale: SalesHistoryRow.fromMap({
        'entry_kind': 'return',
        'id': ret['id'],
        'branch_id': ret['branch_id'],
        'doc_number': ret['return_number'],
        'doc_date': ret['return_date'],
        'status': 'returned',
        'receipt_type': null,
        'total_amount': total,
        'paid_amount': total,
        'balance_due': 0,
        'client_id': clientId,
        'client_name': clientName,
        'notes': ret['notes'],
        'items_count': itemRows.length,
      }),
      items: itemRows
          .map((row) => SalesHistoryItem.fromMap(
                Map<String, dynamic>.from(row as Map),
              ))
          .toList(growable: false),
      subtotal: _d(ret['subtotal']),
      taxAmount: _d(ret['tax_amount']),
      paymentMethod: _s(ret['refund_method']),
    );
  }

  /// Lo que hace falta para decidir si una devolución sin comprobante puede
  /// llevar B04: su fecha y la factura que modifica (número y NCF).
  Future<ReturnCreditNoteInfo?> fetchReturnCreditNoteInfo(
    String returnId,
  ) async {
    final rows = await _client
        .from('returns')
        .select('return_number, return_date, ncf, original_sale_id')
        .eq('id', returnId)
        .limit(1);
    if (rows.isEmpty) return null;
    final ret = Map<String, dynamic>.from(rows.first as Map);
    final saleId = ret['original_sale_id']?.toString();
    Map<String, dynamic> sale = const {};
    if (saleId != null && saleId.isNotEmpty) {
      final saleRows = await _client
          .from('sales')
          .select('sale_number, ncf')
          .eq('id', saleId)
          .limit(1);
      if (saleRows.isNotEmpty) {
        sale = Map<String, dynamic>.from(saleRows.first as Map);
      }
    }
    String? text(Object? value) {
      final s = value?.toString().trim() ?? '';
      return s.isEmpty ? null : s;
    }

    return ReturnCreditNoteInfo(
      returnNumber: text(ret['return_number']) ?? '',
      returnDate: DateTime.tryParse(ret['return_date']?.toString() ?? ''),
      ncf: text(ret['ncf']),
      originalSaleNumber: text(sale['sale_number']),
      originalNcf: text(sale['ncf']),
    );
  }

  /// Le pone el B04 que le faltó a una devolución de factura con NCF de papel
  /// (migración 129; admin o supervisor). Sale con la fecha de la devolución.
  /// Devuelve el NCF asignado.
  Future<String> assignReturnCreditNote(String returnId) async {
    try {
      final result = await _client.rpc(
        'assign_return_credit_note',
        params: {'p_return_id': returnId},
      );
      final ncf = result is Map ? result['ncf']?.toString() : null;
      if (ncf == null || ncf.isEmpty) {
        throw Exception('La base no devolvió el NCF asignado.');
      }
      return ncf;
    } on PostgrestException catch (e) {
      if (e.code != 'PGRST202' && e.code != '42883') rethrow;
      throw Exception(
        'Falta actualizar la base (migración 129) para asignar el B04.',
      );
    }
  }

  /// Corrige una devolución (migración 126; solo admin o supervisor).
  /// [lines] son las líneas que QUEDAN, con su cantidad, precio e IMEIs: la
  /// que no viene se quita y su mercancía sale del inventario. La base ajusta
  /// stock, IMEIs, saldo a favor, deuda del cliente y el B04.
  Future<ReturnEditResult> editReturn({
    required String returnId,
    required List<ReturnEditLine> lines,
    String? refundMethod,
    String? notes,
  }) async {
    final result = await _client.rpc(
      'edit_return_transactional',
      params: {
        'p_return_id': returnId,
        'p_items': [for (final line in lines) line.toJson()],
        'p_refund_method': refundMethod,
        'p_notes': notes ?? '',
      },
    );
    final map = Map<String, dynamic>.from(result as Map);
    return ReturnEditResult(
      returnNumber: (map['return_number'] ?? '').toString(),
      previousTotal: _d(map['previous_total']),
      totalAmount: _d(map['total_amount']),
      itemsCount: (map['items_count'] as num?)?.toInt() ?? lines.length,
    );
  }

  /// Cambia el método de pago de todos los `payments` de una venta.
  /// Llama al RPC `update_sale_payment_method` que valida acceso y rol.
  ///
  /// Solo corrige la ETIQUETA del método sin tocar montos ni estado. Para
  /// cambiar cómo se cobró de verdad (pasar a crédito, dividir en varios
  /// métodos, cobrar un crédito) usar [setSalePayments], que además recalcula
  /// balance, estado y saldo del cliente.
  Future<int> updateSalePaymentMethod({
    required String saleId,
    required String paymentMethod,
  }) async {
    final result = await _client.rpc(
      'update_sale_payment_method',
      params: {
        'p_sale_id': saleId,
        'p_payment_method': paymentMethod,
      },
    );
    if (result is int) return result;
    return int.tryParse(result?.toString() ?? '') ?? 0;
  }

  /// Reemplaza la forma de cobro completa de una venta (migración 82).
  ///
  /// [payments] son las líneas {método, monto} que quedan cobradas. Lo que no
  /// cubran queda como saldo pendiente: la venta pasa a `credit`, entra en
  /// Cuentas por cobrar y suma al balance del cliente. Una lista vacía deja la
  /// venta entera a crédito.
  Future<SalePaymentsResult> setSalePayments({
    required String saleId,
    required List<SalePaymentLine> payments,
    int? creditDueDays,
  }) async {
    final result = await _client.rpc(
      'set_sale_payments',
      params: {
        'p_sale_id': saleId,
        'p_payments':
            payments.map((p) => p.toJson()).toList(growable: false),
        'p_credit_due_days': ?creditDueDays,
      },
    );

    final map = Map<String, dynamic>.from(result as Map);
    return SalePaymentsResult(
      status: (map['status'] ?? '').toString(),
      paidAmount: _d(map['paid_amount']),
      balanceDue: _d(map['balance_due']),
    );
  }

  /// Cantidad de líneas por documento. Sirve igual para `sale_items`
  /// (`sale_id`) que para `return_items` (`return_id`).
  /// Cantidad de líneas y COGS (costo de lo vendido / devuelto) por
  /// documento = Σ(cantidad × costo del producto). Sirve para `sale_items`
  /// (`sale_id`) y para `return_items` (`return_id`). La ganancia se calcula
  /// luego como subtotal − COGS, igual que las vistas de márgenes del sistema.
  Future<({Map<String, int> counts, Map<String, double> cogs})> _loadItemStats(
    String table,
    String idColumn,
    List<String> ids,
  ) async {
    if (ids.isEmpty) return (counts: <String, int>{}, cogs: <String, double>{});
    final items = await selectIn(
      _client,
      table: table,
      columns: '$idColumn, product_id, quantity',
      column: idColumn,
      values: ids,
    );

    final productCosts = <String, double>{
      for (final row in await selectIn(
        _client,
        table: 'products',
        columns: 'id, cost',
        column: 'id',
        values: items.map((row) => row['product_id']?.toString() ?? ''),
      ))
        row['id'].toString(): _d(row['cost']),
    };

    final counts = <String, int>{};
    final cogs = <String, double>{};
    for (final row in items) {
      final key = row[idColumn]?.toString();
      if (key == null || key.isEmpty) continue;
      counts[key] = (counts[key] ?? 0) + 1;
      final cost = productCosts[row['product_id']?.toString()] ?? 0;
      cogs[key] = (cogs[key] ?? 0) + _d(row['quantity']) * cost;
    }
    return (counts: counts, cogs: cogs);
  }

  /// Números PRF de las proformas, aparte de la vista: la columna nace con
  /// la migración 110 y pedirla en la vista rompería el historial mientras
  /// no se corra.
  Future<Map<String, String>> _loadProformaNumbers(List<String> saleIds) async {
    if (saleIds.isEmpty) return const {};
    try {
      final rows = await selectIn(
        _client,
        table: 'sales',
        columns: 'id, proforma_number',
        column: 'id',
        values: saleIds,
      );
      return {
        for (final row in rows)
          if (row['proforma_number'] != null)
            row['id'].toString(): row['proforma_number'].toString(),
      };
    } catch (_) {
      return const {};
    }
  }

  /// Id de la venta con ese número de proforma ("PRF-12" → PRF-000012).
  Future<String?> _saleIdForProforma(String branchId, String search) async {
    final digits = _proformaPattern.firstMatch(search)?.group(1);
    if (digits == null) return null;
    final number = 'PRF-${digits.padLeft(6, '0')}';
    try {
      final rows = await _client
          .from('sales')
          .select('id')
          .eq('branch_id', branchId)
          .eq('proforma_number', number)
          .limit(1);
      return rows.isEmpty ? null : (rows.first as Map)['id']?.toString();
    } catch (_) {
      return null;
    }
  }

  /// Nombre de la caja (cash_register) por cada cash_session_id.
  /// sales.cash_session_id -> cash_sessions.cash_register_id -> cash_registers.name
  Future<Map<String, String>> _loadRegisterNames(
    List<String> sessionIds,
  ) async {
    final rows = await selectIn(
      _client,
      table: 'cash_sessions',
      columns: 'id, cash_registers(name)',
      column: 'id',
      values: sessionIds,
    );
    final result = <String, String>{};
    for (final row in rows) {
      final id = row['id']?.toString();
      final reg = row['cash_registers'];
      final name = reg is Map ? reg['name']?.toString() : null;
      if (id != null && name != null && name.isNotEmpty) {
        result[id] = name;
      }
    }
    return result;
  }

  /// Método de cobro por venta. Si hay varios métodos distintos en una misma
  /// venta lo marca como 'mixed'. Si no hay pagos registrados, queda null.
  Future<Map<String, String>> _loadPaymentMethods(List<String> saleIds) async {
    final rows = await selectIn(
      _client,
      table: 'payments',
      columns: 'sale_id, payment_method',
      column: 'sale_id',
      values: saleIds,
    );

    final methods = <String, Set<String>>{};
    for (final row in rows) {
      final sid = row['sale_id']?.toString();
      final method = row['payment_method']?.toString();
      if (sid == null || method == null || method.isEmpty) continue;
      methods.putIfAbsent(sid, () => <String>{}).add(method);
    }

    // Devolvemos los métodos usados unidos por coma (en orden de inserción),
    // ej. "cash,transfer". La UI los traduce y muestra "Efectivo + Transferencia".
    return {
      for (final entry in methods.entries) entry.key: entry.value.join(','),
    };
  }

  /// `full_name` por id (clientes o perfiles de los cajeros). Solo los de
  /// las filas: traer todos los clientes de la sucursal se cortaba en 1000
  /// filas y los demás salían como "Cliente General".
  Future<Map<String, String>> _loadNamesById(
    String table,
    List<String> ids,
  ) async {
    final rows = await selectIn(
      _client,
      table: table,
      columns: 'id, full_name',
      column: 'id',
      values: ids,
    );
    return {
      for (final row in rows)
        row['id'].toString(): (row['full_name'] ?? '').toString(),
    };
  }

  Future<String?> _currentBranchId() async {
    final result = await _client.rpc('current_branch_id');
    if (result == null) return null;
    final value = result.toString();
    return value.isEmpty ? null : value;
  }
}

/// Una fila de `payments` de la venta, para el editor de forma de cobro.
class SalesHistoryPayment {
  const SalesHistoryPayment({required this.method, required this.amount});

  final String method;
  final double amount;
}

class SalesHistoryDetail {
  SalesHistoryDetail({
    required this.sale,
    required this.items,
    required this.subtotal,
    required this.taxAmount,
    this.paymentMethod,
    this.payments = const <SalesHistoryPayment>[],
  });

  final SalesHistoryRow sale;
  final List<SalesHistoryItem> items;
  final double subtotal;
  final double taxAmount;

  /// Método de pago primario de la venta (de la primera fila en `payments`).
  /// Null si la venta no tiene pagos registrados todavía.
  final String? paymentMethod;

  /// TODAS las filas de `payments` de la venta. Una venta con pago mixto tiene
  /// varias; el editor las carga tal cual para no destruir el desglose al
  /// guardar (antes solo se leía la primera y se reescribían todas iguales).
  final List<SalesHistoryPayment> payments;
}

/// Una línea que se queda en la devolución al editarla.
class ReturnEditLine {
  const ReturnEditLine({
    required this.id,
    required this.quantity,
    required this.unitPrice,
    this.imeis = const <String>[],
  });

  /// Id de la línea en `return_items`.
  final String id;
  final double quantity;
  final double unitPrice;
  final List<String> imeis;

  Map<String, dynamic> toJson() => {
        'id': id,
        'quantity': quantity,
        'unit_price': unitPrice,
        'imeis': imeis,
      };
}

/// Qué nota de crédito dejó la anulación (`void_sale_with_credit_note`,
/// migración 129). Sin nota: [kind] null.
class VoidSaleResult {
  const VoidSaleResult({
    this.kind,
    this.status,
    this.ncf,
    this.reason,
    this.modifiedNcf,
  });

  factory VoidSaleResult.fromMap(Map<String, dynamic> map) {
    final note = map['credit_note'];
    if (note is! Map) return const VoidSaleResult();
    String? text(Object? value) {
      final s = value?.toString().trim() ?? '';
      return s.isEmpty ? null : s;
    }

    return VoidSaleResult(
      kind: text(note['kind']),
      status: text(note['status']),
      ncf: text(note['ncf']),
      reason: text(note['reason']),
      modifiedNcf: text(note['ncf_modificado']),
    );
  }

  /// `B04` o `E34`.
  final String? kind;

  /// `issued`, `already_issued`, `no_sequence`, `uncertain`,
  /// `not_applicable` (con [reason]: `no_enviado`, `rechazado`…) o
  /// `not_found`.
  final String? status;
  final String? ncf;
  final String? reason;

  /// El NCF de la venta que la B04 modifica.
  final String? modifiedNcf;

  bool get issued =>
      ncf != null && (status == 'issued' || status == 'already_issued');
}

/// Devolución y la factura que modifica, para asignarle el B04 después.
class ReturnCreditNoteInfo {
  const ReturnCreditNoteInfo({
    required this.returnNumber,
    this.returnDate,
    this.ncf,
    this.originalSaleNumber,
    this.originalNcf,
  });

  final String returnNumber;
  final DateTime? returnDate;

  /// NCF que ya tiene la devolución (null = sin comprobante).
  final String? ncf;
  final String? originalSaleNumber;
  final String? originalNcf;
}

class ReturnEditResult {
  const ReturnEditResult({
    required this.returnNumber,
    required this.previousTotal,
    required this.totalAmount,
    required this.itemsCount,
  });

  final String returnNumber;
  final double previousTotal;
  final double totalAmount;
  final int itemsCount;
}

class SalesEditResult {
  SalesEditResult({
    required this.saleId,
    required this.subtotal,
    required this.taxAmount,
    required this.totalAmount,
    required this.paidAmount,
    required this.balanceDue,
    required this.itemsCount,
  });

  final String saleId;
  final double subtotal;
  final double taxAmount;
  final double totalAmount;
  final double paidAmount;
  final double balanceDue;
  final int itemsCount;
}

class SalesHistoryItem {
  SalesHistoryItem({
    required this.id,
    required this.productId,
    required this.description,
    required this.quantity,
    required this.unitPrice,
    required this.taxRate,
    required this.lineSubtotal,
    required this.lineTax,
    required this.lineTotal,
    this.discountAmount = 0,
    this.imeis = const <String>[],
  });

  final String id;
  final String? productId;
  final String description;
  final double quantity;
  final double unitPrice;
  final double taxRate;

  /// Descuento de la línea en MONTO (no porcentaje), tal como lo guardó el
  /// backend. Es el dato que se reenvía al editar: reconstruir un porcentaje
  /// desde `line_subtotal` leía el ITBIS incluido como si fuera descuento.
  final double discountAmount;

  final double lineSubtotal;
  final double lineTax;
  final double lineTotal;

  /// Equipos serializados que salieron en esta línea. Si no está vacío, la
  /// cantidad de la línea equivale a la cantidad de IMEIs.
  final List<String> imeis;

  factory SalesHistoryItem.fromMap(Map<String, dynamic> map) {
    return SalesHistoryItem(
      id: (map['id'] ?? '').toString(),
      productId: _s(map['product_id']),
      description: (map['description'] ?? '').toString(),
      quantity: _d(map['quantity']),
      unitPrice: _d(map['unit_price']),
      taxRate: _d(map['tax_rate']),
      discountAmount: _d(map['discount_amount']),
      lineSubtotal: _d(map['line_subtotal']),
      lineTax: _d(map['line_tax']),
      lineTotal: _d(map['line_total']),
      imeis: _strList(map['imeis']),
    );
  }
}

/// Lista de textos no vacíos de una columna `text[]` de PostgREST.
List<String> _strList(dynamic v) {
  if (v is! List) return const <String>[];
  return v
      .map((e) => e.toString().trim())
      .where((e) => e.isNotEmpty)
      .toList(growable: false);
}

double _d(dynamic v) {
  if (v == null) return 0;
  if (v is num) return v.toDouble();
  return double.tryParse(v.toString()) ?? 0;
}

int _i(dynamic v) {
  if (v == null) return 0;
  if (v is int) return v;
  if (v is num) return v.toInt();
  return int.tryParse(v.toString()) ?? 0;
}

String? _s(dynamic v) {
  if (v == null) return null;
  final s = v.toString().trim();
  return s.isEmpty ? null : s;
}
