-- ============================================================================
-- Migración 129 — Notas de crédito: anular venta (B04 a pedido, E34 sola) y
-- asignar la B04 que le faltó a una devolución
-- ============================================================================
-- Pedidos del dueño (23 dic 2026):
-- A) Al anular una venta
--   · electrónica (E31/E32): que salga la nota de crédito E34. Eso ya lo hace
--     el disparador de la migración 107 (`tg_sales_void_issue_credit_notes`
--     → fn_issue_credit_note) cuando la e-CF fue aceptada; faltaba que la app
--     supiera el resultado para decirlo.
--   · con NCF de papel B01 (y B14/B15): que pregunte si se emite la nota de
--     crédito B04. Si la factura ya se le entregó al cliente, el anulado del
--     608 no basta: se reversa con una B04 que la modifica.
-- B) Una devolución de factura con NCF que quedó sin B04 (no había secuencia,
--    o se hizo antes de la migración 124): asignársela desde el historial.
--
-- `fn_issue_b04(...)` (interna): toma el próximo B04 de la sucursal y
--   registra el comprobante que modifica el NCF dado. Sin secuencia B04 lanza
--   el aviso (P0001) y no queda nada a medias. La usan A y B.
--
-- `void_sale_with_credit_note(p_sale_id, p_issue_credit_note)`:
--   1. Anula con `void_sale_with_stock_return` (permiso sales.void, stock,
--      IMEIs, pagos; la E34 la saca el disparador).
--   2. Con p_issue_credit_note y NCF serie B: B04 por anulación (código 1),
--      anotada en la venta. Sin secuencia no se anula nada.
--   3. Devuelve qué nota quedó (B04 o E34) o por qué no hay E34.
--   El monto descuenta lo que ya rebajaron las devoluciones con B04 de esa
--   venta (no se acredita dos veces).
--
-- `assign_return_credit_note(p_return_id)` (admin o supervisor, como editar
--   devoluciones): B04 por corrección de montos (código 3) con los montos y
--   la FECHA de la devolución, igual que si hubiera salido al procesarla
--   (migración 124). Solo cambia receipt_type/ncf/ncf_modificado/
--   fiscal_document_id de la devolución: no dispara el saldo a favor.
--
-- 607: la venta anulada CON B04 sigue en el mes de la factura (era una venta
-- válida) y la B04 va en el mes de la anulación con su NCF modificado. Sin
-- B04, la anulada sigue fuera, como antes. La devolución con B04 asignada
-- tarde ya la cubre la 124 (deja de salir como inconsistencia).
--
-- No cambia void_sale_with_stock_return, fn_issue_credit_note ni el
-- disparador de la 124. Funciones nuevas + columnas nuevas en sales + parche
-- por texto del 607 (compartido con shop-plus, mismo patrón que la 124).
-- Idempotente.
-- ============================================================================

begin;

-- ── 1) La venta guarda su nota de crédito por anulación ────────────────────

alter table public.sales
  add column if not exists void_credit_note_id uuid
    references public.fiscal_documents(id) on delete set null,
  add column if not exists void_credit_note_ncf text,
  add column if not exists void_credit_note_at timestamptz;

create index if not exists sales_void_credit_note_idx
  on public.sales (branch_id, void_credit_note_at)
  where void_credit_note_ncf is not null;

-- ── 2) Emitir una B04 (interna) ────────────────────────────────────────────

