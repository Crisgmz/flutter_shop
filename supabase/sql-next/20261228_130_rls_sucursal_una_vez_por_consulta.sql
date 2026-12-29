-- ============================================================================
-- Migración 130 — RLS por sucursal: calcular las sucursales del usuario UNA
-- vez por consulta, no una vez por fila
-- ============================================================================
-- Caso (28 dic 2026): en horas pico, Cobros, el historial y el POS morían con
-- "canceling statement due to statement timeout" (57014; PROLICOR y otros).
--
-- Las 35 políticas SELECT `using (has_branch_access(branch_id))` llaman la
-- función en CADA fila que miran. Es SECURITY DEFINER con search_path propio,
-- así que Postgres no la puede "aplanar" y cada llamada hace su propia
-- búsqueda en users_branches + profiles. Medido en prod con un usuario real:
--   · 1,125 productos: 23 ms con la RLS contra 2.5 ms sin ella;
--   · 3,293 productos: ~55 ms por página, casi todo en la RLS.
-- En una lista de ventas o pagos de miles de filas son cientos de ms de CPU
-- por consulta, y con varias cajas a la vez la base se satura.
--
-- Ahora la política es `branch_id in (select public.user_branch_ids())`:
-- Postgres calcula la lista de sucursales una vez y cada fila solo se compara
-- contra esa lista.
--
-- Mismo resultado que antes (y para shop-plus, que comparte la base):
--   · user_branch_ids() devuelve justo las sucursales con las que
--     has_branch_access() da true: membresía activa y perfil activo.
--   · branch_id NULL: antes false, ahora NULL. Las dos niegan la fila.
--   · Sin sesión (auth.uid() NULL): lista vacía, no ve nada (igual).
-- Solo cambian las políticas SELECT cuya condición es EXACTAMENTE
-- `has_branch_access(branch_id)`. Las de escritura (insert/update/delete)
-- quedan como están: tocan una fila a la vez.
--
-- Correr a una hora sin ventas: ALTER POLICY bloquea un instante cada tabla.
-- Con lock_timeout, si una tabla está ocupada falla todo y no queda nada a
-- medias; se vuelve a correr.
--
-- Deshacer: la sección "ROLLBACK" al final (comentada).
-- ============================================================================

begin;

set local lock_timeout = '3s';

create or replace function public.user_branch_ids()
returns setof uuid
language sql
stable
security definer
set search_path = public
as $$
  select ub.branch_id
  from public.users_branches ub
  join public.profiles p on p.id = ub.user_id
  where ub.user_id = auth.uid()
    and ub.is_active
    and p.is_active;
$$;

comment on function public.user_branch_ids() is
  'Sucursales a las que el usuario actual tiene acceso (mismas reglas que '
  'has_branch_access). Para políticas RLS: branch_id in (select user_branch_ids()).';

-- Mismo permiso que has_branch_access (PUBLIC): dos de las políticas
-- (ecf_emit_outbox, fiscal_document_status_events) son para todos los roles,
-- y sin EXECUTE una consulta de `anon` daría error en vez de cero filas. Sin
-- sesión la función devuelve vacío.
grant execute on function public.user_branch_ids()
  to public, anon, authenticated, service_role;

do $$
declare
  pol record;
  n int := 0;
begin
  for pol in
    select c.relname as tbl, p.polname
    from pg_policy p
    join pg_class c on c.oid = p.polrelid
    join pg_namespace ns on ns.oid = c.relnamespace
    where ns.nspname = 'public'
      and p.polcmd = 'r'
      and pg_get_expr(p.polqual, p.polrelid) = 'has_branch_access(branch_id)'
    order by c.relname
  loop
    execute format(
      'alter policy %I on public.%I using (branch_id in (select public.user_branch_ids()))',
      pol.polname, pol.tbl
    );
    n := n + 1;
  end loop;
  raise notice 'Políticas SELECT cambiadas: %', n;
end $$;

commit;

-- ============================================================================
-- ROLLBACK (solo si hiciera falta volver atrás)
-- ============================================================================
-- begin;
-- set local lock_timeout = '3s';
-- do $$
-- declare pol record;
-- begin
--   for pol in
--     select c.relname as tbl, p.polname
--     from pg_policy p
--     join pg_class c on c.oid = p.polrelid
--     join pg_namespace ns on ns.oid = c.relnamespace
--     where ns.nspname = 'public'
--       and p.polcmd = 'r'
--       and pg_get_expr(p.polqual, p.polrelid)
--           = '(branch_id IN ( SELECT user_branch_ids() AS user_branch_ids))'
--   loop
--     execute format(
--       'alter policy %I on public.%I using (has_branch_access(branch_id))',
--       pol.polname, pol.tbl
--     );
--   end loop;
-- end $$;
-- commit;
