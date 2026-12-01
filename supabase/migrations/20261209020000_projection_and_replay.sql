-- Never apply older rows to a newer history, nor compute a delta using the wrong history.
alter table alm_private.projection_log add column shop_day date;

do $migration$
declare
    source text := pg_get_functiondef('alm_private.sync_projection(text,bigint,jsonb)'::regprocedure);
    old_guard text := 'if v_log.synced = p_rev then';
begin
    if (length(source) - length(replace(source, old_guard, ''))) / length(old_guard) <> 1 then
        raise exception 'projection history guard does not match';
    end if;
    execute replace(source, old_guard, 'if v_log.synced >= p_rev then');
end;
$migration$;

create or replace function alm_private.pull_changes_api(p_checkpoint bigint, p_role text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
    v_role text := alm_private.app_role();
    v_rev bigint;
    v_full jsonb;
    v_delta jsonb;
    v_day date;
begin
    -- pull_projection is STABLE, so the equality check and pull see one statement snapshot.
    v_full := public.pull_projection(case when v_role = 'owner' and (p_role is null or p_role = v_role)
        and p_checkpoint = (select revision from public.authority_state where id = 1) then p_checkpoint end);
    if jsonb_typeof(v_full -> 'rows') is distinct from 'object' then
        return v_full;
    end if;
    v_role := v_full ->> 'role';
    v_rev := (v_full ->> 'checkpoint')::bigint;
    perform alm_private.xact_lock(3, 'projection:' || v_role);
    if v_role = 'manager' then
        v_day := alm_private.shop_today();
        -- A checkpoint alone does not identify the day a Manager cached. A day rollover
        -- starts a new history at this revision, and an equal checkpoint gets a full refresh.
        if exists (select 1 from alm_private.projection_log where role = v_role
            and (shop_day is null or shop_day < v_day) and synced <= v_rev) then
            delete from alm_private.projection_rows where role = v_role;
            delete from alm_private.projection_lists where role = v_role;
            delete from alm_private.projection_log where role = v_role;
        end if;
    end if;
    create temp table if not exists projection_now (
        path text not null, ord bigint not null, hash text not null, body jsonb not null
    ) on commit drop;
    truncate pg_temp.projection_now;
    insert into pg_temp.projection_now
        select r.path, e.ord, pg_catalog.left(pg_catalog.md5(e.value::text), 16), e.value
        from alm_private.row_lists(v_full -> 'rows') r
            cross join lateral pg_catalog.jsonb_array_elements(r.items) with ordinality e(value, ord);
    create index if not exists projection_now_key on pg_temp.projection_now (path, hash);
    analyze pg_temp.projection_now;
    perform alm_private.sync_projection(v_role, v_rev, v_full -> 'rows');
    if v_role = 'manager' then
        update alm_private.projection_log set shop_day = v_day where role = v_role and synced = v_rev
            and (shop_day is null or shop_day < v_day);
    end if;
    if p_checkpoint is not null and (p_role is null or p_role = v_role)
        and p_checkpoint <> v_rev
        and (v_role <> 'manager' or (select shop_day from alm_private.projection_log where role = v_role) = v_day)
        and (select synced from alm_private.projection_log where role = v_role) = v_rev then
        v_delta := alm_private.projection_delta(v_role, p_checkpoint, v_full -> 'rows');
    end if;
    if v_delta is null then
        return v_full || pg_catalog.jsonb_build_object('full', true, 'row_hashes',
            coalesce((select pg_catalog.jsonb_object_agg(h.path, h.names) from (
                select n.path, pg_catalog.jsonb_agg(n.hash order by n.ord) names
                    from pg_temp.projection_now n group by n.path) h), '{}'::jsonb));
    end if;
    return pg_catalog.jsonb_build_object('role', v_role, 'checkpoint', v_rev,
        'as_of_ms', v_full -> 'as_of_ms', 'full', false, 'rows', null, 'delta', v_delta);
end;
$$;

-- The wrappers and their bodies share the request lock. Once the wrapper has checked for
-- replay, ONLY this call can create the request; no global revision comparison is needed.
create or replace function alm_private.post_sale_api(p_request_id text, p_terms jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
    v_stored public.sale_requests%rowtype;
    v_out jsonb;
begin
    perform alm_private.require_member();
    perform alm_private.xact_lock(1, 'sale_request:' || p_request_id);
    select * into v_stored from public.sale_requests where request_id = p_request_id;
    if found then
        if v_stored.terms = p_terms then return v_stored.receipt; end if;
        raise exception 'request_conflict' using errcode = 'ALM01';
    end if;
    v_out := alm_private.post_sale_body(p_request_id, p_terms);
    perform alm_private.after_bill(p_terms ->> 'draft_id');
    return v_out;
end;
$$;

-- Write the receipt metadata on the row as it is created, never on whichever ID is largest.
create or replace function alm_private.record_receipt_body(p_request_id text, p_terms jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
    v_done jsonb;
    v_amount bigint;
    v_date date;
    v_customer text := p_terms ->> 'customer_id';
    v_rev bigint;
begin
    perform alm_private.require_member();
    v_done := alm_private.replay(p_request_id, 'record_receipt', p_terms);
    if v_done is not null then return v_done; end if;
    if not exists (select 1 from public.customers where id = v_customer) then
        raise exception 'not_found: customer' using errcode = 'ALM07';
    end if;
    v_amount := (p_terms ->> 'amount_minor')::bigint;
    if v_amount is null or v_amount = 0 or p_terms -> 'online' is null then
        perform alm_private.invalid('amount');
    end if;
    v_date := alm_private.text_date(p_terms -> 'date');
    if v_date is null then perform alm_private.invalid('date'); end if;
    v_rev := alm_private.bump();
    insert into public.receipts (customer_id, receipt_date, amount_minor, online, rev,
        after_invoice, created_ms, selected_name)
        select v_customer, v_date, v_amount, (p_terms ->> 'online')::boolean, v_rev,
            (select next_no - 1 from public.invoice_counters where series = 'sale'),
            (extract(epoch from clock_timestamp()) * 1000)::bigint, c.name
        from public.customers c where c.id = v_customer;
    update public.customers set has_balance = true where id = v_customer;
    return alm_private.record(p_request_id, 'record_receipt', p_terms, '{"done": true}');
end;
$$;

create or replace function alm_private.record_receipt_api(p_request_id text, p_terms jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
    return alm_private.record_receipt_body(p_request_id, p_terms);
end;
$$;

create or replace function alm_private.save_product_api(p_request_id text, p_terms jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
    v_id bigint;
    v_buy bigint;
    v_out jsonb;
begin
    perform alm_private.require_owner();
    v_out := alm_private.replay(p_request_id, 'save_product', p_terms);
    if v_out is not null then return v_out; end if;
    v_id := (p_terms ->> 'id')::bigint;
    select buy_minor into v_buy from public.products where id = v_id for update;
    v_out := alm_private.save_product_body(p_request_id, p_terms);
    if (p_terms ->> 'new')::boolean then
        insert into public.product_lots (product_id, received_on, remaining, unit_cost_minor)
            values (v_id, null, 0, null);
        update public.products set purchase_item = item, purchase_buy_minor = buy_minor
            where id = v_id;
    elsif v_buy is distinct from (p_terms ->> 'buy_minor')::bigint then
        update public.products set purchase_buy_minor = buy_minor where id = v_id;
    end if;
    if p_terms ->> 'reorder' is null then
        update public.products set reorder_level =
                (select reorder_default from public.authority_state where id = 1)
            where id = v_id;
    end if;
    return v_out;
end;
$$;

create or replace function alm_private.receive_purchase_order_api(p_request_id text, p_terms jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
    v_po bigint;
    v_received jsonb;
    v_stock jsonb;
    v_out jsonb;
    v_line record;
    v_quantity integer;
    v_rate bigint;
    v_product public.products%rowtype;
    v_on_hand numeric;
    v_added numeric;
    v_previous bigint;
    v_incoming bigint;
    v_day date;
    v_today date;
begin
    perform alm_private.require_member();
    v_out := alm_private.replay(p_request_id, 'receive_purchase_order', p_terms);
    if v_out is not null then return v_out; end if;
    -- Validate both dates independently, including the optional fallback if it was sent.
    v_day := alm_private.text_date(p_terms -> 'date');
    v_today := alm_private.text_date(p_terms -> 'today');
    v_day := coalesce(v_day, v_today);
    if v_day is null then perform alm_private.invalid('date'); end if;
    v_po := (p_terms ->> 'po')::bigint;
    perform alm_private.check_remaining(v_po, p_terms -> 'remaining');
    perform 1 from public.products p where exists (
        select 1 from public.purchase_lines l where l.po_id = v_po
            and (l.product_id = p.id or l.item = p.item or l.item = p.purchase_item)
    ) order by p.id for update;
    select jsonb_object_agg(position, received) into v_received
        from public.purchase_lines where po_id = v_po;
    select jsonb_object_agg(id, piece_qty) into v_stock from public.products;
    v_out := alm_private.receive_purchase_order_body(p_request_id, p_terms);
    for v_line in select * from public.purchase_lines where po_id = v_po order by position loop
        v_quantity := v_line.received - (v_received ->> v_line.position::text)::integer;
        continue when v_quantity <= 0;
        v_rate := coalesce((p_terms -> 'lines' -> v_line.position ->> 'rate_minor')::bigint, 0);
        insert into public.purchase_receipts (po_id, position, receipt_date, quantity, rate_minor)
            values (v_po, v_line.position, v_day, v_quantity,
                case when p_terms -> 'lines' -> v_line.position ? 'rate_minor'
                    then v_rate else v_line.rate_minor end);
        select * into v_product from public.products
            where id = v_line.product_id and purchase_item is not null;
        if not found then
            select * into v_product from public.products
                where purchase_item = v_line.item order by ord limit 1;
        end if;
        continue when v_product.id is null;
        v_on_hand := (v_stock ->> v_product.id::text)::numeric;
        v_added := v_quantity::numeric * v_product.pack_size;
        v_previous := coalesce(v_product.purchase_avg_minor, v_product.purchase_buy_minor, 0);
        v_incoming := case when v_rate > 0 then v_rate else v_previous end;
        update public.products set
                purchase_avg_minor = div(v_on_hand * v_previous + v_added * v_incoming
                    + div(v_on_hand + v_added, 2), v_on_hand + v_added)::bigint,
                purchase_buy_minor = case when v_rate > 0 then v_rate else purchase_buy_minor end,
                purchase_cost_seq = coalesce(purchase_cost_seq,
                    nextval('alm_private.purchase_cost_seq'))
            where id = v_product.id;
        v_stock := jsonb_set(v_stock, array[v_product.id::text],
            to_jsonb(v_on_hand + v_added));
    end loop;
    return v_out;
end;
$$;
