-- ============================================================================
-- Migración 113 — Nombre de los compañeros para el cajero (caja compartida)
-- ============================================================================
-- 8 dic 2026. Con dos cajeros en la misma caja (TERRAZA PROLONGACION 27:
-- cajera1 y cajera2), una sesión la abre una y la puede trabajar y cerrar la
-- otra. La pantalla de Caja ahora muestra, también al cajero, quién abrió,
-- quién cerró y cuánto vendió cada uno.
--
-- La RLS de `profiles` solo deja al cajero leer su propio perfil (el admin
-- lee los de su empresa), así que sus compañeros salían como "Cajero". Esta
-- función devuelve SOLO id y nombre de empleados de la empresa del usuario
-- (current_company_id), y solo si quien llama pertenece a ella. Sin correo,
-- teléfono ni rol.
--
-- BASE COMPARTIDA con shop-plus: función nueva, no toca nada existente. La
-- app funciona sin ella (cae a `profiles`): se puede correr antes o después
-- del deploy. Idempotente.
-- ============================================================================

create or replace function public.staff_display_names(p_user_ids uuid[])
returns table (id uuid, full_name text)
language sql
stable
security definer
set search_path = public
as $$
  select p.id, p.full_name
    from public.profiles p
   where p.id = any(p_user_ids)
     -- El empleado es (o fue) de la empresa del que pregunta: los cierres
     -- viejos de un cajero ya desactivado también deben llevar su nombre.
     and exists (
       select 1
         from public.users_branches ub
         join public.branches b on b.id = ub.branch_id
        where ub.user_id = p.id
          and b.company_id = public.current_company_id()
     )
     -- Y el que pregunta trabaja activo en esa empresa.
     and exists (
       select 1
         from public.users_branches me
         join public.branches b on b.id = me.branch_id
        where me.user_id = auth.uid()
          and me.is_active
          and b.company_id = public.current_company_id()
     );
$$;

revoke all on function public.staff_display_names(uuid[]) from public, anon;
grant execute on function public.staff_display_names(uuid[]) to authenticated;

notify pgrst, 'reload schema';

-- Comprobar (como cajero, desde la app): la columna "Cajero" de "Sesiones
-- recientes" muestra el nombre del compañero en vez de "Cajero".
-- Revertir: drop function public.staff_display_names(uuid[]);
