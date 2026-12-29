import 'dart:typed_data';

import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/supabase/incremental_rows.dart';
import '../../../shared/tax/itbis_mode.dart';
import 'inventory_import_matcher.dart';

class InventoryCategory {
  InventoryCategory({
    required this.id,
    required this.name,
    this.colorHex,
    this.iconName,
    this.sortOrder = 0,
    this.parentId,
  });

  final String id;
  final String name;
  final String? colorHex;
  final String? iconName;
  final int sortOrder;
  final String? parentId;

  factory InventoryCategory.fromMap(Map<String, dynamic> map) {
    return InventoryCategory(
      id: (map['id'] ?? '').toString(),
      name: (map['name'] ?? '').toString(),
      colorHex: map['color_hex']?.toString(),
      iconName: map['icon_name']?.toString(),
      sortOrder: (map['sort_order'] as int?) ?? 0,
      parentId: map['parent_id']?.toString(),
    );
  }
}

class InventoryProduct {
  InventoryProduct({
    required this.id,
    required this.name,
    required this.sku,
    required this.barcode,
    required this.categoryId,
    required this.categoryName,
    required this.unit,
    required this.cost,
    required this.price,
    required this.taxRate,
    required this.stock,
    required this.minStock,
    required this.isActive,
    this.internalCode,
    this.brand,
    this.model,
    this.imageUrl,
    this.notes,
    this.isService = false,
    this.isTaxExempt = false,
    this.priceIncludesTax = false,
    this.itbisMode = ItbisMode.regular,
    this.trackInventory = true,
    this.sizeLabel,
    this.variantName,
    this.purchaseUnit,
    this.reorderLevel = 0,
    this.maxStock = 0,
    this.allowNegativeStock = false,
    this.imeis = const <String>[],
    this.imeiOnPurchase = false,
    this.priceTier1,
    this.priceTier2,
    this.priceTier3,
    this.priceTier4,
    this.priceTier5,
    this.priceTier6,
    this.priceTier7,
    this.priceTier8,
    this.priceTier9,
    this.priceTier10,
  });

  final String id;
  final String name;
  final String? sku;
  final String? barcode;
  final String? categoryId;
  final String? categoryName;
  final String unit;
  final double cost;
  final double price;
  final double taxRate;
  final double stock;
  final double minStock;
  final bool isActive;

  final String? internalCode;
  final String? brand;
  final String? model;
  final String? imageUrl;
  final String? notes;
  final bool isService;
  final bool isTaxExempt;

  /// Si true, el precio de venta YA incluye el ITBIS (se extrae al vender).
  /// Si false (histórico), el ITBIS se agrega encima del precio.
  final bool priceIncludesTax;

  /// `products.itbis_mode`: [ItbisMode.regular] o [ItbisMode.norma0707]. En
  /// norma, [taxRate] es la tasa efectiva (1.8).
  final String itbisMode;

  bool get isItbisNorma0707 => itbisMode == ItbisMode.norma0707;

  final bool trackInventory;
  final String? sizeLabel;
  final String? variantName;
  final String? purchaseUnit;
  final double reorderLevel;
  final double maxStock;
  final bool allowNegativeStock;

  /// IMEIs registrados del producto (celulares/dispositivos serializados).
  final List<String> imeis;

  /// Si true, al comprar este producto se piden los IMEIs de los equipos que
  /// entran (`products.imei_on_purchase`). Si es false, la compra ni pregunta.
  final bool imeiOnPurchase;

  final double? priceTier1;
  final double? priceTier2;
  final double? priceTier3;
  final double? priceTier4;
  final double? priceTier5;
  final double? priceTier6;
  final double? priceTier7;
  final double? priceTier8;
  final double? priceTier9;
  final double? priceTier10;

  /// Devuelve el precio del tier 1-10 (índice 1-based) o null si no está
  /// configurado.
  double? priceTier(int index) {
    switch (index) {
      case 1:
        return priceTier1;
      case 2:
        return priceTier2;
      case 3:
        return priceTier3;
      case 4:
        return priceTier4;
      case 5:
        return priceTier5;
      case 6:
        return priceTier6;
      case 7:
        return priceTier7;
      case 8:
        return priceTier8;
      case 9:
        return priceTier9;
      case 10:
        return priceTier10;
      default:
        return null;
    }
  }

  bool get isLowStock => !isService && trackInventory && stock <= minStock;

  factory InventoryProduct.fromMap(
    Map<String, dynamic> map,
    Map<String, String> categoryNames,
  ) {
    final categoryId = map['category_id']?.toString();

    return InventoryProduct(
      id: (map['id'] ?? '').toString(),
      name: (map['name'] ?? '').toString(),
      sku: map['sku']?.toString(),
      barcode: map['barcode']?.toString(),
      categoryId: categoryId,
      categoryName: categoryId == null ? null : categoryNames[categoryId],
      unit: (map['sale_unit'] ?? map['unit'] ?? 'unidad').toString(),
      cost: _toDouble(map['cost']),
      price: _toDouble(map['price']),
      taxRate: _toDouble(map['tax_rate']),
      stock: _toDouble(map['stock']),
      minStock: _toDouble(map['min_stock']),
      isActive: map['is_active'] == true,
      internalCode: map['internal_code']?.toString(),
      brand: map['brand']?.toString(),
      model: map['model']?.toString(),
      imageUrl: map['image_url']?.toString(),
      notes: map['notes']?.toString(),
      isService: map['is_service'] == true,
      isTaxExempt: map['is_tax_exempt'] == true,
      priceIncludesTax: map['price_includes_tax'] == true,
      itbisMode: normalizeItbisMode(map['itbis_mode']?.toString()),
      trackInventory: map['track_inventory'] != false,
      sizeLabel: map['size_label']?.toString(),
      variantName: map['variant_name']?.toString(),
      purchaseUnit: map['purchase_unit']?.toString(),
      reorderLevel: _toDouble(map['reorder_level']),
      maxStock: _toDouble(map['max_stock']),
      allowNegativeStock: map['allow_negative_stock'] == true,
      imeis: map['imeis'] is List
          ? (map['imeis'] as List)
              .map((e) => e.toString())
              .where((e) => e.trim().isNotEmpty)
              .toList(growable: false)
          : const <String>[],
      imeiOnPurchase: map['imei_on_purchase'] == true,
      priceTier1: map['price_tier_1'] == null ? null : _toDouble(map['price_tier_1']),
      priceTier2: map['price_tier_2'] == null ? null : _toDouble(map['price_tier_2']),
      priceTier3: map['price_tier_3'] == null ? null : _toDouble(map['price_tier_3']),
      priceTier4: map['price_tier_4'] == null ? null : _toDouble(map['price_tier_4']),
      priceTier5: map['price_tier_5'] == null ? null : _toDouble(map['price_tier_5']),
      priceTier6: map['price_tier_6'] == null ? null : _toDouble(map['price_tier_6']),
      priceTier7: map['price_tier_7'] == null ? null : _toDouble(map['price_tier_7']),
      priceTier8: map['price_tier_8'] == null ? null : _toDouble(map['price_tier_8']),
      priceTier9: map['price_tier_9'] == null ? null : _toDouble(map['price_tier_9']),
      priceTier10: map['price_tier_10'] == null ? null : _toDouble(map['price_tier_10']),
    );
  }
}

