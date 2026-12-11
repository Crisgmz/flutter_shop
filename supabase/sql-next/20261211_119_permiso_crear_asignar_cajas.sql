-- ============================================================================
-- Migración 119 — Permiso "Crear y asignar cajas"
-- ============================================================================
-- Pedido del dueño (11 dic 2026): en Ventas, junto a "Nueva caja", un botón
-- "Asignar caja"; las dos cosas con permiso. De fábrica solo el admin; el
-- dueño se lo puede dar a un cajero desde los permisos del usuario.
--
-- 1) Permiso nuevo `cash.registers` en el catálogo (rol admin). No se reusa
--    `cash.manage`: ese abre el módulo Caja chica.
-- 2) RLS: crear/editar cajas y dar/quitar sus usuarios lo podía SOLO admin o
--    supervisor. Ahora también quien tenga el permiso, así el que se lo den a
--    un cajero sirve de verdad y no solo muestra el botón.
--
-- BASE COMPARTIDA con shop-plus: las reglas solo SUMAN el permiso; admin y
-- supervisor siguen pudiendo igual que antes. Idempotente.
-- ============================================================================

begin;

insert into public.permissions (
  code, name, module, action_type, description, sort_order
)
values
  (
    'cash.registers',
    'Crear y asignar cajas',
    'cash',
    'manage',
    'Crear cajas registradoras y elegir qué usuarios pueden usar cada una '
    '(Ventas → Nueva caja / Asignar caja).',
    64
  )
on conflict (code) do update set
  name = excluded.name,
  module = excluded.module,
  action_type = excluded.action_type,
  description = excluded.description,
  sort_order = excluded.sort_order,
  updated_at = timezone('utc', now());

-- Solo admin (que además pasa siempre por is_admin()). `do nothing` para no
-- re-otorgar un permiso revocado a mano.
insert into public.role_permissions (role_key, permission_id, allowed)
select 'admin', p.id, true
  from public.permissions p
 where p.code = 'cash.registers'
on conflict (role_key, permission_id) do nothing;

alter policy cash_registers_insert on public.cash_registers
  with check (
    public.has_branch_access(branch_id)
    and (
      public.is_admin()
      or public.current_user_role() = 'supervisor'::public.app_role
      or public.has_permission('cash.registers', branch_id)
    )
  );

alter policy cash_registers_update on public.cash_registers
  using (
    public.has_branch_access(branch_id)
    and (
      public.is_admin()
      or public.current_user_role() = 'supervisor'::public.app_role
      or public.has_permission('cash.registers', branch_id)
    )
  )
  with check (
    public.has_branch_access(branch_id)
    and (
      public.is_admin()
      or public.current_user_role() = 'supervisor'::public.app_role
      or public.has_permission('cash.registers', branch_id)
    )
  );

alter policy cash_register_users_insert on public.cash_register_users
  with check (
    exists (
      select 1
        from public.cash_registers cr
       where cr.id = cash_register_users.cash_register_id
         and public.has_branch_access(cr.branch_id)
         and (
           public.is_admin()
           or public.current_user_role() = 'supervisor'::public.app_role
           or public.has_permission('cash.registers', cr.branch_id)
         )
    )
  );

alter policy cash_register_users_delete on public.cash_register_users
  using (
    exists (
      select 1
        from public.cash_registers cr
       where cr.id = cash_register_users.cash_register_id
         and public.has_branch_access(cr.branch_id)
         and (
           public.is_admin()
           or public.current_user_role() = 'supervisor'::public.app_role
           or public.has_permission('cash.registers', cr.branch_id)
         )
    )
  );

commit;

notify pgrst, 'reload schema';