create or replace function public.fn_issue_b04(
  p_branch_id         uuid,
  p_sale_id           uuid,
  p_client_id         uuid,
  p_modified_ncf      text,
  p_subtotal          numeric,
  p_tax_amount        numeric,
  p_total_amount      numeric,
  p_modification_code smallint,
  p_reason            text,
  p_payload           jsonb,
  p_issued_at         timestamptz default null
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_ncf           text;
  v_seq_id        uuid;
  v_related_id    uuid;
  v_doc_id        uuid;
  v_cust_name     text;
  v_cust_doc_type text;
  v_cust_doc      text;
  v_cust_address  text;
  v_issuer_name   text;
  v_issuer_tax_id text;
  v_issuer_addr   text;
begin
  begin
    v_ncf := public.assign_next_ncf(p_branch_id, 'credit_note'::public.receipt_type);
  exception when sqlstate 'P0001' then
    raise exception 'No hay secuencia B04 disponible. Agrégala en Configuración › NCF.'
      using errcode = 'P0001';
  end;
  if coalesce(v_ncf, '') !~ '^B04' then
    raise exception 'La secuencia de nota de crédito activa no es B04 (%). Revisa Configuración › NCF.', v_ncf
      using errcode = 'P0001';
  end if;

  select q.id into v_seq_id
    from public.ncf_sequences q
   where q.branch_id = p_branch_id
     and q.receipt_type = 'credit_note'::public.receipt_type
     and v_ncf like q.prefix || '%'
   order by q.current_number desc nulls last
   limit 1;

  select fd.id into v_related_id
    from public.fiscal_documents fd
   where fd.branch_id = p_branch_id
     and fd.ncf = p_modified_ncf
   limit 1;

  if p_client_id is not null then
    select coalesce(nullif(c.legal_name, ''), c.full_name),
           c.document_type::text, c.document_number, c.address
      into v_cust_name, v_cust_doc_type, v_cust_doc, v_cust_address
      from public.clients c
     where c.id = p_client_id
       and c.branch_id = p_branch_id;
  end if;

  -- Emisor: la empresa dueña de la sucursal (no `app_settings id = 1`).
  select coalesce(nullif(s.company_legal_name, ''), s.company_name),
         s.company_tax_id, s.company_address
    into v_issuer_name, v_issuer_tax_id, v_issuer_addr
    from public.app_settings s
   where s.company_id = (
     select b.company_id from public.branches b where b.id = p_branch_id
   )
   order by s.id
   limit 1;

  insert into public.fiscal_documents (
    branch_id, sale_id, client_id, ncf_sequence_id, receipt_type,
    ncf, sequence_number, fiscal_status, issued_at,
    customer_name, customer_document_type, customer_document_number,
    customer_address, issuer_name, issuer_tax_id, issuer_address,
    subtotal, tax_amount, total_amount,
    related_document_id, modification_code, modification_reason, payload
  ) values (
    p_branch_id, p_sale_id, p_client_id, v_seq_id,
    'credit_note'::public.receipt_type,
    v_ncf, nullif(regexp_replace(substr(v_ncf, 4), '\D', '', 'g'), '')::bigint,
    'pending'::public.dgii_status,
    coalesce(p_issued_at, timezone('utc', now())),
    v_cust_name, v_cust_doc_type, v_cust_doc,
    v_cust_address, v_issuer_name, v_issuer_tax_id, v_issuer_addr,
    p_subtotal, p_tax_amount, p_total_amount,
    v_related_id, p_modification_code, p_reason,
    coalesce(p_payload, '{}'::jsonb)
      || jsonb_build_object('ncf_modificado', p_modified_ncf)
  )
  returning id into v_doc_id;

  return jsonb_build_object('ncf', v_ncf, 'fiscal_document_id', v_doc_id);
end;
$$;

revoke all on function public.fn_issue_b04(uuid, uuid, uuid, text, numeric, numeric, numeric, smallint, text, jsonb, timestamptz)
  from public, anon, authenticated;

-- ── 3) Anular con nota de crédito ──────────────────────────────────────────

