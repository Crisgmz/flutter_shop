-- ============================================================================
-- Migración 117 — Archivar productos
-- ============================================================================
-- Paso 10 del lote del cliente (11 dic 2026): "eliminar un producto aunque
-- tenga ventas".
--
-- Un producto con ventas, compras, cotizaciones, devoluciones o movimientos
-- NO se puede borrar: esas tablas lo referencian con ON DELETE RESTRICT, y
-- así debe seguir (las facturas viejas no se tocan). Hasta ahora "Eliminar"
-- caía a desactivarlo, y el producto seguía en el inventario como
-- "Inactivo": para el cliente, no se borraba.
--
-- Ahora "Eliminar" lo ARCHIVA: `archived_at` + `is_active = false`.
--   - Sale del inventario, del POS, de compras, de cotizaciones y de los
--     reportes de stock (todos filtran `is_active` o `archived_at`).
--   - Sigue en las facturas, compras y reportes viejos (la fila no se borra).
--   - Su SKU, código de barras y código interno quedan LIBRES: se puede
--     crear un producto nuevo con el mismo código. Por eso los tres índices
--     únicos pasan a ignorar los archivados.
--
-- Base compartida con shop-plus: la columna es nueva y opcional, y shop-plus
-- nunca archiva, así que para él los índices se comportan igual que antes.
-- Ninguna función de la base usa `on conflict` sobre estos índices
-- (verificado en prod el 10 dic 2026).
--
-- Correr ANTES de desplegar la app: el inventario filtra por `archived_at`.
-- Idempotente: se puede correr varias veces.
-- ============================================================================

begin;

alter table public.products
  add column if not exists archived_at timestamptz;

comment on column public.products.archived_at is
  'Cuándo se "eliminó" el producto desde la app. Archivado = fuera del '
  'inventario y del POS, pero se conserva para el historial. Sus códigos '
  'quedan libres para otro producto.';

drop index if exists public.products_sku_unique;
create unique index products_sku_unique
  on public.products (branch_id, sku)
  where sku is not null and archived_at is null;

drop index if exists public.products_barcode_unique;
create unique index products_barcode_unique
  on public.products (branch_id, barcode)
  where barcode is not null and archived_at is null;

drop index if exists public.products_internal_code_unique;
create unique index products_internal_code_unique
  on public.products (branch_id, internal_code)
  where internal_code is not null and archived_at is null;

commit;

notify pgrst, 'reload schema';
