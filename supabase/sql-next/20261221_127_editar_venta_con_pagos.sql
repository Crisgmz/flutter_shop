-- ============================================================================
-- Migración 127 — Editar venta y su forma de cobro en un solo paso
-- ============================================================================
-- Caso (21 dic 2026): venta FA-000127 pagada con nota de crédito (800). Se le
-- agrega un producto (total 2,500) y el cliente tiene 1,500 a favor. La app
-- ya reparte: 1,500 de saldo a favor + 1,000 de diferencia en efectivo, igual
-- que al facturar. Pero guardaba en dos llamadas:
--   1. edit_sale_transactional: con UN solo pago en una venta pagada, sube
--      ese pago al total nuevo (migración 47) → la nota de crédito pedía
--      2,500 y el disparador del saldo a favor rechazaba todo.
--   2. set_sale_payments: el reparto nuevo, que nunca llegaba.
-- Además, si la 2 fallaba, la 1 ya había quedado guardada.
--
-- `edit_sale_with_payments` hace las dos en la MISMA transacción: borra los
-- pagos (set_sale_payments los reemplaza todos de todas formas), así la
-- edición no toca ninguno, y después escribe el reparto nuevo. Si algo falla,
-- no se guarda nada.
--
-- No cambia edit_sale_transactional (compartida con shop-plus) ni
-- set_sale_payments. Función nueva, idempotente.
-- ============================================================================

begin;

create or replace function public.edit_sale_with_payments(
  p_sale_id         uuid,
  p_items           jsonb,
  p_client_id       uuid default null,
  p_clear_client    boolean default false,
  p_notes           text default null,
  p_clear_notes     boolean default false,
  p_payments        jsonb default '[]'::jsonb,
  p_credit_due_days integer default null
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_branch_id uuid;
  v_edit      jsonb;
  v_pay       jsonb;
begin
  if auth.uid() is null then
    raise exception 'Sesión inválida.' using errcode = '28000';
  end if;
  -- Mismo permiso que las dos funciones de adentro (editar venta y cambiar
  -- la forma de cobro): se revisa ANTES de borrar los pagos.
  if not public.is_admin()
     and public.current_user_role() is distinct from 'supervisor'::public.app_role then
    raise exception 'Solo admin o supervisor pueden editar ventas.'
      using errcode = '42501';
  end if;

  select s.branch_id into v_branch_id
    from public.sales s
   where s.id = p_sale_id
   for update;
  if not found then
    raise exception 'Venta no encontrada.' using errcode = '22023';
  end if;
  if not public.has_branch_access(v_branch_id) then
    raise exception 'Sin acceso a esta venta.' using errcode = '42501';
  end if;

  -- Sin pagos, la edición no ajusta ninguno. Los disparadores devuelven el
  -- saldo a favor que usaban; set_sale_payments lo vuelve a tomar.
  delete from public.payments
   where sale_id = p_sale_id
     and branch_id = v_branch_id;

  v_edit := public.edit_sale_transactional(
    p_sale_id      => p_sale_id,
    p_items        => p_items,
    p_client_id    => p_client_id,
    p_clear_client => p_clear_client,
    p_notes        => p_notes,
    p_clear_notes  => p_clear_notes
  );

  v_pay := public.set_sale_payments(
    p_sale_id         => p_sale_id,
    p_payments        => coalesce(p_payments, '[]'::jsonb),
    p_credit_due_days => p_credit_due_days
  );

  -- Lo cobrado y el saldo finales son los de la forma de cobro nueva.
  return v_edit || jsonb_build_object(
    'status',      v_pay->'status',
    'paid_amount', v_pay->'paid_amount',
    'balance_due', v_pay->'balance_due',
    'due_date',    v_pay->'due_date'
  );
end;
$$;

revoke all on function public.edit_sale_with_payments(uuid, jsonb, uuid, boolean, text, boolean, jsonb, integer)
  from public, anon;
grant execute on function public.edit_sale_with_payments(uuid, jsonb, uuid, boolean, text, boolean, jsonb, integer)
  to authenticated;

commit;

notify pgrst, 'reload schema';