class InventoryProductInput {
  InventoryProductInput({
    required this.name,
    required this.price,
    required this.cost,
    required this.stock,
    required this.minStock,
    required this.taxRate,
    required this.unit,
    required this.isActive,
    this.id,
    this.sku,
    this.barcode,
    this.categoryId,
    this.internalCode,
    this.brand,
    this.model,
    this.imageUrl,
    this.notes,
    this.isService = false,
    this.isTaxExempt = false,
    this.priceIncludesTax = false,
    this.itbisMode,
    this.trackInventory = true,
    this.sizeLabel,
    this.variantName,
    this.purchaseUnit,
    this.reorderLevel = 0,
    this.maxStock = 0,
    this.allowNegativeStock = false,
    this.imeis = const <String>[],
    this.imeiOnPurchase = false,
    this.applyStock = true,
    this.applyImeis = true,
    this.priceTier1,
    this.priceTier2,
    this.priceTier3,
    this.priceTier4,
    this.priceTier5,
    this.priceTier6,
    this.priceTier7,
    this.priceTier8,
    this.priceTier9,
    this.priceTier10,
  });

  final String? id;
  final String name;
  final String? sku;
  final String? barcode;
  final String? categoryId;
  final String unit;
  final double cost;
  final double price;
  final double taxRate;
  final double stock;
  final double minStock;
  final bool isActive;
  final String? internalCode;
  final String? brand;
  final String? model;
  final String? imageUrl;
  final String? notes;
  final bool isService;
  final bool isTaxExempt;

  /// Espeja `products.price_includes_tax` (ITBIS incluido en el precio).
  final bool priceIncludesTax;

  /// `products.itbis_mode`. Null = no se toca: al crear, la base pone el
  /// default de la empresa (Excel, alta rápida); al editar, se queda el que
  /// tenía.
  final String? itbisMode;

  final bool trackInventory;
  final String? sizeLabel;
  final String? variantName;
  final String? purchaseUnit;
  final double reorderLevel;
  final double maxStock;
  final bool allowNegativeStock;

  /// IMEIs del producto (celulares/dispositivos serializados).
  final List<String> imeis;

  /// Espeja `products.imei_on_purchase`: pedir IMEIs al comprarlo.
  final bool imeiOnPurchase;

  /// [InventoryRepository.saveProduct]: si [stock] / [imeis] se escriben. El
  /// formulario los manda en false cuando el campo está bloqueado
  /// (Configuración → Inventario) o no se tocó, para no pisar con lo que
  /// había al abrirlo.
  final bool applyStock;
  final bool applyImeis;

  final double? priceTier1;
  final double? priceTier2;
  final double? priceTier3;
  final double? priceTier4;
  final double? priceTier5;
  final double? priceTier6;
  final double? priceTier7;
  final double? priceTier8;
  final double? priceTier9;
  final double? priceTier10;

  /// Devuelve el precio del tier 1-10 (índice 1-based) o null.
  double? priceTier(int index) {
    switch (index) {
      case 1:
        return priceTier1;
      case 2:
        return priceTier2;
      case 3:
        return priceTier3;
      case 4:
        return priceTier4;
      case 5:
        return priceTier5;
      case 6:
        return priceTier6;
      case 7:
        return priceTier7;
      case 8:
        return priceTier8;
      case 9:
        return priceTier9;
      case 10:
        return priceTier10;
      default:
        return null;
    }
  }
}

class InventoryBulkUpsertError {
  InventoryBulkUpsertError({
    required this.inputIndex,
    required this.productName,
    required this.message,
  });

  final int inputIndex;
  final String productName;
  final String message;
}

class InventoryBulkUpsertResult {
  InventoryBulkUpsertResult({
    required this.inserted,
    required this.updated,
    required this.errors,
  });

  final int inserted;
  final int updated;
  final List<InventoryBulkUpsertError> errors;

  int get total => inserted + updated;
  bool get hasErrors => errors.isNotEmpty;
}

class InventoryRepository {
  InventoryRepository(this._client);

  final SupabaseClient _client;

  /// Inventario en memoria: tras la primera carga solo baja lo que cambió
  /// (ver [IncrementalRows]).
  final IncrementalRows _catalog = IncrementalRows('products');

  static const _imageBucket = 'product_images';

  /// Sube una imagen al bucket `product_images` y devuelve el URL público.
  /// El path se construye como `<branch_id>/<timestamp>-<random>.<ext>`.
  Future<String> uploadProductImage({
    required Uint8List bytes,
    required String extension,
  }) async {
    final branchId = await _currentBranchId() ?? 'no-branch';
    final timestamp = DateTime.now().millisecondsSinceEpoch;
    final rand = (timestamp % 1000000).toRadixString(36);
    final path = '$branchId/$timestamp-$rand.$extension';

    final storage = _client.storage.from(_imageBucket);
    await storage.uploadBinary(
      path,
      bytes,
      fileOptions: FileOptions(
        upsert: false,
        contentType: _contentTypeFor(extension),
      ),
    );
    return storage.getPublicUrl(path);
  }

