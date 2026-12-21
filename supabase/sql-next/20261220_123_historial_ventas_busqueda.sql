-- ============================================================================
-- Migración 123 — Búsqueda del historial de ventas sin timeout
-- ============================================================================
-- Caso (19 dic 2026, PROLICOR): Historial de ventas → buscar "023168" =
-- "canceling statement due to statement timeout" (57014).
--
-- Mismo problema que la 121, ahora con la búsqueda parcial: con la RLS de
-- `sales` / `returns`, `ilike` (no leakproof) no puede correr antes del
-- chequeo de acceso, así que se llamaba `has_branch_access` por cada venta de
-- la sucursal. Medido en prod (solo lectura), "023168" en PROLICOR:
-- 4.1 s por la vista con RLS, 45 ms sin la RLS por fila.
--
-- La función de la 121 recibe ahora el texto (`p_search`): número de
-- documento o NCF que lo contengan, o el IMEI exacto en las líneas de venta o
-- de devolución (índices GIN `*_imeis_gin`). Sigue revisando el acceso UNA
-- vez, con la misma regla de lectura de sales y returns.
--
-- Se borra la firma de 8 parámetros y se crea la de 9: con dos firmas,
-- PostgREST no sabría cuál llamar (PGRST203). `p_search` tiene default, así
-- que la app sin este cambio (que no lo manda) sigue funcionando igual.
-- Función nueva de la 121, no toca nada compartido con shop-plus.
-- Idempotente. Requiere la 121.
-- ============================================================================

begin;

drop function if exists public.sales_history_entries_filtered(
  uuid, text[], timestamptz, timestamptz, boolean, uuid[], integer, integer
);

create or replace function public.sales_history_entries_filtered(
  p_branch_id     uuid,
  p_statuses      text[]  default null,
  p_from          timestamptz default null,
  p_to            timestamptz default null,
  p_proforma_only boolean default false,
  p_session_ids   uuid[]  default null,
  p_offset        integer default 0,
  p_limit         integer default 26,
  p_search        text    default null
)
returns setof public.sales_history_entries
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_text     text := nullif(btrim(p_search), '');
  v_like     text;
  v_imei_ids uuid[];
begin
  if auth.uid() is null or not public.has_branch_access(p_branch_id) then
    raise exception 'No tienes acceso a esta sucursal.' using errcode = '42501';
  end if;

  if v_text is not null then
    -- `%` y `_` que escriba el usuario se buscan literales.
    v_like := '%' || replace(replace(replace(v_text, '\', '\\'), '%', '\%'), '_', '\_') || '%';

    -- Parece IMEI o serial (8+ letras/números) y no es un NCF: igual que la
    -- app, que antes lo resolvía con dos consultas aparte.
    if v_text ~ '^[A-Za-z0-9]{8,}$' and v_text !~* '^[BE][0-9]{10,12}$' then
      select array_agg(x.id)
        into v_imei_ids
        from (
          select si.sale_id as id
            from public.sale_items si
           where si.branch_id = p_branch_id
             and si.imeis @> array[v_text]
          union
          select ri.return_id
            from public.return_items ri
           where ri.branch_id = p_branch_id
             and ri.imeis @> array[v_text]
        ) x;
    end if;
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
       and (v_like is null
            or e.doc_number ilike v_like
            or e.ncf ilike v_like
            or e.id = any(coalesce(v_imei_ids, '{}'::uuid[])))
     order by e.doc_date desc nulls last, e.id
    offset greatest(coalesce(p_offset, 0), 0)
     limit least(greatest(coalesce(p_limit, 26), 0), 1001);
end;
$$;

revoke all on function public.sales_history_entries_filtered(
  uuid, text[], timestamptz, timestamptz, boolean, uuid[], integer, integer, text
) from public, anon;
grant execute on function public.sales_history_entries_filtered(
  uuid, text[], timestamptz, timestamptz, boolean, uuid[], integer, integer, text
) to authenticated;

commit;

notify pgrst, 'reload schema';
