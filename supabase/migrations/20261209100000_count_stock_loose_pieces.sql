-- Physical counts may specify exact pieces or full packets and loose pieces. A null
-- optional field is the same as an omitted field; devices omit absent review fields.
create or replace function alm_private.count_stock_api(p_request_id text, p_terms jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
    v_done jsonb;
    v_product public.products%rowtype;
    v_counted bigint;
    v_packets numeric;
    v_loose numeric;
    v_total numeric;
    v_expected text;
    v_pack text;
    v_value text;
    v_fridge integer;
    v_date date;
    v_reason text;
    v_rev bigint;
begin
    perform alm_private.require_member();
    v_done := alm_private.replay(p_request_id, 'count_stock', p_terms);
    if v_done is not null then return v_done; end if;
    select * into v_product from public.products where id = (p_terms ->> 'product_id')::bigint for update;
    if not found then raise exception 'not_found: product' using errcode = 'ALM07'; end if;

    v_expected := p_terms ->> 'on_hand_piece_qty';
    v_pack := p_terms ->> 'pack_size';
    if (v_expected is not null and (case when v_expected ~ '^[0-9]{1,19}$'
            then v_expected::numeric <> v_product.piece_qty else true end))
        or (v_pack is not null and (case when v_pack ~ '^[0-9]{1,19}$'
            then v_pack::numeric <> v_product.pack_size else true end))
        or (v_expected is null and v_pack is null and (case when p_terms ->> 'on_hand' ~ '^[0-9]{1,19}$'
            then (p_terms ->> 'on_hand')::numeric <> v_product.stock else true end)) then
        raise exception 'stale_review' using errcode = 'ALM03';
    end if;

    v_date := alm_private.text_date(p_terms -> 'date');
    if v_date is null then perform alm_private.invalid('date'); end if;
    if p_terms ->> 'counted_piece_qty' is not null and p_terms ->> 'loose_piece_qty' is not null then
        perform alm_private.invalid('count');
    end if;
    v_value := p_terms ->> 'counted_piece_qty';
    if v_value is not null then
        if v_value !~ '^[0-9]{1,19}$' then perform alm_private.invalid('count'); end if;
        v_total := v_value::numeric;
    else
        v_value := p_terms ->> 'counted';
        if v_value is null or v_value !~ '^[0-9]{1,19}$' then
            perform alm_private.invalid('count');
        end if;
        v_packets := v_value::numeric;
        v_value := p_terms ->> 'loose_piece_qty';
        if v_value is null then
            if v_product.pack_size = 1 then
                v_total := v_packets;
            elsif v_packets = v_product.stock then
                v_total := v_product.piece_qty;
            else
                perform alm_private.invalid('Enter loose pieces (0 if none).');
            end if;
        else
            if v_value !~ '^[0-9]{1,19}$' then perform alm_private.invalid('Loose pieces must be a whole number.'); end if;
            v_loose := v_value::numeric;
            if v_loose > 4294967295 then perform alm_private.invalid('Loose pieces must be a whole number.'); end if;
            v_total := v_packets * v_product.pack_size::numeric + v_loose;
        end if;
    end if;
    -- Both the exact bigint columns and the derived integer packet columns must fit.
    if v_total > 4294967295::numeric
        or trunc(v_total / v_product.pack_size) > 2147483647 then
        perform alm_private.invalid('count');
    end if;
    v_counted := v_total::bigint;
    v_value := p_terms ->> 'fridge';
    if v_value is not null then
        if v_value !~ '^[0-9]{1,10}$' then perform alm_private.invalid('count'); end if;
        if v_value::numeric > 2147483647 then perform alm_private.invalid('count'); end if;
        v_fridge := v_value::integer;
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