  String _contentTypeFor(String extension) {
    switch (extension.toLowerCase()) {
      case 'png':
        return 'image/png';
      case 'webp':
        return 'image/webp';
      case 'gif':
        return 'image/gif';
      default:
        return 'image/jpeg';
    }
  }

  Future<List<InventoryCategory>> fetchCategories() async {
    final branchId = await _currentBranchId();
    if (branchId == null) return const [];

    final rows = await _client
        .from('product_categories')
        .select('id, name, color_hex, icon_name, sort_order, parent_id')
        .eq('branch_id', branchId)
        .eq('is_active', true)
        .order('sort_order')
        .order('name');

    return rows
        .map(
          (item) =>
              InventoryCategory.fromMap(Map<String, dynamic>.from(item as Map)),
        )
        .toList(growable: false);
  }

  /// Crea una nueva categoría de producto en la sucursal actual.
  Future<InventoryCategory> createCategory(String name) async {
    final branchId = await _currentBranchId();
    if (branchId == null) {
      throw Exception('No hay sucursal asignada para este usuario.');
    }
    final trimmed = name.trim();
    if (trimmed.isEmpty) {
      throw Exception('El nombre de la categoría es requerido.');
    }
    final row = await _client
        .from('product_categories')
        .insert({
          'branch_id': branchId,
          'name': trimmed,
          'is_active': true,
        })
        .select('id, name, color_hex, icon_name, sort_order, parent_id')
        .single();
    return InventoryCategory.fromMap(Map<String, dynamic>.from(row));
  }

  /// Renombra una categoría existente.
  Future<void> updateCategoryName({
    required String categoryId,
    required String newName,
  }) async {
    final branchId = await _currentBranchId();
    if (branchId == null) {
      throw Exception('No hay sucursal asignada para este usuario.');
    }
    final trimmed = newName.trim();
    if (trimmed.isEmpty) {
      throw Exception('El nombre de la categoría es requerido.');
    }
    await _client
        .from('product_categories')
        .update({'name': trimmed})
        .eq('id', categoryId)
        .eq('branch_id', branchId);
  }

  /// Borra una categoría. Si tiene productos vinculados, la DB la bloquea
  /// con FK violation (23503) — el caller puede caer a soft-delete con
  /// `setCategoryActive(false)`.
  Future<void> deleteCategory(String categoryId) async {
    final branchId = await _currentBranchId();
    if (branchId == null) {
      throw Exception('No hay sucursal asignada para este usuario.');
    }
    await _client
        .from('product_categories')
        .delete()
        .eq('id', categoryId)
        .eq('branch_id', branchId);
  }

  /// Soft-delete: marca la categoría como inactiva. Útil cuando deleteCategory
  /// falla por FK (la categoría tiene productos vinculados).
  Future<void> setCategoryActive({
    required String categoryId,
    required bool isActive,
  }) async {
    final branchId = await _currentBranchId();
    if (branchId == null) {
      throw Exception('No hay sucursal asignada para este usuario.');
    }
    await _client
        .from('product_categories')
        .update({'is_active': isActive})
        .eq('id', categoryId)
        .eq('branch_id', branchId);
  }

  Future<List<InventoryProduct>> fetchProducts() async {
    final branchId = await _currentBranchId();
    if (branchId == null) return const [];

    final categories = await fetchCategories();
    final categoryNames = <String, String>{
      for (final category in categories) category.id: category.name,
    };

    const columns =
        'id, name, sku, barcode, category_id, unit, sale_unit, cost, price, '
        'tax_rate, stock, min_stock, is_active, '
        'internal_code, brand, model, image_url, notes, '
        'is_service, is_tax_exempt, price_includes_tax, itbis_mode, '
        'track_inventory, size_label, variant_name, purchase_unit, '
        'reorder_level, max_stock, allow_negative_stock, '
        'price_tier_1, price_tier_2, price_tier_3, price_tier_4, '
        'price_tier_5, price_tier_6, price_tier_7, price_tier_8, '
        'price_tier_9, price_tier_10, imeis, imei_on_purchase, '
        'archived_at, updated_at';
    final rows = await _catalog.load(
      scope: branchId,
      fetchAll: () => fetchAllById(
        () => _client
            .from('products')
            .select(columns)
            .eq('branch_id', branchId)
            // Los archivados ("eliminados" con historial) no se listan.
            .isFilter('archived_at', null),
      ),
      // Con los archivados: tienen que llegar para sacarlos de la lista.
      fetchChanged: (since) => fetchAllById(
        () => _client
            .from('products')
            .select(columns)
            .eq('branch_id', branchId)
            .gte('updated_at', since.toUtc().toIso8601String()),
      ),
      keep: (row) => row['archived_at'] == null,
    );

    final products = rows
        .map((item) => InventoryProduct.fromMap(item, categoryNames))
        .toList(growable: false);
    products.sort((a, b) => compareNamesLikeCatalog(a.name, b.name));
    return products;
  }

  Stream<List<InventoryProduct>> productsStream(Map<String, String> categoryNames) async* {
    final branchId = await _currentBranchId();
    if (branchId == null) {
      yield const [];
      return;
    }

    yield* _client
        .from('products')
        .stream(primaryKey: ['id'])
        .eq('branch_id', branchId)
        .map((rows) {
          final list = rows.map((item) {
            return InventoryProduct.fromMap(
              Map<String, dynamic>.from(item),
              categoryNames,
            );
          }).toList();
          list.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
          return list;
        });
  }

