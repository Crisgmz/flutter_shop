-- ============================================================================
-- Migración 118 — Vendedores de la sucursal (selector del POS)
-- ============================================================================
-- Paso 5 del lote del cliente (11 dic 2026): que funcionen los ajustes de
-- Empleado "Seleccionar persona de ventas durante la venta", "Vendedor
-- requerido" y "Vendedor por defecto". 5 de 49 negocios ya los tenían
-- encendidos y no hacían nada.
--
-- El POS necesita la lista de empleados de la sucursal para elegir el
-- vendedor, pero la RLS no deja al cajero leer `profiles` ni
-- `users_branches` de sus compañeros. Esta función devuelve SOLO id y nombre
-- de los empleados activos de la sucursal actual, y solo a quien tiene acceso
-- a ella (`has_branch_access`). Sin correo, teléfono ni rol.
--
-- El vendedor elegido se guarda en `sales.seller_id` (columna que ya existía y
-- nunca se llenaba). `report_commission` ya usa coalesce(seller_id,
-- cashier_id), así que la comisión pasa a ser del vendedor.
--
-- BASE COMPARTIDA con shop-plus: función nueva, no toca nada existente.
-- Correr ANTES de desplegar la app: sin ella el selector sale vacío.
-- Idempotente.
-- ============================================================================

create or replace function public.branch_sellers()
returns table (id uuid, full_name text)
language sql
stable
security definer
set search_path = public
as $$
  select p.id, p.full_name
    from public.users_branches ub
    join public.profiles p on p.id = ub.user_id
   where ub.branch_id = public.current_branch_id()
     and ub.is_active
     and coalesce(p.is_active, true)
     and public.has_branch_access(ub.branch_id)
   order by p.full_name;
$$;

comment on function public.branch_sellers() is
  'Empleados activos de la sucursal actual (id y nombre) para elegir el '
  'vendedor en el POS. Solo para quien tiene acceso a la sucursal.';

-- Los permisos por defecto de Supabase dan EXECUTE a anon en cada función
-- nueva; `from public` no lo quita. Sin sesión no tiene nada que ver.
revoke all on function public.branch_sellers() from public, anon;
grant execute on function public.branch_sellers() to authenticated;

notify pgrst, 'reload schema';
