-- ============================================================================
-- Migración 114 — Recargo por pago con tarjeta
-- ============================================================================
-- Pedido del dueño (8 dic 2026): algunos negocios cobran un % extra cuando el
-- cliente paga con tarjeta. Configuración → Ventas → Métodos de pago:
-- "Recargo por pago con tarjeta (%)". 0 = apagado (de fábrica).
--
-- Cómo se cobra: el POS agrega a la venta una línea "Recargo por uso de
-- tarjeta" por el % de lo que se paga con tarjeta. Al ser una línea más, el
-- recargo entra al total, al NCF, al ITBIS, al 607, a la caja (como pago con
-- tarjeta) y a los reportes de artículos sin tocar ningún RPC de venta.
--
-- La línea necesita un producto real de la sucursal. Esta migración NO lo crea
-- en masa: `ensure_card_surcharge_product()` lo busca por SKU
-- (RECARGO-TARJETA) o lo crea la primera vez que una caja cobra con recargo,
-- así también lo tienen las sucursales nuevas. Se crea como servicio, sin
-- inventario, ITBIS 18% INCLUIDO en el precio (el recargo es parte del precio
-- de venta; incluido = el cliente paga exactamente el %). El dueño puede
-- cambiarle el nombre o el ITBIS en Inventario; el SKU es lo que lo identifica.
--
-- BASE COMPARTIDA con shop-plus: columna nueva y función nueva, nombres que
-- shop-plus no usa. No reemplaza ninguna función existente.
--
-- Idempotente: se puede correr varias veces.
-- ============================================================================

begin;

-- 1. Configuración por empresa ------------------------------------------------
alter table public.app_settings
  add column if not exists card_surcharge_rate numeric(5,2) not null default 0;

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'app_settings_card_surcharge_rate_check'
  ) then
    alter table public.app_settings
      add constraint app_settings_card_surcharge_rate_check
      check (card_surcharge_rate >= 0 and card_surcharge_rate <= 100);
  end if;
end $$;

-- 2. Producto del recargo, uno por sucursal ----------------------------------
-- SECURITY DEFINER: lo llama el cajero al cobrar, y el cajero no puede crear
-- productos. Solo toca el producto con SKU RECARGO-TARJETA de su sucursal.
create or replace function public.ensure_card_surcharge_product()
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_branch_id uuid := public.current_branch_id();
  v_product public.products;
begin
  if auth.uid() is null then
    raise exception 'Sesión inválida. Inicia sesión de nuevo.'
      using errcode = '28000';
  end if;
  if v_branch_id is null then
    raise exception 'No hay sucursal asignada para este usuario.'
      using errcode = '22023';
  end if;
  if not public.has_branch_access(v_branch_id) then
    raise exception 'No tienes acceso a la sucursal actual.'
      using errcode = '42501';
  end if;
  if not public.can_operate_pos() then
    raise exception 'Tu rol no puede operar el POS.'
      using errcode = '42501';
  end if;

  select * into v_product
    from public.products
   where branch_id = v_branch_id and sku = 'RECARGO-TARJETA'
   limit 1;

  if not found then
    begin
      insert into public.products (
        branch_id, sku, name, description, price, cost, tax_rate,
        price_includes_tax, is_tax_exempt, is_service, track_inventory,
        allow_negative_stock, itbis_mode, is_active
      ) values (
        v_branch_id, 'RECARGO-TARJETA', 'Recargo por uso de tarjeta',
        'Lo agrega el POS cuando se cobra con tarjeta (Configuración → '
          || 'Métodos de pago). No se vende a mano.',
        0, 0, 18, true, false, true, false, true, 'regular', true
      )
      returning * into v_product;
    exception
      when unique_violation then
        -- Otra caja lo creó en este mismo instante.
        select * into v_product
          from public.products
         where branch_id = v_branch_id and sku = 'RECARGO-TARJETA'
         limit 1;
    end;
  elsif not v_product.is_active
        or not v_product.is_service
        or v_product.track_inventory
        or not v_product.price_includes_tax then
    -- Lo que el POS necesita para cobrar el recargo exacto:
    --   · activo y sin inventario, o el cobro lo rechaza ("inactivo",
    --     "Stock insuficiente"). Para apagar el recargo se pone el % en 0;
    --   · ITBIS incluido: con el ITBIS encima, el 5% se volvería 5.9% y los
    --     pagos que arma el POS no cubrirían el total.
    -- La tasa de ITBIS (18, 0, exento) sí la decide el dueño.
    update public.products
       set is_active = true,
           is_service = true,
           track_inventory = false,
           price_includes_tax = true
     where id = v_product.id
    returning * into v_product;
  end if;

  return to_jsonb(v_product);
end;
$$;

revoke all on function public.ensure_card_surcharge_product() from public;
grant execute on function public.ensure_card_surcharge_product() to authenticated;

commit;

notify pgrst, 'reload schema';