  /// Crea o actualiza el producto y devuelve su id. El POS lo usa para meter
  /// al carrito el producto que se acaba de crear dentro de la venta.
  ///
  /// El stock NUNCA se escribe directo: si [InventoryProductInput.applyStock],
  /// la diferencia entra como ajuste (`inventory_movements`, con el usuario),
  /// igual que "Ajustar stock", y queda en el historial del producto. Antes
  /// guardar el formulario reponía el stock que había al abrirlo aunque en
  /// el medio se hubiera vendido. Los IMEIs solo se escriben con
  /// [InventoryProductInput.applyImeis], por lo mismo (un IMEI vendido
  /// volvía a quedar disponible).
  Future<String> saveProduct(InventoryProductInput input) async {
    final branchId = await _currentBranchId();
    if (branchId == null) {
      throw Exception('No hay sucursal asignada para este usuario.');
    }

    final payload = _buildProductPayload(input)..remove('stock');
    if (!input.applyImeis) payload.remove('imeis');
    final wantsStock = input.applyStock && !input.isService;

    if (input.id == null) {
      payload['branch_id'] = branchId;
      payload['stock'] = 0;
      payload['imeis'] ??= const <String>[];
      final row = await _client
          .from('products')
          .insert(payload)
          .select('id')
          .single();
      final id = (row['id'] ?? '').toString();
      if (wantsStock && input.stock != 0) {
        await adjustStock(
          productId: id,
          currentStock: 0,
          newStock: input.stock,
          reason: 'Stock inicial',
        );
      }
      return id;
    }

    await _client
        .from('products')
        .update(payload)
        .eq('id', input.id!)
        .eq('branch_id', branchId);
    if (wantsStock) {
      // Contra el stock de AHORA, no el de cuando se abrió el formulario.
      final current = await _client
          .from('products')
          .select('stock')
          .eq('id', input.id!)
          .eq('branch_id', branchId)
          .single();
      await adjustStock(
        productId: input.id!,
        currentStock: _toDouble(current['stock']),
        newStock: input.stock,
        reason: 'Edición del producto',
      );
    }
    return input.id!;
  }

  /// Registra un ajuste manual de inventario para llevar el stock del producto
  /// a [newStock]. Inserta en `inventory_movements`; el trigger del backend
  /// recalcula `products.stock`. Devuelve el delta aplicado (positivo o
  /// negativo). Si no hay diferencia, no inserta nada.
  Future<double> adjustStock({
    required String productId,
    required double currentStock,
    required double newStock,
    String? reason,
    String? notes,
  }) async {
    final branchId = await _currentBranchId();
    if (branchId == null) {
      throw Exception('No hay sucursal asignada para este usuario.');
    }
    final delta = double.parse((newStock - currentStock).toStringAsFixed(3));
    if (delta == 0) return 0;
    String? clean(String? v) =>
        (v == null || v.trim().isEmpty) ? null : v.trim();
    await _client.from('inventory_movements').insert({
      'branch_id': branchId,
      'product_id': productId,
      'movement_type': delta > 0 ? 'adjustment_in' : 'adjustment_out',
      'quantity': delta.abs(),
      'reason': clean(reason),
      'notes': clean(notes),
      'recorded_by': _client.auth.currentUser?.id,
    });
    return delta;
  }

  /// Columnas del archivo de importación → columnas de `products` que se
  /// escriben al ACTUALIZAR un producto existente. Lo que no está acá no se
  /// toca nunca desde un archivo: `price_includes_tax` (antes se pisaba con el
  /// default global y cambiaba el sentido de todos los precios), los niveles
  /// de precio 4 a 10 (el archivo no los trae y quedaban en null), la unidad
  /// de compra y los IMEIs. `stock` va aparte: se ajusta con un movimiento.
  static const _importUpdateColumns = <String, List<String>>{
    'sku': ['sku'],
    'nombre': ['name'],
    'codigo_barras': ['barcode'],
    'codigo_interno': ['internal_code'],
    'categoria': ['category_id'],
    'marca': ['brand'],
    'modelo': ['model'],
    'unidad': ['unit', 'sale_unit'],
    'costo': ['cost'],
    'precio': ['price'],
    'precio_2': ['price_tier_1'],
    'precio_3': ['price_tier_2'],
    'precio_4': ['price_tier_3'],
    'itbis_porcentaje': ['tax_rate'],
    'exento_itbis': ['is_tax_exempt'],
    'stock_minimo': ['min_stock'],
    'nivel_reorden': ['reorder_level'],
    'stock_maximo': ['max_stock'],
    'rastrear_inventario': ['track_inventory'],
    'permite_negativo': ['allow_negative_stock'],
    'es_servicio': ['is_service'],
    'activo': ['is_active'],
    'talla': ['size_label'],
    'variante': ['variant_name'],
    'imagen_url': ['image_url'],
    'notas': ['notes'],
  };

