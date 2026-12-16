-- ============================================================================
-- Migración 122 — El reporte de comisión lee la configuración de SU empresa
-- ============================================================================
-- Caso (16 dic 2026): Configuración › Empleado con tasa 3% "Sobre margen de
-- ganancia", y el reporte "Comisión" decía "0% sobre Precio de venta".
--
-- `report_commission` leía la tasa y el método de `app_settings where id = 1`
-- (de cuando había una sola empresa). Cada negocio tiene su fila: ahora se
-- toma la de la empresa dueña de la sucursal del reporte. El cálculo (sobre
-- precio de venta / margen de ganancia / total de ventas) no cambia.
--
-- BASE COMPARTIDA con shop-plus: no se copia la función; se parchea la viva
-- por texto (solo esa lectura), misma firma. Si no encuentra el texto, avisa
-- y no toca nada. Idempotente.
-- ============================================================================

do $$
declare
  v_oid    oid := 'public.report_commission(date, date, uuid)'::regprocedure;
  v_def    text := pg_get_functiondef(v_oid);
  v_old    text := '    from public.app_settings where id = 1;';
  v_new    text := concat_ws(E'\n',
                     '    from public.app_settings s',
                     '   where s.company_id = (',
                     '     select b.company_id from public.branches b where b.id = v_branch_id',
                     '   )',
                     '   order by s.id',
                     '   limit 1;');
begin
  if position('where s.company_id = (' in v_def) > 0 then
    raise notice 'report_commission ya lee la configuración de su empresa.';
    return;
  end if;
  if (length(v_def) - length(replace(v_def, v_old, ''))) / length(v_old) <> 1 then
    raise exception 'report_commission cambió: no se encontró una sola vez la lectura de app_settings id = 1. No se tocó.';
  end if;

  v_def := replace(v_def, v_old, v_new);
  v_def := replace(
    v_def,
    '-- Lee tasa y método desde app_settings (singleton id=1).',
    '-- Tasa y método de la empresa dueña de la sucursal (migración 122).'
  );
  execute v_def;
end $$;
