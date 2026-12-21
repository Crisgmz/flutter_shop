-- ============================================================================
-- Migración 124 — Nota de crédito B04 en las devoluciones
-- ============================================================================
-- Caso (20 dic 2026): un cliente con factura B01 necesita devolver mercancía.
-- La devolución solo tenía número interno (NC-00012); la DGII pide una Nota de
-- Crédito con NCF B04 que referencie el comprobante que modifica, y el 607 no
-- la reportaba.
--
-- 1) `returns`: receipt_type, ncf, ncf_modificado, fiscal_document_id. Mismos
--    nombres que la migración 97 de shop-plus (nunca corrida en esta base).
-- 2) Disparador: cuando `process_return` fija el total de la devolución de una
--    venta con NCF serie B (B01, B02, B14, B15, B16), toma el siguiente B04
--    de la sucursal (`assign_next_ncf`, que ya aparta la E34) y registra el
--    documento fiscal ligado al comprobante original. Sin secuencia B04 (o
--    agotada) la devolución se hace igual, sin NCF: queda con
--    receipt_type = credit_note y ncf_modificado, la app avisa y el 607 la
--    lista como inconsistencia.
-- 3) Historial: la fila de la devolución muestra su NCF (y se puede buscar).
-- 4) 607: las notas de crédito del mes con su NCF modificado.
--
-- BASE COMPARTIDA con shop-plus: NO se reemplaza `process_return` (el
-- disparador corre dentro de la misma transacción). `dgii_607_data` se
-- parchea por texto, misma firma; si no encuentra el texto, no toca nada.
-- Si algún día corre la 97 de shop-plus, su process_return también asigna
-- el B04: revisar este disparador antes.
-- Las e-CF (E31/E32 → E34) quedan fuera: necesitan emitirse por Alanube.
-- Idempotente.
-- ============================================================================

begin;

-- ── 1) Columnas ─────────────────────────────────────────────────────────────

alter table public.returns
  add column if not exists receipt_type public.receipt_type,
  add column if not exists ncf text,
  add column if not exists ncf_modificado text,
  add column if not exists fiscal_document_id uuid;

comment on column public.returns.receipt_type is
  'credit_note si la venta original tenía NCF serie B (lleva o debió llevar B04).';
comment on column public.returns.ncf is
  'NCF de la Nota de Crédito (B04). Null si la sucursal no tenía secuencia B04.';
comment on column public.returns.ncf_modificado is
  'NCF de la venta original que modifica la nota de crédito.';
comment on column public.returns.fiscal_document_id is
  'Documento fiscal (fiscal_documents) de la nota de crédito.';

create unique index if not exists returns_branch_ncf_key
  on public.returns (branch_id, ncf) where ncf is not null;

-- ── 2) Disparador ───────────────────────────────────────────────────────────

create or replace function public.tg_returns_fiscal_credit_note()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_sale_ncf      text;
  v_sale_client   uuid;
  v_client_id     uuid;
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
  -- process_return inserta la cabecera en 0 y fija los totales al final: se
  -- actúa en ese UPDATE, una sola vez.
  if new.ncf is not null
     or new.receipt_type is not null
     or new.original_sale_id is null
     or coalesce(new.total_amount, 0) <= 0 then
    return new;
  end if;

  select s.ncf, s.client_id
    into v_sale_ncf, v_sale_client
    from public.sales s
   where s.id = new.original_sale_id
     and s.branch_id = new.branch_id;

  if v_sale_ncf is null or v_sale_ncf !~ '^B(01|02|14|15|16)' then
    return new;
  end if;

  new.receipt_type := 'credit_note'::public.receipt_type;
  new.ncf_modificado := v_sale_ncf;

  begin
    v_ncf := public.assign_next_ncf(new.branch_id, 'credit_note'::public.receipt_type);
  exception when sqlstate 'P0001' then
    -- Sin secuencia B04 disponible: la devolución sigue, sin NCF.
    return new;
  end;
  new.ncf := v_ncf;

  select q.id
    into v_seq_id
    from public.ncf_sequences q
   where q.branch_id = new.branch_id
     and q.receipt_type = 'credit_note'::public.receipt_type
     and v_ncf like q.prefix || '%'
   order by q.current_number desc nulls last
   limit 1;

  select fd.id
    into v_related_id
    from public.fiscal_documents fd
   where fd.branch_id = new.branch_id
     and fd.ncf = v_sale_ncf
   limit 1;

  v_client_id := coalesce(new.client_id, v_sale_client);
  if v_client_id is not null then
    select coalesce(nullif(c.legal_name, ''), c.full_name),
           c.document_type::text,
           c.document_number,
           c.address
      into v_cust_name, v_cust_doc_type, v_cust_doc, v_cust_address
      from public.clients c
     where c.id = v_client_id
       and c.branch_id = new.branch_id;
  end if;

  -- Emisor: la empresa dueña de la sucursal (no `app_settings id = 1`).
  select coalesce(nullif(s.company_legal_name, ''), s.company_name),
         s.company_tax_id,
         s.company_address
    into v_issuer_name, v_issuer_tax_id, v_issuer_addr
    from public.app_settings s
   where s.company_id = (
     select b.company_id from public.branches b where b.id = new.branch_id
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
    new.branch_id, new.original_sale_id, v_client_id, v_seq_id,
    'credit_note'::public.receipt_type,
    v_ncf, nullif(regexp_replace(substr(v_ncf, 4), '\D', '', 'g'), '')::bigint,
    'pending'::public.dgii_status, coalesce(new.return_date, timezone('utc', now())),
    v_cust_name, v_cust_doc_type, v_cust_doc,
    v_cust_address, v_issuer_name, v_issuer_tax_id, v_issuer_addr,
    new.subtotal, new.tax_amount, new.total_amount,
    -- 3 = corrección de montos (DGII): la devolución rebaja la factura.
    v_related_id, 3, 'Devolución ' || coalesce(new.return_number, ''),
    jsonb_build_object(
      'return_id', new.id,
      'return_number', new.return_number,
      'ncf_modificado', v_sale_ncf
    )
  )
  on conflict (branch_id, ncf) do nothing
  returning id into v_doc_id;

  new.fiscal_document_id := v_doc_id;
  return new;