  /// Crea o actualiza productos desde el archivo de inventario.
  ///
  /// Un producto que ya existe se reconoce, en este orden, por: `id` (lo trae
  /// el archivo exportado), SKU, código de barras y, como último recurso, el
  /// nombre exacto. Antes solo se miraba el SKU, así que todo producto sin SKU
  /// se volvía a crear en cada re-importación y el inventario quedaba
  /// duplicado.
  ///
  /// [columns]: encabezados que trae el archivo. Al actualizar solo se
  /// escriben esas columnas; `null` = todas las del archivo estándar. El stock
  /// no se pisa: la diferencia se registra como ajuste en
  /// `inventory_movements`, igual que el ajuste manual, y queda en el kardex.
  Future<InventoryBulkUpsertResult> bulkUpsertProducts(
    List<InventoryProductInput> inputs, {
    Set<String>? columns,
  }) async {
    final branchId = await _currentBranchId();
    if (branchId == null) {
      throw Exception('No hay sucursal asignada para este usuario.');
    }

    final index = await _fetchImportIndex(branchId);
    final present = columns ?? {..._importUpdateColumns.keys, 'stock'};
    final updateColumns = <String>{
      for (final header in present) ...?_importUpdateColumns[header],
    };
    final updateStock = present.contains('stock');
    final userId = _client.auth.currentUser?.id;

    var inserted = 0;
    var updated = 0;
    final errors = <InventoryBulkUpsertError>[];

    for (var i = 0; i < inputs.length; i++) {
      final input = inputs[i];
      try {
        final match = index.resolve(
          id: input.id,
          sku: input.sku,
          barcode: input.barcode,
          name: input.name,
        );
        if (match.ambiguous > 1) {
          throw Exception(
            'Hay ${match.ambiguous} productos llamados "${input.name.trim()}" '
            'y la fila no trae id, SKU ni código de barras para saber cuál es. '
            'Exporta el inventario otra vez (el archivo nuevo trae la columna '
            '"id") o ponle SKU a la fila.',
          );
        }

        final payload = _buildProductPayload(input);
        // El import no maneja IMEIs: no tocar la columna para no borrarlos,
        // ni apagar el "pedir IMEI en la compra" de los productos existentes.
        payload.remove('imeis');
        payload.remove('imei_on_purchase');

        final existing = match.product;
        if (existing == null) {
          payload['branch_id'] = branchId;
          final row = await _client
              .from('products')
              .insert(payload)
              .select('id')
              .single();
          // Registrarlo ya: si el mismo producto aparece dos veces en el
          // archivo, la segunda fila lo actualiza en vez de crearlo otra vez.
          index.add(
            ImportedProductRef(
              id: row['id'].toString(),
              name: input.name,
              sku: input.sku,
              barcode: input.barcode,
              stock: input.stock,
            ),
          );
          inserted++;
          continue;
        }

        final changes = <String, dynamic>{
          for (final column in updateColumns)
            if (payload.containsKey(column)) column: payload[column],
        };
        if (changes.isNotEmpty) {
          await _client
              .from('products')
              .update(changes)
              .eq('id', existing.id)
              .eq('branch_id', branchId);
        }

        if (updateStock) {
          final delta =
              double.parse((input.stock - existing.stock).toStringAsFixed(3));
          if (delta != 0) {
            // El trigger de inventory_movements suma/resta sobre
            // products.stock, así que el stock final queda en lo que dice el
            // archivo y el ajuste aparece en el historial del producto.
            await _client.from('inventory_movements').insert({
              'branch_id': branchId,
              'product_id': existing.id,
              'movement_type': delta > 0 ? 'adjustment_in' : 'adjustment_out',
              'quantity': delta.abs(),
              'reason': 'Importación de inventario',
              'reference_type': 'inventory_import',
              'notes': 'Stock ajustado de ${_fmtQty(existing.stock)} a '
                  '${_fmtQty(input.stock)} al subir el archivo.',
              'recorded_by': userId,
            });
            existing.stock = input.stock;
          }
        }
        updated++;
      } catch (error) {
        errors.add(
          InventoryBulkUpsertError(
            inputIndex: i,
            productName: input.name,
            message: error.toString().replaceFirst('Exception: ', ''),
          ),
        );
      }
    }

    return InventoryBulkUpsertResult(
      inserted: inserted,
      updated: updated,
      errors: errors,
    );
  }

  static String _fmtQty(double v) =>
      v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(3);

  /// Todos los productos de la sucursal (id, llaves y stock) para reconocer
  /// las filas del archivo. Paginado: con miles de productos una sola
  /// consulta se corta en el tope de 1000 filas y el resto se tomaría por
  /// nuevo.
  Future<InventoryImportIndex> _fetchImportIndex(String branchId) async {
    const pageSize = 1000;
    final index = InventoryImportIndex();
    var from = 0;
    while (true) {
      final page = await _client
          .from('products')
          .select('id, name, sku, barcode, stock')
          .eq('branch_id', branchId)
          // Un archivado ya no es "el mismo producto": su código quedó libre
          // y la fila del archivo crea uno nuevo en vez de revivirlo.
          .isFilter('archived_at', null)
          .order('id')
          .range(from, from + pageSize - 1);
      if (page.isEmpty) break;
      for (final raw in page) {
        final row = Map<String, dynamic>.from(raw as Map);
        index.add(
          ImportedProductRef(
            id: row['id'].toString(),
            name: (row['name'] ?? '').toString(),
            sku: row['sku']?.toString(),
            barcode: row['barcode']?.toString(),
            stock: (row['stock'] as num?)?.toDouble() ?? 0,
          ),
        );
      }
      from += page.length;
      if (page.length < pageSize) break;
    }
    return index;
  }

  Map<String, dynamic> _buildProductPayload(InventoryProductInput input) {
    final unitValue = input.unit.trim().isEmpty ? 'unidad' : input.unit.trim();
    return <String, dynamic>{
      'name': input.name.trim(),
      'sku': _nullIfEmpty(input.sku),
      'barcode': _nullIfEmpty(input.barcode),
      'category_id': _nullIfEmpty(input.categoryId),
      'unit': unitValue,
      'sale_unit': unitValue,
      'purchase_unit': _nullIfEmpty(input.purchaseUnit) ?? unitValue,
      'cost': input.cost,
      'price': input.price,
      'tax_rate': input.taxRate,
      'stock': input.stock,
      'min_stock': input.minStock,
      'reorder_level': input.reorderLevel,
      'max_stock': input.maxStock,
      'allow_negative_stock': input.allowNegativeStock,
      'is_active': input.isActive,
      'internal_code': _nullIfEmpty(input.internalCode),
      'brand': _nullIfEmpty(input.brand),
      'model': _nullIfEmpty(input.model),
      'size_label': _nullIfEmpty(input.sizeLabel),
      'variant_name': _nullIfEmpty(input.variantName),
      'image_url': _nullIfEmpty(input.imageUrl),
      'notes': _nullIfEmpty(input.notes),
      'is_service': input.isService,
      'is_tax_exempt': input.isTaxExempt,
      'price_includes_tax': input.priceIncludesTax,
      if (input.itbisMode != null) 'itbis_mode': input.itbisMode,
      'track_inventory': input.trackInventory,
      'imeis': input.imeis,
      'imei_on_purchase': input.imeiOnPurchase,
      'price_tier_1': input.priceTier1 ?? input.price,
      'price_tier_2': input.priceTier2,
      'price_tier_3': input.priceTier3,
      'price_tier_4': input.priceTier4,
      'price_tier_5': input.priceTier5,
      'price_tier_6': input.priceTier6,
      'price_tier_7': input.priceTier7,
      'price_tier_8': input.priceTier8,
      'price_tier_9': input.priceTier9,
      'price_tier_10': input.priceTier10,
    };
  }

