-- ============================================================================
-- Migración 120 — Permiso "Hacer devoluciones"
-- ============================================================================
-- Pedido del dueño (11 dic 2026): el cajero puede hacer devoluciones en el
-- POS, pero solo si se lo dan. Hasta ahora el modo "Devolución" lo veían
-- solo admin y supervisor (por rol, sin permiso en el catálogo).
--
-- Solo agrega `sales.return` al catálogo con admin y supervisor, para que
-- nadie pierda lo que ya tenía. El dueño se lo da a un cajero desde los
-- permisos del usuario.
--
-- No toca `process_return` (compartida con shop-plus): no mira el rol, y la
-- RLS de returns/return_items ya deja insertar a quien opera el POS. El
-- permiso lo hace cumplir la app.
-- Idempotente.
-- ============================================================================

begin;

insert into public.permissions (
  code, name, module, action_type, description, sort_order
)
values
  (
    'sales.return',
    'Hacer devoluciones',
    'sales',
    'manage',
    'Usar el modo "Devolución" del punto de venta para devolver artículos '
    'de una venta.',
    25
  )
on conflict (code) do update set
  name = excluded.name,
  module = excluded.module,
  action_type = excluded.action_type,
  description = excluded.description,
  sort_order = excluded.sort_order,
  updated_at = timezone('utc', now());

-- `do nothing` para no re-otorgar un permiso revocado a mano.
insert into public.role_permissions (role_key, permission_id, allowed)
select r.role_key, p.id, true
  from public.permissions p
 cross join (values ('admin'), ('supervisor')) as r(role_key)
 where p.code = 'sales.return'
on conflict (role_key, permission_id) do nothing;

commit;

notify pgrst, 'reload schema';
