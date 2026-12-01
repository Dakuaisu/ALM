-- Count the pieces that actually moved, not the form's displayed packet count. Keep the
-- packet-only form's existing semantics for changed counts; the equal value is display only.
create function alm_private.count_quantity_label(p_pieces bigint, p_pack integer)
returns text language sql immutable set search_path = '' as $$
    select alm_private.fmt_n(p_pieces / p_pack)
        || case when p_pieces % p_pack <> 0 then ' + ' || alm_private.fmt_n(p_pieces % p_pack) || 'pc'
                else '' end;
$$;

-- Count activity is now emitted by the command with its exact before/after quantities.
do $migration$
declare
    source text := pg_get_functiondef('alm_private.on_command()'::regprocedure);
    old_branch text := substring(source from E'    when ''count_stock'' then\n.*?\n    else\n');
begin
    if old_branch is null or length(source) - length(replace(source, old_branch, '')) <> length(old_branch) then
        raise exception 'inventory integrity: count activity branch does not match';
    end if;
    execute replace(replace(source, old_branch, E'    else\n'), E'    v_reason text;\n', '');
end;
$migration$;

create or replace function alm_private.count_stock_api(p_request_id text, p_terms jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
    v_done jsonb;
    v_product public.products%rowtype;
    v_counted bigint;
    v_packets integer;
    v_expected bigint;
    v_fridge integer;
    v_date date;
    v_reason text;
    v_rev bigint;
begin
    perform alm_private.require_member();
    v_done := alm_private.replay(p_request_id, 'count_stock', p_terms);
    if v_done is not null then return v_done; end if;
    v_date := alm_private.text_date(p_terms -> 'date');
    if v_date is null then perform alm_private.invalid('date'); end if;
    select * into v_product from public.products where id = (p_terms ->> 'product_id')::bigint for update;
    if not found then raise exception 'not_found: product' using errcode = 'ALM07'; end if;
    v_counted := (p_terms ->> 'counted_piece_qty')::bigint;
    if v_counted is null then
        v_packets := (p_terms ->> 'counted')::integer;
        v_counted := case when v_packets = v_product.stock then v_product.piece_qty
            else v_packets::bigint * v_product.pack_size end;
    end if;
    v_expected := case when p_terms ? 'on_hand_piece_qty' then (p_terms ->> 'on_hand_piece_qty')::bigint
        when (p_terms ->> 'on_hand')::integer = v_product.stock then v_product.piece_qty end;
    v_fridge := (p_terms ->> 'fridge')::integer;
    if v_counted is null or v_counted < 0 or v_fridge < 0 then
        perform alm_private.invalid('count');
    end if;
    if v_expected is distinct from v_product.piece_qty then
        raise exception 'stale_review' using errcode = 'ALM03';
    end if;
    v_rev := alm_private.bump();
    if v_counted <> v_product.piece_qty then
        perform alm_private.move();
        insert into public.stock_counts (product_id, count_date, from_qty, to_qty, reason, note,
            from_piece_qty, to_piece_qty, pack_size)
        values (v_product.id, v_date, v_product.stock,
            (v_counted / v_product.pack_size)::integer, p_terms ->> 'reason', p_terms ->> 'note',
            v_product.piece_qty, v_counted, v_product.pack_size);
        if v_counted > v_product.piece_qty then
            insert into public.product_lots (product_id, received_on, remaining, unit_cost_minor, piece_qty, pack_size)
            values (v_product.id, v_date, 0, null, v_counted - v_product.piece_qty, v_product.pack_size);
        else
            perform alm_private.take_lot_pieces(v_product.id, v_product.piece_qty - v_counted);
        end if;
        v_reason := case p_terms ->> 'reason'
            when 'count' then 'Count correction'
            when 'damage' then 'Damage / leakage'
            when 'expired' then 'Expired'
            when 'theft' then 'Theft / unknown'
            when 'own-use' then 'Own use / sample'
            else case when p_terms ->> 'reason' is not null then 'Other' end end;
        perform alm_private.log('adjust', v_product.item, null,
            alm_private.count_quantity_label(v_product.piece_qty, v_product.pack_size) || ' → '
            || alm_private.count_quantity_label(v_counted, v_product.pack_size)
            || coalesce(' (' || v_reason || ')', ''));
    end if;
    update public.products set piece_qty = v_counted,
        fridge = coalesce(v_fridge, fridge), rev = v_rev where id = v_product.id;
    return alm_private.record(p_request_id, 'count_stock', p_terms, '{"done": true}');
end;
$$;

-- A product remembers that its packet quantities were already converted even when there
-- is no current checkout row. Bind the flag to the product's lifetime, not to that row.
alter table public.products add column checkout_pack_declared boolean not null default false;
update public.products p set checkout_pack_declared = true
where exists (select 1 from public.checkout_terms t where t.product_id = p.id)
    or exists (select 1 from public.product_lots l where l.product_id = p.id and l.pack_size <> 1)
    or exists (select 1 from public.sale_lines s where s.product_id = p.id and s.pack_size <> 1)
    or exists (select 1 from public.stock_counts c where c.product_id = p.id and c.pack_size <> 1);

create or replace function alm_private.checkout_pack_sync() returns trigger
language plpgsql set search_path = '' as $$
declare
    v_first boolean;
begin
    if tg_op = 'DELETE' then
        update public.products set pack_size = 1 where id = old.product_id;
        return old;
    end if;

    if tg_op = 'INSERT' then
        -- Lock and claim the first declaration before touching the stock or its snapshots.
        update public.products set checkout_pack_declared = true
            where id = new.product_id and not checkout_pack_declared returning true into v_first;
    end if;
    if v_first then
        update public.product_lots set piece_qty = piece_qty * new.pack, pack_size = new.pack
            where product_id = new.product_id;
        update public.sale_line_lots a set piece_qty = a.piece_qty * new.pack, pack_size = new.pack
            from public.product_lots l where l.id = a.lot_id and l.product_id = new.product_id;
        update public.sale_lines set piece_qty = piece_qty * new.pack, pack_size = new.pack,
            cost_basis_pieces = cost_basis_pieces * new.pack where product_id = new.product_id;
        update public.stock_counts set from_piece_qty = from_piece_qty * new.pack,
            to_piece_qty = to_piece_qty * new.pack, pack_size = new.pack where product_id = new.product_id;
        update public.purchase_receipts set pack_size = new.pack
            where inventory_recorded and inventory_product = new.product_id;
        update public.products set piece_qty = piece_qty * new.pack, pack_size = new.pack
            where id = new.product_id;
    else
        update public.products set pack_size = new.pack where id = new.product_id;
    end if;
    return new;
end;
$$;

revoke all on function alm_private.count_quantity_label(bigint, integer) from public, anon, authenticated;