  Future<void> setProductActive({
    required String productId,
    required bool isActive,
  }) async {
    final branchId = await _currentBranchId();
    if (branchId == null) {
      throw Exception('No hay sucursal asignada para este usuario.');
    }

    await _client
        .from('products')
        .update({'is_active': isActive})
        .eq('id', productId)
        .eq('branch_id', branchId);
  }

  /// "Elimina" el producto. Si nunca se usó, se borra de verdad. Si tiene
  /// ventas, compras, cotizaciones, devoluciones o movimientos, la base no
  /// deja borrarlo (FK RESTRICT → 23503) y se ARCHIVA: sale del inventario,
  /// del POS y de los reportes de stock, pero queda para las facturas y
  /// reportes viejos, y sus códigos quedan libres (migración 117).
  Future<ProductRemoval> removeProduct(String productId) async {
    final branchId = await _currentBranchId();
    if (branchId == null) {
      throw Exception('No hay sucursal asignada para este usuario.');
    }

    try {
      await _client
          .from('products')
          .delete()
          .eq('id', productId)
          .eq('branch_id', branchId);
      // Un borrado no deja `updated_at` que pedir: el próximo catálogo (POS
      // e inventario) baja completo.
      IncrementalRows.markStale('products');
      return ProductRemoval.deleted;
    } on PostgrestException catch (e) {
      if (e.code != '23503') rethrow;
    }

    await _client
        .from('products')
        .update({
          'archived_at': DateTime.now().toUtc().toIso8601String(),
          'is_active': false,
        })
        .eq('id', productId)
        .eq('branch_id', branchId);
    return ProductRemoval.archived;
  }