create or replace function public.void_sale_with_credit_note(
  p_sale_id           uuid,
  p_issue_credit_note boolean default false
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_sale          record;
  v_orig_id       uuid;
  v_note          record;
  v_e34           jsonb;
  v_b04           jsonb;
  v_ret_subtotal  numeric(14,2);
  v_ret_tax       numeric(14,2);
  v_ret_total     numeric(14,2);
  v_total         numeric(14,2);
  v_reason        text;
begin
  if auth.uid() is null then
    raise exception 'Sesión inválida.' using errcode = '28000';
  end if;

  select s.id, s.branch_id, s.sale_number, s.ncf, s.client_id,
         s.subtotal, s.tax_amount, s.total_amount
    into v_sale
    from public.sales s
   where s.id = p_sale_id
   for update;
  if not found then
    raise exception 'Venta no encontrada.' using errcode = '22023';
  end if;
  if not public.has_branch_access(v_sale.branch_id) then
    raise exception 'Sin acceso a esta venta.' using errcode = '42501';
  end if;
  if p_issue_credit_note
     and coalesce(v_sale.ncf, '') !~ '^B(01|02|14|15|16)' then
    raise exception 'Esta venta no tiene NCF serie B: no lleva nota de crédito B04.'
      using errcode = '22023';
  end if;

  v_reason := 'Anulación de la venta ' || coalesce(v_sale.sale_number, '');

  -- Permiso, stock, IMEIs, pagos y estado. Una e-CF aceptada saca su E34
  -- aquí mismo (disparador de la migración 107).
  perform public.void_sale_with_stock_return(p_sale_id);

  -- ── Electrónica: qué pasó con la E34 ──
  if coalesce(v_sale.ncf, '') like 'E%' then
    select fd.id into v_orig_id
      from public.fiscal_documents fd
     where fd.branch_id = v_sale.branch_id
       and fd.ncf = v_sale.ncf
     limit 1;
    if v_orig_id is null then
      v_e34 := jsonb_build_object('status', 'not_found');
    else
      select cn.id, cn.ncf into v_note
        from public.fiscal_documents cn
       where cn.related_document_id = v_orig_id
         and cn.receipt_type::text = 'credit_note'
         and cn.fiscal_status::text <> 'voided'
       order by cn.created_at desc
       limit 1;
      if found then
        v_e34 := jsonb_build_object('status', 'issued', 'ncf', v_note.ncf,
                                    'credit_note_id', v_note.id);
      else
        -- No salió: se pregunta por qué (idempotente; si ahora sí puede,
        -- la emite).
        v_e34 := public.fn_issue_credit_note(v_orig_id, v_reason, 1::smallint);
      end if;
    end if;
    return jsonb_build_object(
      'sale_id', p_sale_id,
      'sale_number', v_sale.sale_number,
      'credit_note', jsonb_build_object('kind', 'E34') || v_e34
    );
  end if;

  if not p_issue_credit_note then
    return jsonb_build_object('sale_id', p_sale_id,
                              'sale_number', v_sale.sale_number);
  end if;

  -- ── Papel: nota de crédito B04 ──
  -- Lo que ya rebajaron las devoluciones con B04 de esta venta no se
  -- acredita otra vez.
  select coalesce(sum(r.subtotal), 0), coalesce(sum(r.tax_amount), 0),
         coalesce(sum(r.total_amount), 0)
    into v_ret_subtotal, v_ret_tax, v_ret_total
    from public.returns r
   where r.original_sale_id = p_sale_id
     and r.branch_id = v_sale.branch_id
     and r.ncf is not null;
  v_total := coalesce(v_sale.total_amount, 0) - v_ret_total;
  if v_total <= 0.005 then
    raise exception 'Las devoluciones de esta venta ya tienen nota de crédito por el total: anúlala sin nota de crédito.'
      using errcode = '22023';
  end if;

  -- 1 = anulación (DGII).
  v_b04 := public.fn_issue_b04(
    v_sale.branch_id, p_sale_id, v_sale.client_id, v_sale.ncf,
    coalesce(v_sale.subtotal, 0) - v_ret_subtotal,
    coalesce(v_sale.tax_amount, 0) - v_ret_tax,
    v_total,
    1::smallint, v_reason,
    jsonb_build_object('origin', 'void', 'sale_id', p_sale_id,
                       'sale_number', v_sale.sale_number)
  );

  update public.sales
     set void_credit_note_id = (v_b04 ->> 'fiscal_document_id')::uuid,
         void_credit_note_ncf = v_b04 ->> 'ncf',
         void_credit_note_at = timezone('utc', now())
   where id = p_sale_id;

  return jsonb_build_object(
    'sale_id', p_sale_id,
    'sale_number', v_sale.sale_number,
    'credit_note', jsonb_build_object(
      'kind', 'B04',
      'status', 'issued',
      'ncf', v_b04 ->> 'ncf',
      'credit_note_id', v_b04 ->> 'fiscal_document_id',
      'ncf_modificado', v_sale.ncf,
      'total_amount', v_total
    )
  );
end;
$$;

revoke all on function public.void_sale_with_credit_note(uuid, boolean) from public, anon;
grant execute on function public.void_sale_with_credit_note(uuid, boolean) to authenticated;

-- ── 4) Asignar la B04 que le faltó a una devolución ────────────────────────

