-- ============================================================================
-- Migración 121 — Historial de ventas filtrado por estado, sin timeout
-- ============================================================================
-- Caso (16 dic 2026, PROLICOR): Historial de ventas → "Pendientes" =
-- "canceling statement due to statement timeout" (57014).
--
-- Con la RLS de `sales` / `returns` (`has_branch_access(branch_id)`), Postgres
-- no puede filtrar por estado antes del chequeo de acceso: `status::text`
-- (conversión de enum) no es leakproof. Para hallar la única venta pendiente
-- de PROLICOR llamaba `has_branch_access` 21,631 veces (~3 s; en BEBEDIZO,
-- 41 mil ventas). Pasa igual con "Devoluciones" y "Proformas".
--
-- Esta función revisa el acceso UNA vez y filtra sin la RLS por fila:
-- 14 ms en PROLICOR, 186 ms en BEBEDIZO (medido en prod, solo lectura).
-- La app la usa solo cuando hay filtro de estado o de proformas y no hay
-- búsqueda; lo demás sigue leyendo la vista como siempre.
--
-- La regla de acceso es la MISMA que la de lectura de sales y returns
-- (`sales_select` / `returns_select`: has_branch_access(branch_id)).
-- Función nueva, no toca nada compartido con shop-plus. Idempotente.
-- ============================================================================

create or replace function public.sales_history_entries_filtered(
  p_branch_id     uuid,
  p_statuses      text[]  default null,
  p_from          timestamptz default null,
  p_to            timestamptz default null,
  p_proforma_only boolean default false,
  p_session_ids   uuid[]  default null,
  p_offset        integer default 0,
  p_limit         integer default 26
)
returns setof public.sales_history_entries
language plpgsql
stable
security definer
set search_path = public
as $$
begin
  if auth.uid() is null or not public.has_branch_access(p_branch_id) then
    raise exception 'No tienes acceso a esta sucursal.' using errcode = '42501';
  end if;

  return query
    select e.*
      from public.sales_history_entries e
     where e.branch_id = p_branch_id
       and (p_statuses is null or e.status = any(p_statuses))
       and (p_from is null or e.doc_date >= p_from)
       and (p_to is null or e.doc_date <= p_to)
       and (not coalesce(p_proforma_only, false) or e.receipt_type = 'proforma')
       and (p_session_ids is null or e.cash_session_id = any(p_session_ids))
     order by e.doc_date desc nulls last, e.id
    offset greatest(coalesce(p_offset, 0), 0)
     limit least(greatest(coalesce(p_limit, 26), 0), 1001);
end;
$$;

revoke all on function public.sales_history_entries_filtered(
  uuid, text[], timestamptz, timestamptz, boolean, uuid[], integer, integer
) from public, anon;
grant execute on function public.sales_history_entries_filtered(
  uuid, text[], timestamptz, timestamptz, boolean, uuid[], integer, integer
) to authenticated;

notify pgrst, 'reload schema';