  /// Historial unificado de movimientos de un producto:
  ///   - Ventas (sale_items) → salida
  ///   - Compras (purchase_items) → entrada
  ///   - Movimientos manuales (inventory_movements) → según tipo
  ///   - Devoluciones (return_items) → entrada
  ///   - Anulaciones (venta `voided`) → la venta sale y el stock vuelve
  ///
  /// Cada venta, anulación y devolución lleva el cliente ("Genérico" si no
  /// tenía), cada compra su proveedor y cada ajuste/merma/traslado el usuario
  /// que lo registró.
  ///
  /// Trae el historial completo (paginado, hasta [_historyMaxRows] filas por
  /// fuente): el filtro por fecha del diálogo y el PDF tienen que llegar a
  /// movimientos viejos, y la columna Stock se reconstruye hacia atrás desde
  /// el stock actual, así que no puede faltar ningún movimiento reciente.
  Future<List<ProductMovementEntry>> fetchProductHistory(
    String productId,
  ) async {
    final branchId = await _currentBranchId();
    if (branchId == null) return const [];

    final entries = <ProductMovementEntry>[];

    // Ventas
    final saleItems = await _fetchPaged(
      (from, to) => _client
          .from('sale_items')
          .select(
            'quantity, line_total, created_at, sale_id, '
            'sales(sale_number, sale_date, status, client_id, updated_at)',
          )
          .eq('branch_id', branchId)
          .eq('product_id', productId)
          .order('created_at', ascending: false)
          .order('id')
          .range(from, to),
    );

    // Los nombres se buscan aparte y en bloque: los FK de clientes y
    // proveedores son compuestos (id, branch_id) y no conviene embeberlos.
    final saleClientIds = <String>{};
    for (final raw in saleItems) {
      final sale = (raw as Map)['sales'];
      final clientId = sale is Map ? sale['client_id']?.toString() : null;
      if (clientId != null && clientId.isNotEmpty) saleClientIds.add(clientId);
    }

    final pendingSales = <({Map<String, dynamic> row, Map? sale})>[];
    for (final raw in saleItems) {
      final row = Map<String, dynamic>.from(raw as Map);
      final sale = row['sales'];
      pendingSales.add((row: row, sale: sale is Map ? sale : null));
    }

    // Compras
    final purchaseItems = await _fetchPaged(
      (from, to) => _client
          .from('purchase_items')
          .select(
            'quantity, line_total, created_at, purchase_id, '
            'purchases(purchase_number, purchase_date, status, supplier_id)',
          )
          .eq('branch_id', branchId)
          .eq('product_id', productId)
          .order('created_at', ascending: false)
          .order('id')
          .range(from, to),
    );

    // Devoluciones
    final returnItems = await _fetchPaged(
      (from, to) => _client
          .from('return_items')
          .select(
            'quantity, line_total, created_at, return_id, '
            'returns(return_number, return_date, client_id)',
          )
          .eq('branch_id', branchId)
          .eq('product_id', productId)
          .order('created_at', ascending: false)
          .order('id')
          .range(from, to),
    );

    final supplierIds = <String>{};
    for (final raw in purchaseItems) {
      final purchase = (raw as Map)['purchases'];
      final id = purchase is Map ? purchase['supplier_id']?.toString() : null;
      if (id != null && id.isNotEmpty) supplierIds.add(id);
    }
    final clientIds = {...saleClientIds};
    for (final raw in returnItems) {
      final ret = (raw as Map)['returns'];
      final id = ret is Map ? ret['client_id']?.toString() : null;
      if (id != null && id.isNotEmpty) clientIds.add(id);
    }

    final clientNames = <String, String>{};
    if (clientIds.isNotEmpty) {
      final rows = await _client
          .from('clients')
          .select('id, full_name')
          .inFilter('id', clientIds.toList());
      for (final raw in rows) {
        final m = raw as Map;
        clientNames[m['id'].toString()] = (m['full_name'] ?? '').toString();
      }
    }
    final supplierNames = <String, String>{};
    if (supplierIds.isNotEmpty) {
      final rows = await _client
          .from('suppliers')
          .select('id, legal_name')
          .inFilter('id', supplierIds.toList());
      for (final raw in rows) {
        final m = raw as Map;
        supplierNames[m['id'].toString()] = (m['legal_name'] ?? '').toString();
      }
    }

    String clientOf(dynamic id) {
      final name = clientNames[id?.toString()]?.trim();
      return name == null || name.isEmpty ? 'Genérico' : name;
    }

    for (final item in pendingSales) {
      final row = item.row;
      final sale = item.sale;
      final saleStatus = (sale?['status'] ?? '').toString();
      final saleId = row['sale_id']?.toString();
      final reference = sale?['sale_number']?.toString();
      final party = clientOf(sale?['client_id']);
      final quantity = _toDouble(row['quantity']);
      final amount = _toDouble(row['line_total']);
      entries.add(ProductMovementEntry(
        when: DateTime.tryParse(
              (sale?['sale_date'] ?? row['created_at'] ?? '').toString(),
            ) ??
            DateTime.now(),
        kind: ProductMovementKind.sale,
        quantity: -quantity,
        amount: amount,
        reference: reference,
        party: party,
        documentId: saleId,
        document: ProductMovementDocument.sale,
      ));
      // Anulada: la venta descontó y la anulación devolvió el stock (migración
      // 88 conserva las líneas). Se muestran los dos movimientos para que la
      // columna Stock siga cuadrando. `sales` no guarda la fecha de anulación;
      // la más cercana es `updated_at`, que el RPC toca al anular.
      if (saleStatus == 'voided') {
        entries.add(ProductMovementEntry(
          when: DateTime.tryParse((sale?['updated_at'] ?? '').toString()) ??
              DateTime.now(),
          kind: ProductMovementKind.voidIn,
          quantity: quantity,
          amount: amount,
          reference: reference,
          party: party,
          documentId: saleId,
          document: ProductMovementDocument.sale,
        ));
      }
    }

    for (final raw in purchaseItems) {
      final row = Map<String, dynamic>.from(raw as Map);
      final purchase = row['purchases'];
      final pStatus = purchase is Map
          ? (purchase['status'] ?? '').toString()
          : '';
      if (pStatus == 'cancelled') continue;
      entries.add(ProductMovementEntry(
        when: DateTime.tryParse(
              purchase is Map
                  ? (purchase['purchase_date'] ?? row['created_at'])
                      .toString()
                  : row['created_at']?.toString() ?? '',
            ) ??
            DateTime.now(),
        kind: ProductMovementKind.purchase,
        quantity: _toDouble(row['quantity']),
        amount: _toDouble(row['line_total']),
        reference: purchase is Map
            ? purchase['purchase_number']?.toString()
            : null,
        party: purchase is Map
            ? _nullIfEmpty(
                supplierNames[purchase['supplier_id']?.toString()],
              )
            : null,
        documentId: row['purchase_id']?.toString(),
        document: ProductMovementDocument.purchase,
      ));
    }

    // Movimientos manuales (mermas/ajustes/traslados)
    final movements = await _fetchPaged(
      (from, to) => _client
          .from('inventory_movements')
          .select(
            'quantity, unit_cost, occurred_at, movement_type, reason, notes, '
            'recorded_by, created_by',
          )
          .eq('branch_id', branchId)
          .eq('product_id', productId)
          .order('occurred_at', ascending: false)
          .order('id')
          .range(from, to),
    );

    // Quién hizo cada ajuste. `recorded_by` lo pone la app; `created_by` (el
    // trigger de auditoría) cubre los que se insertaron sin él.
    String? userIdOf(Map row) =>
        _nullIfEmpty(row['recorded_by']?.toString()) ??
        _nullIfEmpty(row['created_by']?.toString());
    final userIds = <String>{
      for (final row in movements) ?userIdOf(row),
    };
    final userNames = <String, String>{};
    if (userIds.isNotEmpty) {
      final rows = await _client
          .from('profiles')
          .select('id, full_name, email')
          .inFilter('id', userIds.toList());
      for (final raw in rows) {
        final m = raw as Map;
        final name = _nullIfEmpty(m['full_name']?.toString()) ??
            _nullIfEmpty(m['email']?.toString());
        if (name != null) userNames[m['id'].toString()] = name;
      }
    }

    for (final raw in movements) {
      final row = Map<String, dynamic>.from(raw as Map);
      final type = (row['movement_type'] ?? '').toString();
      final qty = _toDouble(row['quantity']);
      final cost = _toDouble(row['unit_cost']);
      final isPositive = const {
        'adjustment_in',
        'transfer_in',
        'opening',
        'recount',
      }.contains(type);
      entries.add(ProductMovementEntry(
        when: DateTime.tryParse(row['occurred_at']?.toString() ?? '') ??
            DateTime.now(),
        kind: _movementKindFromType(type),
        quantity: isPositive ? qty : -qty,
        amount: qty * cost,
        movementType: type,
        // Antes se mostraba `reason ?? notes`: como el ajuste siempre trae
        // motivo ("Conteo físico"), la nota que escribía el usuario nunca
        // aparecía.
        reason: _nullIfEmpty(row['reason']?.toString()),
        notes: _nullIfEmpty(row['notes']?.toString()),
        recordedBy: userNames[userIdOf(row)],
      ));
    }

    for (final raw in returnItems) {
      final row = Map<String, dynamic>.from(raw as Map);
      final ret = row['returns'];
      entries.add(ProductMovementEntry(
        when: DateTime.tryParse(
              ret is Map
                  ? (ret['return_date'] ?? row['created_at']).toString()
                  : row['created_at']?.toString() ?? '',
            ) ??
            DateTime.now(),
        kind: ProductMovementKind.returnIn,
        quantity: _toDouble(row['quantity']),
        amount: _toDouble(row['line_total']),
        reference:
            ret is Map ? ret['return_number']?.toString() : null,
        party: clientOf(ret is Map ? ret['client_id'] : null),
        documentId: row['return_id']?.toString(),
        document: ProductMovementDocument.saleReturn,
      ));
    }

    entries.sort((a, b) => b.when.compareTo(a.when));
    return entries;
  }

  /// Tope de filas por fuente del historial: protege el diálogo de un
  /// producto con decenas de miles de líneas.
  static const _historyMaxRows = 10000;