create or replace function public.assign_return_credit_note(p_return_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_ret     record;
  v_sale    record;
  v_b04     jsonb;
begin
  if auth.uid() is null then
    raise exception 'Sesión inválida.' using errcode = '28000';
  end if;
  if not public.is_admin()
     and public.current_user_role() is distinct from 'supervisor'::public.app_role then
    raise exception 'Solo admin o supervisor pueden asignar comprobantes a devoluciones.'
      using errcode = '42501';
  end if;

  select r.id, r.branch_id, r.return_number, r.return_date, r.client_id,
         r.original_sale_id, r.ncf, r.subtotal, r.tax_amount, r.total_amount
    into v_ret
    from public.returns r
   where r.id = p_return_id
   for update;
  if not found then
    raise exception 'Devolución no encontrada.' using errcode = '22023';
  end if;
  if not public.has_branch_access(v_ret.branch_id) then
    raise exception 'No tienes acceso a la sucursal de esta devolución.'
      using errcode = '42501';
  end if;
  if v_ret.ncf is not null then
    raise exception 'La devolución % ya tiene el comprobante %.',
      v_ret.return_number, v_ret.ncf using errcode = '22023';
  end if;
  if v_ret.original_sale_id is null then
    raise exception 'La devolución % no está ligada a una factura: no hay NCF que modificar.',
      v_ret.return_number using errcode = '22023';
  end if;

  select s.sale_number, s.ncf, s.client_id into v_sale
    from public.sales s
   where s.id = v_ret.original_sale_id
     and s.branch_id = v_ret.branch_id;
  if coalesce(v_sale.ncf, '') !~ '^B(01|02|14|15|16)' then
    raise exception 'La factura % no tiene NCF de papel (B01/B02…): la devolución no lleva B04.',
      coalesce(v_sale.sale_number, '') using errcode = '22023';
  end if;
  if coalesce(v_ret.total_amount, 0) <= 0 then
    raise exception 'La devolución % no tiene monto.', v_ret.return_number
      using errcode = '22023';
  end if;

  -- 3 = corrección de montos (DGII), con la fecha de la devolución: igual
  -- que si hubiera salido al procesarla (migración 124).
  v_b04 := public.fn_issue_b04(
    v_ret.branch_id, v_ret.original_sale_id,
    coalesce(v_ret.client_id, v_sale.client_id), v_sale.ncf,
    v_ret.subtotal, v_ret.tax_amount, v_ret.total_amount,
    3::smallint, 'Devolución ' || coalesce(v_ret.return_number, ''),
    jsonb_build_object('return_id', v_ret.id,
                       'return_number', v_ret.return_number,
                       'origin', 'assigned_later'),
    coalesce(v_ret.return_date, timezone('utc', now()))
  );

  -- Solo columnas fiscales: ni el disparador de la 124 ni el del saldo a
  -- favor miran estas.
  update public.returns
     set receipt_type = 'credit_note'::public.receipt_type,
         ncf = v_b04 ->> 'ncf',
         ncf_modificado = v_sale.ncf,
         fiscal_document_id = (v_b04 ->> 'fiscal_document_id')::uuid
   where id = p_return_id;

  return jsonb_build_object(
    'return_id', p_return_id,
    'return_number', v_ret.return_number,
    'ncf', v_b04 ->> 'ncf',
    'ncf_modificado', v_sale.ncf,
    'sale_number', v_sale.sale_number
  );
end;
$$;

revoke all on function public.assign_return_credit_note(uuid) from public, anon;
grant execute on function public.assign_return_credit_note(uuid) to authenticated;

-- ── 5) 607: anulada con B04 + la B04 ───────────────────────────────────────

