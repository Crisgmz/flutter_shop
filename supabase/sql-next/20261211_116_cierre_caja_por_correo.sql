-- ============================================================================
-- Migración 116 — Cierre de caja por correo
-- ============================================================================
-- Paso 4 del lote del cliente (11 dic 2026): al cerrar una caja, el cuadre
-- completo (PDF 80mm) se manda por correo.
--
-- `app_settings.cash_closure_emails`: a quién se manda, separados por coma.
-- Vacío o null = no se manda nada. Lo edita el admin en Configuración
-- (Inventario → junto a Cajas registradoras).
--
-- Los destinatarios salen SIEMPRE de aquí: la función `send-cash-closure` no
-- acepta correos del cliente, así no sirve para mandarle correo a cualquiera.
--
-- Columna nueva y opcional: shop-plus (misma base) no la ve ni la necesita.
-- Idempotente: se puede correr varias veces.
-- ============================================================================

begin;

alter table public.app_settings
  add column if not exists cash_closure_emails text;

comment on column public.app_settings.cash_closure_emails is
  'Correos (separados por coma) que reciben el PDF de cada cierre de caja. '
  'Vacío = no se envía. Lo lee la función send-cash-closure.';

commit;

notify pgrst, 'reload schema';