  /// Trae todas las filas de una consulta en páginas de 1000 (el tope de
  /// PostgREST), hasta [_historyMaxRows]. [page] arma la consulta del rango
  /// pedido y debe ordenar por una llave única para no saltar filas.
  Future<List<Map<String, dynamic>>> _fetchPaged(
    Future<List<Map<String, dynamic>>> Function(int from, int to) page,
  ) async {
    const pageSize = 1000;
    final rows = <Map<String, dynamic>>[];
    while (rows.length < _historyMaxRows) {
      final chunk = await page(rows.length, rows.length + pageSize - 1);
      rows.addAll(chunk);
      if (chunk.length < pageSize) break;
    }
    return rows;
  }

  Future<String?> _currentBranchId() async {
    final result = await _client.rpc('current_branch_id');
    if (result == null) return null;
    final value = result.toString();
    return value.isEmpty ? null : value;
  }
}

/// Qué pasó al "eliminar" un producto ([InventoryRepository.removeProduct]).
enum ProductRemoval {
  /// Nunca se usó: se borró de la base.
  deleted,

  /// Tenía historial: quedó archivado (fuera del inventario y del POS).
  archived,
}

enum ProductMovementKind {
  sale,
  purchase,
  returnIn,
  voidIn,
  waste,
  adjustmentIn,
  adjustmentOut,
  transferIn,
  transferOut,
  other;

  String get label {
    switch (this) {
      case ProductMovementKind.sale:
        return 'Venta';
      case ProductMovementKind.purchase:
        return 'Compra';
      case ProductMovementKind.returnIn:
        return 'Devolución';
      case ProductMovementKind.voidIn:
        return 'Anulación';
      case ProductMovementKind.waste:
        return 'Merma';
      case ProductMovementKind.adjustmentIn:
        return 'Ajuste +';
      case ProductMovementKind.adjustmentOut:
        return 'Ajuste -';
      case ProductMovementKind.transferIn:
        return 'Traslado entrada';
      case ProductMovementKind.transferOut:
        return 'Traslado salida';
      case ProductMovementKind.other:
        return 'Otro';
    }
  }
}

ProductMovementKind _movementKindFromType(String type) {
  switch (type) {
    case 'waste':
    case 'breakage':
    case 'expired':
    case 'kitchen_return':
      return ProductMovementKind.waste;
    case 'adjustment_in':
    case 'opening':
    case 'recount':
      return ProductMovementKind.adjustmentIn;
    case 'adjustment_out':
      return ProductMovementKind.adjustmentOut;
    case 'transfer_in':
      return ProductMovementKind.transferIn;
    case 'transfer_out':
      return ProductMovementKind.transferOut;
    default:
      return ProductMovementKind.other;
  }
}

/// Nombre legible de `inventory_movements.movement_type`.
String _movementTypeLabel(String type) {
  switch (type) {
    case 'adjustment_in':
      return 'Ajuste de entrada';
    case 'adjustment_out':
      return 'Ajuste de salida';
    case 'opening':
      return 'Inventario inicial';
    case 'recount':
      return 'Reconteo';
    case 'waste':
      return 'Merma';
    case 'breakage':
      return 'Rotura';
    case 'expired':
      return 'Producto vencido';
    case 'kitchen_return':
      return 'Devolución de cocina';
    case 'transfer_in':
      return 'Traslado (entrada)';
    case 'transfer_out':
      return 'Traslado (salida)';
    default:
      return type;
  }
}

/// Documento que se abre con el ojito del historial.
enum ProductMovementDocument { sale, saleReturn, purchase }

class ProductMovementEntry {
  ProductMovementEntry({
    required this.when,
    required this.kind,
    required this.quantity,
    required this.amount,
    this.reference,
    this.reason,
    this.notes,
    this.party,
    this.documentId,
    this.document,
    this.movementType,
    this.recordedBy,
  });

  final DateTime when;
  final ProductMovementKind kind;

  /// Cantidad con signo: positivo = entrada, negativo = salida.
  final double quantity;
  final double amount;

  /// Número del documento (FA-000110, compra, devolución).
  final String? reference;

  /// Motivo del ajuste ("Conteo físico") y la nota que escribió el usuario.
  final String? reason;
  final String? notes;

  /// Cliente (venta, anulación, devolución) o proveedor (compra).
  final String? party;

  /// Id del documento de origen y su tipo, para abrir la factura. Null en
  /// movimientos manuales (ajustes, mermas, traslados).
  final String? documentId;
  final ProductMovementDocument? document;

  /// `inventory_movements.movement_type` crudo. Solo en movimientos manuales.
  final String? movementType;

  /// Nombre de quien registró el movimiento manual.
  final String? recordedBy;

  bool get isIncoming => quantity > 0;

  /// Ajuste, merma o traslado (sale de `inventory_movements`).
  bool get isManual => movementType != null;

  /// "Ajuste de entrada", "Merma"... o la etiqueta corta en documentos.
  String get typeLabel =>
      movementType == null ? kind.label : _movementTypeLabel(movementType!);

  /// Costo unitario con que se valoró el movimiento manual.
  double get unitCost => quantity == 0 ? 0 : amount / quantity.abs();

  /// Motivo y nota juntos, para la línea en cursiva del historial.
  String? get remarks {
    final parts = [reason, notes].whereType<String>().toList();
    return parts.isEmpty ? null : parts.join(' · ');
  }
}

/// Un movimiento con el stock que quedó después de aplicarlo.
class ProductMovementLine {
  const ProductMovementLine(this.entry, this.stockAfter);

  final ProductMovementEntry entry;
  final double stockAfter;

  double get stockBefore => stockAfter - entry.quantity;
}

/// Reconstruye la columna Stock caminando hacia atrás desde [currentStock].
/// [entries] viene del más nuevo al más viejo, como lo devuelve
/// `fetchProductHistory`.
List<ProductMovementLine> productMovementLines(
  List<ProductMovementEntry> entries,
  double currentStock,
) {
  var stock = currentStock;
  final lines = <ProductMovementLine>[];
  for (final entry in entries) {
    lines.add(ProductMovementLine(entry, stock));
    stock -= entry.quantity;
  }
  return lines;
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
