-- ============================================================================
-- Migración 128 — Editar venta contaba el stock DOS veces
-- ============================================================================
-- Encontrado el 21 dic 2026 probando la 127 contra el esquema real de prod:
-- `edit_sale_transactional` ajusta el stock a mano Y el disparador
-- `trg_sale_items_stock` (AFTER INSERT/UPDATE/DELETE en sale_items) también:
--   1) suma a mano lo vendido antes   +  el DELETE de las líneas lo suma otra vez
--   4) resta a mano lo vendido ahora  +  el INSERT de las líneas lo resta otra vez
-- Una línea que no cambia queda igual (+2q −2q), pero lo que cambia cuenta
-- doble: agregar 2 unidades descuenta 4, quitar una línea devuelve el doble.
-- Además, la validación de "No permitir venta sin stock" leía el stock ya
-- devuelto dos veces y dejaba pasar ventas sin existencia.
--
-- Arreglo: quitar los pasos 1 y 4 manuales; el disparador hace los dos (es
-- el mismo camino que la venta normal y la anulación). Parche por texto
-- sobre la definición viva, misma firma (la función es compartida con
-- shop-plus, que tiene el mismo problema). Idempotente: si ya no están los
-- pasos manuales no hace nada; si el texto cambió, no toca nada y avisa.
--
-- No corrige el stock que ya quedó mal por ediciones pasadas.
-- ============================================================================

begin;

do $migration$
declare
  v_oid  oid := 'public.edit_sale_transactional(uuid,jsonb,uuid,boolean,text,boolean,boolean)'::regprocedure;
  v_def  text;
  v_new  text;
  v_step1 constant text :=
'  -- 1) Restaurar stock de los items viejos.
  update public.products p
  set stock = round(
    (coalesce(p.stock, 0) + si.quantity)::numeric(14, 3),
    3
  )
  from public.sale_items si
  where si.sale_id = p_sale_id
    and p.id = si.product_id
    and p.branch_id = v_branch_id
    and coalesce(p.is_service, false) = false
    and coalesce(p.track_inventory, true) = true;
';
  v_step4 constant text :=
'  -- 4) Aplicar el nuevo stock (deducir cantidad nueva).
  update public.products p
  set stock = round(
    (coalesce(p.stock, 0) - tei.quantity)::numeric(14, 3),
    3
  )
  from tmp_edit_items_imeis tei
  where p.id = tei.product_id
    and p.branch_id = v_branch_id
    and coalesce(p.is_service, false) = false
    and coalesce(p.track_inventory, true) = true;
';
begin
  v_def := pg_get_functiondef(v_oid);

  if position('migración 128' in v_def) > 0 then
    raise notice '128: edit_sale_transactional ya estaba corregida.';
    return;
  end if;
  if position(v_step1 in v_def) = 0 or position(v_step4 in v_def) = 0 then
    raise exception '128: el texto de edit_sale_transactional cambió; revisar a mano.';
  end if;

  v_new := replace(v_def, v_step1,
'  -- 1) (migración 128) El stock de los items viejos lo devuelve el
  --    disparador trg_sale_items_stock al borrarlos en el paso 2.
');
  v_new := replace(v_new, v_step4,
'  -- 4) (migración 128) El stock nuevo lo descuenta el disparador
  --    trg_sale_items_stock al insertar los items en el paso 5.
');
  execute v_new;
end;
$migration$;

commit;

notify pgrst, 'reload schema';
