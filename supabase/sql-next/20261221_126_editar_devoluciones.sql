-- ============================================================================
-- Migración 126 — Editar devoluciones
-- ============================================================================
-- Caso (21 dic 2026, BEBEDIZO NC-00001): el cliente devolvió 4 productos y la
-- cajera, en vez de quitar las otras 4 líneas de la venta, les puso precio 0.
-- La nota quedó bien en dinero (16,956.66) pero entraron al inventario un
-- Royal Salute 21, un Macallan 12, un Grand Marnier y 24 sodas que nunca
-- regresaron. Las devoluciones no se podían corregir.
--
-- `edit_return_transactional(p_return_id, p_items, p_refund_method, p_notes)`
-- (solo admin o supervisor, como editar venta):
--   · p_items = las líneas que QUEDAN: [{id, quantity, unit_price, imeis}].
--     Una línea que no viene se quita. Cantidad entre 0 y lo devuelto, precio
--     mayor que 0, IMEIs solo de los que ya traía la línea. No se agregan
--     líneas nuevas (eso es otra devolución).
--   · Inventario: se borra la línea vieja y se inserta la nueva; el
--     disparador `trg_return_items_stock` resta y suma (mismo camino que
--     process_return). Los IMEIs que salen de la devolución se quitan del
--     producto: nunca regresaron.
--   · Totales con la misma fórmula de process_return (ITBIS incluido o
--     aparte según el producto).
--   · Método: Efectivo ↔ Nota de crédito. El saldo a favor lo rehace el
--     disparador de la migración 98; si el cliente ya gastó parte del saldo
--     y quedaría en negativo, no se deja.
--   · Venta original a crédito: la deuda del cliente se mueve por la
--     diferencia (process_return la rebajó por el total).
--   · Efectivo con la caja de la devolución YA CERRADA: no se deja cambiar
--     montos ni método (cambiaría un cierre pasado). Las notas sí.
--   · Nota de crédito B04 (migración 124): su documento fiscal toma los
--     montos nuevos.
--
-- Además, el disparador del B04 solo actúa cuando process_return fija el
-- total por primera vez: editar una devolución vieja de una venta con NCF le
-- habría dado un B04 con la fecha de la devolución original.
--
-- Función nueva: no toca nada compartido con shop-plus. Idempotente.
-- ============================================================================

begin;

-- ── 1) B04 solo al crear la devolución ──────────────────────────────────────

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
  -- actúa en ese UPDATE, una sola vez. Una edición posterior (el total ya
  -- era mayor que 0) no pide B04 (migración 126).
  if new.ncf is not null
     or new.receipt_type is not null
     or new.original_sale_id is null
     or coalesce(new.total_amount, 0) <= 0
     or (tg_op = 'UPDATE' and coalesce(old.total_amount, 0) > 0) then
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

-- ── 2) Editar devolución ────────────────────────────────────────────────────