end;
$$;

revoke all on function public.tg_returns_fiscal_credit_note() from public, anon, authenticated;

drop trigger if exists trg_returns_fiscal_credit_note on public.returns;
create trigger trg_returns_fiscal_credit_note
  before insert or update of total_amount on public.returns
  for each row execute function public.tg_returns_fiscal_credit_note();

-- ── 3) Historial: la devolución con su NCF ──────────────────────────────────

create or replace view public.sales_history_entries
with (security_invoker = true) as
 SELECT 'sale'::text AS entry_kind,
    s.id,
    s.branch_id,
    s.sale_number AS doc_number,
    s.sale_date AS doc_date,
    s.status::text AS status,
    s.receipt_type::text AS receipt_type,
    s.ncf,
    s.subtotal,
    s.tax_amount,
    s.total_amount,
    s.paid_amount,
    s.balance_due,
    s.due_date,
    s.client_id,
    s.cashier_id,
    s.cash_session_id,
    s.notes,
    NULL::text AS refund_method
   FROM sales s
UNION ALL
 SELECT 'return'::text AS entry_kind,
    r.id,
    r.branch_id,
    r.return_number AS doc_number,
    r.return_date AS doc_date,
    'returned'::text AS status,
    NULL::text AS receipt_type,
    r.ncf,
    (- r.subtotal)::numeric(14,2) AS subtotal,
    (- r.tax_amount)::numeric(14,2) AS tax_amount,
    (- r.total_amount)::numeric(14,2) AS total_amount,
    (- r.total_amount)::numeric(14,2) AS paid_amount,
    0::numeric(14,2) AS balance_due,
    NULL::date AS due_date,
    r.client_id,
    r.cashier_id,
    r.cash_session_id,
    r.notes,
    r.refund_method
   FROM returns r;

-- ── 4) 607 con las notas de crédito ─────────────────────────────────────────

do $do$
declare
  v_oid  oid := 'public.dgii_607_data(integer, integer, uuid)'::regprocedure;
  v_def  text := pg_get_functiondef(v_oid);
  v_m1   text := $m$          'ncf_modificado', null,$m$;
  v_m2   text := $m$      s.ncf,
      s.receipt_type,$m$;
  v_m3   text := $m$      and extract(month from s.sale_date) = p_month
  ) classified;$m$;
  v_union text := $u$      and extract(month from s.sale_date) = p_month

    -- Migración 124: notas de crédito (B04) de devoluciones de ventas con NCF
    -- serie B, con el NCF que modifican y la fecha de la devolución. Sin
    -- secuencia B04 quedan sin NCF y salen como inconsistencia.
    union all
    select
      r.id,
      r.branch_id,
      r.return_date,
      r.return_number,
      r.ncf,
      r.ncf_modificado,
      r.receipt_type,
      coalesce(r.client_id, os.client_id),
      r.subtotal,
      r.tax_amount,
      r.total_amount,
      r.total_amount,
      0::numeric,
      case when os.status = 'credit'::public.sale_status
           then 'credit'::public.sale_status
           else 'completed'::public.sale_status
      end,
      c.document_number,
      c.document_type,
      c.full_name,
      case os.receipt_type
        when 'consumer_final' then '02'
        when 'fiscal_credit'  then '01'
        when 'governmental'   then '06'
        when 'special'        then '03'
        when 'export'         then '04'
        else '02'
      end,
      (r.ncf is not null and public.is_valid_ncf(r.ncf)),
      case
        when r.ncf is null then 'Nota de crédito sin NCF (falta secuencia B04)'
        else 'NCF de nota de crédito inválido'
      end
    from public.returns r
    left join public.sales os
      on os.id = r.original_sale_id and os.branch_id = r.branch_id
    left join public.clients c
      on c.id = coalesce(r.client_id, os.client_id) and c.branch_id = r.branch_id
    where r.branch_id = v_branch_id
      and r.receipt_type = 'credit_note'::public.receipt_type
      and extract(year from r.return_date) = p_year
      and extract(month from r.return_date) = p_month
  ) classified;$u$;
begin
  if position('from public.returns r' in v_def) > 0 then
    raise notice 'dgii_607_data ya incluye las notas de crédito.';
    return;
  end if;
  if (length(v_def) - length(replace(v_def, v_m1, ''))) / length(v_m1) <> 1
     or (length(v_def) - length(replace(v_def, v_m2, ''))) / length(v_m2) <> 1
     or (length(v_def) - length(replace(v_def, v_m3, ''))) / length(v_m3) <> 1 then
    raise exception 'dgii_607_data cambió: no se encontró el texto esperado. No se tocó.';
  end if;

  v_def := replace(v_def, v_m1, $r$          'ncf_modificado', ncf_modificado,$r$);
  v_def := replace(v_def, v_m2, $r$      s.ncf,
      null::text as ncf_modificado,
      s.receipt_type,$r$);
  v_def := replace(v_def, v_m3, v_union);
  execute v_def;
end;
$do$;

commit;

notify pgrst, 'reload schema';
