-- ============================================================================
-- Migración 125 — "ITBIS incluido en el precio" por defecto
-- ============================================================================
-- Pedido del dueño (21 dic 2026): el producto nuevo arranca en "ITBIS incluido
-- en el precio"; quien venda con ITBIS aparte lo escoge en el formulario o
-- apaga el ajuste en Configuración › Impuestos.
--
-- `app_settings.tax_default_price_includes_tax` solo decide el valor inicial
-- del formulario de producto nuevo y de la importación de inventario: los
-- productos que ya existen NO cambian (cada uno guarda su propio
-- `price_includes_tax`).
--
-- Antes: default de la columna en false; 48 de 55 empresas de prod y las 2
-- de GeotecnicaMQ en false (nunca lo tocaron: venía así).
-- Idempotente.
-- ============================================================================

begin;

alter table public.app_settings
  alter column tax_default_price_includes_tax set default true;

update public.app_settings
   set tax_default_price_includes_tax = true
 where tax_default_price_includes_tax is distinct from true;

commit;