create or replace function public.edit_return_transactional(
  p_return_id     uuid,
  p_items         jsonb,
  p_refund_method text default null,
  p_notes         text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_ret            public.returns%rowtype;
  v_old            public.return_items%rowtype;
  v_item           jsonb;
  v_method         text;
  v_qty            numeric(14,3);
  v_price          numeric(14,2);
  v_imeis          text[];
  v_removed        text[];
  v_includes_tax   boolean;
  v_gross          numeric(14,2);
  v_line_subtotal  numeric(14,2);
  v_line_tax       numeric(14,2);
  v_line_total     numeric(14,2);
  v_subtotal       numeric(14,2) := 0;
  v_tax            numeric(14,2) := 0;
  v_total          numeric(14,2) := 0;
  v_kept           uuid[] := '{}';
  v_count          integer := 0;
  v_session_status text;
  v_credit_sale    boolean := false;
  v_credit_balance numeric;
begin
  if auth.uid() is null then
    raise exception 'Sesión inválida.' using errcode = '28000';
  end if;
  if not public.is_admin()
     and public.current_user_role() is distinct from 'supervisor'::public.app_role then
    raise exception 'Solo admin o supervisor pueden editar devoluciones.'
      using errcode = '42501';
  end if;

  select * into v_ret
    from public.returns
   where id = p_return_id
   for update;
  if not found then
    raise exception 'Devolución no encontrada.' using errcode = '22023';
  end if;
  if not public.has_branch_access(v_ret.branch_id) then
    raise exception 'No tienes acceso a la sucursal de esta devolución.'
      using errcode = '42501';
  end if;
  if p_items is null
     or jsonb_typeof(p_items) <> 'array'
     or jsonb_array_length(p_items) = 0 then
    raise exception 'La devolución no puede quedar sin artículos.'
      using errcode = '22023';
  end if;

  v_method := coalesce(nullif(btrim(p_refund_method), ''), v_ret.refund_method, 'cash');
  if v_method is distinct from v_ret.refund_method
     and v_method not in ('cash', 'credit_note') then
    raise exception 'Método de reembolso inválido: %.', v_method
      using errcode = '22023';
  end if;
  if v_method = 'credit_note' and v_ret.client_id is null then
    raise exception 'La nota de crédito necesita un cliente.'
      using errcode = '22023';
  end if;

  -- ── Líneas quitadas (las que no vienen en p_items) ──
  for v_old in
    select * from public.return_items ri
     where ri.return_id = p_return_id
       and not exists (
         select 1 from jsonb_array_elements(p_items) x
          where nullif(x->>'id', '')::uuid = ri.id
       )
  loop
    -- Sus IMEIs salen del producto: nunca regresaron.
    if coalesce(array_length(v_old.imeis, 1), 0) > 0 then
      update public.products p
         set imeis = coalesce((
               select array_agg(x order by x)
                 from unnest(coalesce(p.imeis, '{}'::text[])) x
                where not (x = any(v_old.imeis))
             ), '{}'::text[])
       where p.id = v_old.product_id
         and p.branch_id = v_ret.branch_id;
    end if;
    -- El disparador de inventario resta lo que había sumado.
    delete from public.return_items where id = v_old.id;
  end loop;

  -- ── Líneas que quedan ──
  for v_item in select * from jsonb_array_elements(p_items)
  loop
    select * into v_old
      from public.return_items
     where id = nullif(v_item->>'id', '')::uuid
       and return_id = p_return_id;
    if not found then
      raise exception 'Una línea no pertenece a esta devolución.'
        using errcode = '22023';
    end if;
    if v_old.id = any(v_kept) then
      raise exception 'La línea "%" viene repetida.', v_old.description
        using errcode = '22023';
    end if;

    v_qty := (v_item->>'quantity')::numeric(14,3);
    v_price := (v_item->>'unit_price')::numeric(14,2);
    if v_qty is null or v_qty <= 0 or v_qty > v_old.quantity then
      raise exception 'Cantidad de "%": debe ser mayor que 0 y no más de lo devuelto (%).',
        v_old.description, v_old.quantity
        using errcode = '22023';
    end if;
    if v_price is null or v_price <= 0 then
      raise exception 'El precio de "%" debe ser mayor que 0. Si el cliente no lo devolvió, quita la línea.',
        v_old.description
        using errcode = '22023';
    end if;

    select coalesce(array_agg(distinct t.v order by t.v), '{}'::text[])
      into v_imeis
      from jsonb_array_elements_text(
             case when jsonb_typeof(v_item->'imeis') = 'array'
                  then v_item->'imeis' else '[]'::jsonb end) as u(raw)
      cross join lateral (select nullif(trim(u.raw), '') as v) t
     where t.v is not null;
    if not (v_imeis <@ coalesce(v_old.imeis, '{}'::text[])) then
      raise exception 'La línea "%" solo puede quedarse con IMEIs que ya traía.',
        v_old.description
        using errcode = '22023';
    end if;
    if coalesce(array_length(v_imeis, 1), 0) > v_qty then
      raise exception 'La línea "%" trae % IMEI(s) para una cantidad de %.',
        v_old.description, coalesce(array_length(v_imeis, 1), 0), v_qty
        using errcode = '22023';
    end if;

    select coalesce(p.price_includes_tax, false)
      into v_includes_tax
      from public.products p
     where p.id = v_old.product_id
       and p.branch_id = v_ret.branch_id;
    v_includes_tax := coalesce(v_includes_tax, false);

    -- Misma fórmula que process_return.
    v_gross := round(v_qty * v_price, 2);
    if v_includes_tax and coalesce(v_old.tax_rate, 0) > 0 then
      v_line_total := v_gross;
      v_line_tax := round((v_gross * v_old.tax_rate / (100 + v_old.tax_rate))::numeric, 2);
      v_line_subtotal := v_line_total - v_line_tax;
    else
      v_line_subtotal := v_gross;
      v_line_tax := round(v_line_subtotal * coalesce(v_old.tax_rate, 0) / 100.0, 2);
      v_line_total := v_line_subtotal + v_line_tax;
    end if;

    -- IMEIs que salen de la devolución: nunca regresaron al inventario.
    select coalesce(array_agg(x), '{}'::text[])
      into v_removed
      from unnest(coalesce(v_old.imeis, '{}'::text[])) x
     where not (x = any(v_imeis));
    if array_length(v_removed, 1) > 0 then
      update public.products p
         set imeis = coalesce((
               select array_agg(x order by x)
                 from unnest(coalesce(p.imeis, '{}'::text[])) x
                where not (x = any(v_removed))
             ), '{}'::text[])
       where p.id = v_old.product_id
         and p.branch_id = v_ret.branch_id;
    end if;

    -- Borrar e insertar: el disparador de inventario resta lo viejo y suma
    -- lo nuevo.
    delete from public.return_items where id = v_old.id;
    insert into public.return_items (
      return_id, branch_id, product_id, description, quantity,
      unit_price, tax_rate, line_subtotal, line_tax, line_total, imeis
    ) values (
      p_return_id, v_ret.branch_id, v_old.product_id, v_old.description, v_qty,
      v_price, v_old.tax_rate, v_line_subtotal, v_line_tax, v_line_total, v_imeis
    );

    v_kept := v_kept || v_old.id;
    v_subtotal := v_subtotal + v_line_subtotal;
    v_tax := v_tax + v_line_tax;
    v_total := v_total + v_line_total;
    v_count := v_count + 1;
  end loop;

  -- ── Efectivo con la caja cerrada: no se toca el dinero ──
  if (v_total is distinct from v_ret.total_amount
      or v_method is distinct from v_ret.refund_method)
     and 'cash' in (v_ret.refund_method, v_method)
     and v_ret.cash_session_id is not null then
    select cs.status::text into v_session_status
      from public.cash_sessions cs
     where cs.id = v_ret.cash_session_id;
    if v_session_status is distinct from 'open' then
      raise exception 'La caja de esta devolución ya se cerró: una devolución en efectivo solo se puede corregir con la caja abierta.'
        using errcode = '22023';
    end if;
  end if;

  update public.returns
     set subtotal = v_subtotal,
         tax_amount = v_tax,
         total_amount = v_total,
         refund_method = v_method,
         notes = case when p_notes is null then notes
                      else nullif(btrim(p_notes), '') end
   where id = p_return_id;

  -- ── Saldo a favor: no puede quedar en negativo ──
  if v_ret.client_id is not null then
    select c.credit_balance into v_credit_balance
      from public.clients c
     where c.id = v_ret.client_id
       and c.branch_id = v_ret.branch_id;
    if coalesce(v_credit_balance, 0) < -0.005 then
      raise exception 'El cliente ya usó parte del saldo a favor de esta nota: su saldo quedaría en %.',
        round(v_credit_balance, 2)
        using errcode = '22023';
    end if;
  end if;

  -- ── Venta original a crédito: la deuda se mueve por la diferencia ──
  if v_ret.original_sale_id is not null and v_ret.client_id is not null then
    select s.status = 'credit'::public.sale_status
      into v_credit_sale
      from public.sales s
     where s.id = v_ret.original_sale_id
       and s.branch_id = v_ret.branch_id;
    if coalesce(v_credit_sale, false) and v_total <> v_ret.total_amount then
      update public.clients
         set balance_due = greatest(0, balance_due + (v_ret.total_amount - v_total))
       where id = v_ret.client_id
         and branch_id = v_ret.branch_id;
    end if;
  end if;

  -- ── Nota de crédito B04: montos nuevos ──
  if v_ret.fiscal_document_id is not null then
    update public.fiscal_documents
       set subtotal = v_subtotal,
           tax_amount = v_tax,
           total_amount = v_total
     where id = v_ret.fiscal_document_id;
  end if;

  return jsonb_build_object(
    'return_id', p_return_id,
    'return_number', v_ret.return_number,
    'previous_total', v_ret.total_amount,
    'total_amount', v_total,
    'items_count', v_count,
    'refund_method', v_method
  );
end;
$$;

revoke all on function public.edit_return_transactional(uuid, jsonb, text, text)
  from public, anon;
grant execute on function public.edit_return_transactional(uuid, jsonb, text, text)
  to authenticated;

commit;

notify pgrst, 'reload schema';