do $patch$
declare
  v_oid oid := 'public.dgii_607_data(integer,integer,uuid)'::regprocedure;
  v_def text;
  v_status_old constant text :=
'      s.status,
      c.document_number as client_doc,';
  v_status_new constant text :=
'      -- Migración 129: la anulada con B04 cuenta como la venta que fue.
      case when s.status = ''voided''::public.sale_status
           then ''completed''::public.sale_status
           else s.status end as status,
      c.document_number as client_doc,';
  v_where_old constant text :=
'      and s.status in (''completed''::public.sale_status,
                       ''credit''::public.sale_status)';
  v_where_new constant text :=
'      and (s.status in (''completed''::public.sale_status,
                        ''credit''::public.sale_status)
           -- Migración 129: la factura anulada con B04 sigue en su mes; la
           -- B04 la rebaja en el de la anulación.
           or s.void_credit_note_ncf is not null)';
  v_end_old constant text := '  ) classified;';
  v_end_new constant text :=
'    -- Migración 129: notas de crédito B04 por anulación, en el mes de la
    -- anulación y con el NCF que modifican.
    union all
    select
      coalesce(fd.id, s.id),
      s.branch_id,
      s.void_credit_note_at,
      s.sale_number,
      s.void_credit_note_ncf,
      s.ncf,
      ''credit_note''::public.receipt_type,
      s.client_id,
      coalesce(fd.subtotal, s.subtotal),
      coalesce(fd.tax_amount, s.tax_amount),
      coalesce(fd.total_amount, s.total_amount),
      coalesce(fd.total_amount, s.total_amount),
      0::numeric,
      ''completed''::public.sale_status,
      c.document_number,
      c.document_type,
      c.full_name,
      case s.receipt_type
        when ''consumer_final'' then ''02''
        when ''fiscal_credit''  then ''01''
        when ''governmental''   then ''06''
        when ''special''        then ''03''
        when ''export''         then ''04''
        else ''02''
      end,
      public.is_valid_ncf(s.void_credit_note_ncf),
      ''NCF de nota de crédito inválido''
    from public.sales s
    left join public.fiscal_documents fd
      on fd.id = s.void_credit_note_id
    left join public.clients c
      on c.id = s.client_id and c.branch_id = s.branch_id
    where s.branch_id = v_branch_id
      and s.void_credit_note_ncf is not null
      and extract(year from s.void_credit_note_at) = p_year
      and extract(month from s.void_credit_note_at) = p_month
  ) classified;';
begin
  v_def := pg_get_functiondef(v_oid);
  if position('void_credit_note_ncf' in v_def) > 0 then
    raise notice '129: dgii_607_data ya estaba parcheada.';
    return;
  end if;
  if position(v_status_old in v_def) = 0
     or position(v_where_old in v_def) = 0
     or position(v_end_old in v_def) = 0 then
    raise exception '129: el texto de dgii_607_data cambió; revisar a mano.';
  end if;
  v_def := replace(v_def, v_status_old, v_status_new);
  v_def := replace(v_def, v_where_old, v_where_new);
  v_def := replace(v_def, v_end_old, v_end_new);
  execute v_def;
end;
$patch$;

commit;

notify pgrst, 'reload schema';
