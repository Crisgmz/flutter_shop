-- ============================================================================
-- Migración 115 — Recargo por pago con tarjeta SIN ITBIS
-- ============================================================================
-- Decisión del dueño (8 dic 2026), al pasar el recargo a su propia fila
-- "Recargo Tarjeta" debajo del subtotal de la factura: el recargo NO lleva
-- ITBIS. Así la fila muestra el % completo (1,000 al 5% → 50.00) y el ITBIS de
-- la factura no cambia. Con la 114 iba con ITBIS 18% incluido y la fila
-- mostraba solo la base (42.37).
--
--   1. Pone exentos los productos RECARGO-TARJETA que ya existen.
--   2. `ensure_card_surcharge_product()` los crea exentos de aquí en adelante.
--
-- Las ventas ya cobradas con recargo NO se tocan: son comprobantes emitidos.
-- El dueño todavía puede cambiar el ITBIS del producto en Inventario; la
-- función no se lo vuelve a quitar.
--
-- Requiere la 114. Función propia, no compartida con shop-plus.
-- Idempotente: se puede correr varias veces.
-- ============================================================================

begin;

-- 1. Los que ya existen -------------------------------------------------------
-- itbis_mode 'regular': en Norma 07-2007 el disparador de la 109 le vuelve a
-- poner tasa 1.80.
update public.products
   set tax_rate = 0,
       is_tax_exempt = true,
       itbis_mode = 'regular'
 where sku = 'RECARGO-TARJETA'
   and (tax_rate <> 0 or not is_tax_exempt or itbis_mode <> 'regular');

-- 2. Los que se creen de aquí en adelante -------------------------------------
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
      -- CAMBIO (migración 115): exento de ITBIS (tax_rate 0 + is_tax_exempt).
      insert into public.products (
        branch_id, sku, name, description, price, cost, tax_rate,
        price_includes_tax, is_tax_exempt, is_service, track_inventory,
        allow_negative_stock, itbis_mode, is_active
      ) values (
        v_branch_id, 'RECARGO-TARJETA', 'Recargo por uso de tarjeta',
        'Lo agrega el POS cuando se cobra con tarjeta (Configuración → '
          || 'Métodos de pago). No se vende a mano.',
        0, 0, 0, true, true, true, false, true, 'regular', true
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
    --   · ITBIS incluido: si el dueño le pone ITBIS, con el impuesto encima
    --     el 5% se volvería 5.9% y los pagos que arma el POS no cubrirían el
    --     total.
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
