-- The original allocation cost is retained as the basis for later edits.
alter table public.sale_lines add column piece_billing boolean not null default false,
    add column cost_basis_minor bigint,
    add column cost_basis_pieces bigint check (cost_basis_pieces > 0),
    add column cost_basis_numerator numeric,
    add column cost_basis_denominator numeric check (cost_basis_denominator > 0);

-- Allocate exact pieces FIFO. Lot costs are per lot's original packet, not the
-- product's current pack; sum rational costs before rounding to paise.
create function alm_private.allocate_pieces(p_sale bigint, p_position integer,
    p_product bigint, p_pieces bigint)
returns bigint language plpgsql set search_path = '' as $$
declare
    l record;
    remaining bigint := p_pieces;
    taken bigint;
    n numeric := 0;
    d numeric := 1;
    a numeric;
    b numeric;
    t numeric;
    known boolean := true;
begin
    if p_pieces is null or p_pieces <= 0 then
        raise exception 'invalid_terms: piece quantity' using errcode = 'ALM05';
    end if;
    perform 1 from public.products where id = p_product and piece_qty >= p_pieces for update;
    if not found then raise exception 'insufficient_stock' using errcode = 'ALM04'; end if;
    for l in select id, piece_qty, pack_size, unit_cost_minor from public.product_lots
        where product_id = p_product and piece_qty > 0 order by received_on nulls first, id for update
    loop
        exit when remaining = 0;
        taken := least(remaining, l.piece_qty);
        update public.product_lots set piece_qty = piece_qty - taken where id = l.id;
        insert into public.sale_line_lots (sale_id, position, lot_id, quantity, piece_qty, pack_size)
            values (p_sale, p_position, l.id, 1, taken, l.pack_size)
            on conflict (sale_id, position, lot_id) do update
            set piece_qty = public.sale_line_lots.piece_qty + excluded.piece_qty;
        if l.unit_cost_minor is null then
            known := false;
        else
            n := n * l.pack_size + taken::numeric * l.unit_cost_minor * d;
            d := d * l.pack_size;
            a := n; b := d;
            while b <> 0 loop t := mod(a, b); a := b; b := t; end loop;
            n := div(n, a); d := div(d, a);
        end if;
        remaining := remaining - taken;
    end loop;
    if remaining <> 0 then raise exception 'insufficient_stock' using errcode = 'ALM04'; end if;
    update public.products set piece_qty = piece_qty - p_pieces where id = p_product;
    update public.sale_lines set cost_basis_numerator = case when known then n end,
        cost_basis_denominator = case when known then d end
        where sale_id = p_sale and position = p_position and cost_basis_pieces is null;
    return case when known then div(2 * n + d, 2 * d)::bigint end;
end;
$$;

create function alm_private.release_pieces(p_sale bigint, p_position integer,
    p_product bigint, p_pieces bigint)
returns void language plpgsql set search_path = '' as $$
declare
    l record;
    remaining bigint := p_pieces;
    returned bigint;
begin
    if p_pieces is null or p_pieces <= 0 then
        raise exception 'invalid_terms: piece quantity' using errcode = 'ALM05';
    end if;
    perform 1 from public.products where id = p_product for update;
    for l in select a.lot_id, a.piece_qty from public.sale_line_lots a
        join public.product_lots lot on lot.id = a.lot_id
        where a.sale_id = p_sale and a.position = p_position and lot.product_id = p_product
        order by lot.received_on desc nulls last, lot.id desc for update of lot, a
    loop
        exit when remaining = 0;
        returned := least(remaining, l.piece_qty);
        update public.product_lots set piece_qty = piece_qty + returned where id = l.lot_id;
        if returned = l.piece_qty then
            delete from public.sale_line_lots where sale_id = p_sale and position = p_position and lot_id = l.lot_id;
        else
            update public.sale_line_lots set piece_qty = piece_qty - returned
                where sale_id = p_sale and position = p_position and lot_id = l.lot_id;
        end if;
        remaining := remaining - returned;
    end loop;
    if remaining <> 0 then raise exception 'invalid_terms: release' using errcode = 'ALM05'; end if;
    update public.products set piece_qty = piece_qty + p_pieces where id = p_product;
end;
$$;

-- Sum rational packet quantities without numeric division rounding, then round the
-- *one bill-level* loading charge half up. Inputs are [piece count, pack size].
create function alm_private.piece_loading(p_rate bigint, p_demands jsonb)
returns bigint language plpgsql immutable set search_path = '' as $$
declare
    v jsonb;
    n numeric := 0;
    d numeric := 1;
    a numeric;
    b numeric;
    t numeric;
    p numeric;
    q numeric;
begin
    if p_rate is null or p_rate < 0 or jsonb_typeof(p_demands) is distinct from 'array' then
        raise exception 'invalid_terms: loading' using errcode = 'ALM05';
    end if;
    for v in select value from jsonb_array_elements(p_demands) loop
        p := (v ->> 0)::numeric;
        q := (v ->> 1)::numeric;
        if p is null or q is null or p < 0 or q <= 0 or trunc(p) <> p or trunc(q) <> q then
            raise exception 'invalid_terms: loading demand' using errcode = 'ALM05';
        end if;
        n := n * q + p * d;
        d := d * q;
        a := n; b := d;
        while b <> 0 loop
            t := mod(a, b); a := b; b := t;
        end loop;
        n := div(n, a); d := div(d, a);
    end loop;
    return div(2 * p_rate::numeric * n + d, 2 * d)::bigint;
end;
$$;

-- Whole packets in a receipt are derived after summing all exact demands.
create function alm_private.piece_packet_count(p_demands jsonb)
returns bigint language plpgsql immutable set search_path = '' as $$
declare
    v jsonb;
    n numeric := 0;
    d numeric := 1;
    a numeric;
    b numeric;
    t numeric;
    p numeric;
    q numeric;
begin
    if jsonb_typeof(p_demands) is distinct from 'array' then
        raise exception 'invalid_terms: packet demand' using errcode = 'ALM05';
    end if;
    for v in select value from jsonb_array_elements(p_demands) loop
        p := (v ->> 0)::numeric;
        q := (v ->> 1)::numeric;
        if p is null or q is null or p < 0 or q <= 0 or trunc(p) <> p or trunc(q) <> q then
            raise exception 'invalid_terms: packet demand' using errcode = 'ALM05';
        end if;
        n := n * q + p * d;
        d := d * q;
        a := n; b := d;
        while b <> 0 loop
            t := mod(a, b); a := b; b := t;
        end loop;
        n := div(n, a); d := div(d, a);
    end loop;
    return div(n, d)::bigint;
end;
$$;

create function alm_private.post_piece_sale_body(p_request_id text, p_terms jsonb, p_command_terms jsonb)
returns jsonb language plpgsql set search_path = '' as $$
declare
    v_existing public.sale_requests%rowtype;
    v_draft text := p_terms ->> 'draft_id';
    v_crates jsonb := coalesce(p_terms -> 'crates', '[]'::jsonb);
    v_line jsonb;
    v_row jsonb;
    v_comp jsonb;
    v_product public.products%rowtype;
    v_demands jsonb := '[]';
    v_packs jsonb := '[]';
    v_rows jsonb := '[]';
    v_loading_demands jsonb := '[]';
    v_pack integer;
    v_quantity integer;
    v_pieces bigint;
    v_price bigint;
    v_total bigint := 0;
    v_loading bigint := coalesce((p_terms ->> 'loading_minor')::bigint, 0);
    v_paid bigint := coalesce((p_terms ->> 'paid_minor')::bigint, 0);
    v_position integer := 0;
    v_invoice bigint;
    v_sale bigint;
    v_rev bigint;
    v_line_cost bigint;
    v_cost bigint := 0;
    v_known boolean := true;
    v_receipt jsonb;
begin
    perform alm_private.require_member();
    if p_request_id is null or v_draft is null or jsonb_typeof(v_crates) is distinct from 'array'
        or jsonb_typeof(p_terms -> 'lines') is distinct from 'array' or v_loading < 0 then
        raise exception 'invalid_terms' using errcode = 'ALM05';
    end if;
    if jsonb_array_length(v_crates) = 0 and jsonb_array_length(p_terms -> 'lines') = 0 then
        raise exception 'invalid_terms' using errcode = 'ALM05';
    end if;
    perform alm_private.xact_lock(1, 'sale_request:' || p_request_id);
    select * into v_existing from public.sale_requests where request_id = p_request_id;
    if found then
        if v_existing.terms = p_terms then return v_existing.receipt; end if;
        raise exception 'request_conflict' using errcode = 'ALM01';
    end if;
    if exists (select 1 from public.command_requests where request_id = p_request_id) then
        raise exception 'request_conflict' using errcode = 'ALM01';
    end if;
    perform alm_private.xact_lock(2, 'sale_draft:' || v_draft);
    if exists (select 1 from public.sales where draft_id = v_draft) then
        raise exception 'draft_already_posted' using errcode = 'ALM02';
    end if;
    for v_row in select value from jsonb_array_elements(v_crates) loop
        if v_row ->> 'name' is null or (v_row ->> 'rate_minor')::bigint is null
            or (v_row ->> 'rate_minor')::bigint < 0
            or (v_row ->> 'quantity')::integer is null or (v_row ->> 'quantity')::integer <= 0
            or jsonb_typeof(v_row -> 'components') is distinct from 'array'
            or jsonb_array_length(v_row -> 'components') = 0 then
            raise exception 'invalid_terms: crate row' using errcode = 'ALM05';
        end if;
    end loop;
    perform 1 from public.products where id in (
        select (l ->> 'product_id')::bigint from jsonb_array_elements(p_terms -> 'lines') l
        union select (c ->> 'product_id')::bigint from jsonb_array_elements(v_crates) r,
            jsonb_array_elements(r -> 'components') c) order by id for update;
    for v_line in select value from jsonb_array_elements(p_terms -> 'lines') loop
        select * into v_product from public.products where id = (v_line ->> 'product_id')::bigint;
        v_quantity := (v_line ->> 'quantity')::integer;
        v_price := (v_line ->> 'unit_price_minor')::bigint;
        if not found or v_quantity is null or v_quantity <= 0 or v_price is null then
            raise exception 'invalid_terms: line' using errcode = 'ALM05';
        end if;
        if v_price <> v_product.sell_minor then
            raise exception 'stale_review' using errcode = 'ALM03';
        end if;
        v_pack := coalesce((select pack from public.checkout_terms where product_id = v_product.id), 1);
        v_pieces := v_quantity::bigint * v_pack;
        v_demands := v_demands || jsonb_build_array(jsonb_build_object('product_id', v_product.id,
            'quantity', v_quantity, 'pieces', v_pieces, 'pack', v_pack, 'price', v_price));
        v_loading_demands := v_loading_demands || jsonb_build_array(jsonb_build_array(v_pieces, v_pack));
        v_total := v_total + v_price * v_quantity;
    end loop;
    for v_row in select value from jsonb_array_elements(v_crates) loop
        for v_comp in select value from jsonb_array_elements(v_row -> 'components') loop
            select * into v_product from public.products where id = (v_comp ->> 'product_id')::bigint;
            if not found or (v_comp ->> 'quantity')::integer is null
                or (v_comp ->> 'quantity')::integer <= 0 or (v_comp ->> 'piece')::boolean is null then
                raise exception 'invalid_terms: component terms' using errcode = 'ALM05';
            end if;
            v_pack := coalesce((select pack from public.checkout_terms where product_id = v_product.id), 1);
            v_pieces := (v_comp ->> 'quantity')::bigint * (v_row ->> 'quantity')::bigint
                * case when (v_comp ->> 'piece')::boolean then 1 else v_pack end;
            v_packs := v_packs || to_jsonb(case when (v_comp ->> 'piece')::boolean then v_pack else 1 end);
            v_demands := v_demands || jsonb_build_array(jsonb_build_object('product_id', v_product.id,
                'quantity', v_pieces, 'pieces', v_pieces, 'pack', v_pack, 'price', 0));
            v_loading_demands := v_loading_demands || jsonb_build_array(jsonb_build_array(v_pieces, v_pack));
        end loop;
        v_total := v_total + (v_row ->> 'rate_minor')::bigint * (v_row ->> 'quantity')::bigint;
        v_rows := v_rows || jsonb_build_array(jsonb_build_object('quantity', (v_row ->> 'quantity')::integer,
            'components', (select jsonb_agg(jsonb_build_array((c ->> 'product_id')::bigint,
                (c ->> 'quantity')::integer, (c ->> 'piece')::boolean) order by n)
                from jsonb_array_elements(v_row -> 'components') with ordinality t(c, n)),
            'name', v_row ->> 'name', 'rate', (v_row ->> 'rate_minor')::bigint));
    end loop;
    v_total := v_total + alm_private.piece_loading(v_loading, v_loading_demands);
    if not exists (select 1 from public.customers where id = p_terms ->> 'customer_id'
        and name = p_terms ->> 'customer') or alm_private.text_date(p_terms -> 'date') is null
        or v_paid < 0 or v_paid > v_total then
        raise exception 'invalid_terms: customer, date or amount paid' using errcode = 'ALM05';
    end if;
    v_rev := alm_private.bump();
    update public.invoice_counters set next_no = next_no + 1 where series = 'sale'
        returning next_no - 1 into v_invoice;
    insert into public.sales(invoice_no, draft_id, total_minor, customer_id, customer_name,
        sale_date, paid_minor, loading_minor, rev, epoch, crate_rows, crate_packs)
    values (v_invoice, v_draft, v_total, p_terms ->> 'customer_id', p_terms ->> 'customer',
        alm_private.text_date(p_terms -> 'date'), v_paid, v_loading, v_rev, alm_private.move(), v_rows, v_packs)
    returning id into v_sale;
    for v_line in select value from jsonb_array_elements(v_demands) loop
        insert into public.sale_lines(sale_id, position, product_id, quantity, unit_price_minor, amount_minor, item,
            piece_qty, pack_size, piece_billing)
        select v_sale, v_position, (v_line ->> 'product_id')::bigint, (v_line ->> 'quantity')::integer,
            (v_line ->> 'price')::bigint, (v_line ->> 'price')::bigint * (v_line ->> 'quantity')::bigint, item,
            (v_line ->> 'pieces')::bigint, (v_line ->> 'pack')::integer, true
        from public.products where id = (v_line ->> 'product_id')::bigint;
        v_line_cost := alm_private.allocate_pieces(v_sale, v_position, (v_line ->> 'product_id')::bigint,
            (v_line ->> 'pieces')::bigint);
        update public.sale_lines set cost_minor = v_line_cost, cost_basis_minor = v_line_cost,
            cost_basis_pieces = piece_qty
            where sale_id = v_sale and position = v_position;
        update public.products set rev = v_rev where id = (v_line ->> 'product_id')::bigint;
        if v_line_cost is null then v_known := false; else v_cost := v_cost + v_line_cost; end if;
        v_position := v_position + 1;
    end loop;
    update public.sales set cost_minor = case when v_known then v_cost end where id = v_sale;
    v_receipt := jsonb_build_object('draft_id', v_draft, 'invoice', v_invoice,
        'quantity', alm_private.piece_packet_count(v_loading_demands), 'total_minor', v_total);
    if p_command_terms is null then
        insert into public.sale_requests(request_id, terms, sale_id, receipt)
            values (p_request_id, p_terms, v_sale, v_receipt);
    else
        perform alm_private.record(p_request_id, 'sell_crate', p_command_terms, v_receipt);
    end if;
    return v_receipt;
end;
$$;

create or replace function alm_private.post_sale_body(p_request_id text, p_terms jsonb)
returns jsonb language plpgsql set search_path = '' as $$
begin
    return alm_private.post_piece_sale_body(p_request_id, p_terms, null);
end;
$$;

alter function alm_private.edit_mixed_sale_body(text, jsonb) rename to edit_mixed_sale_packets_body;

create function alm_private.edit_mixed_sale_body(p_request_id text, p_terms jsonb)
returns jsonb language plpgsql set search_path = '' as $$
#variable_conflict use_variable
declare
    s public.sales%rowtype;
    l record;
    e jsonb;
    r jsonb;
    c jsonb;
    rows_new jsonb := '[]';
    targets jsonb := '[]';
    loads jsonb := '[]';
    ordinary integer;
    idx integer := 0;
    quantity integer;
    rate bigint;
    pieces bigint;
    new_pieces bigint;
    total bigint := 0;
    rev bigint;
    new_cost bigint;
    total_cost bigint := 0;
    known boolean := true;
begin
    select * into s from public.sales where draft_id = p_terms ->> 'draft_id' for update;
    if not exists (select 1 from public.sale_lines where sale_id = s.id and piece_billing) then
        return alm_private.edit_mixed_sale_packets_body(p_request_id, p_terms);
    end if;
    if s.cancelled then raise exception 'invalid_state' using errcode = 'ALM08'; end if;
    ordinary := (select count(*) from public.sale_lines where sale_id = s.id)
        - alm_private.crate_components(s.crate_rows);
    if jsonb_typeof(p_terms -> 'lines') is distinct from 'array'
        or jsonb_array_length(p_terms -> 'lines') <> ordinary + jsonb_array_length(s.crate_rows) then
        perform alm_private.invalid('lines');
    end if;
    for l in select sl.*, sl.piece_qty as pieces, sl.pack_size as pack from public.sale_lines sl
        where sl.sale_id = s.id and sl.position < ordinary order by sl.position loop
        e := p_terms -> 'lines' -> idx;
        quantity := (e ->> 'quantity')::integer; rate := (e ->> 'rate_minor')::bigint;
        if quantity is null or quantity <= 0 or rate is null or rate < 0 then
            perform alm_private.invalid('line');
        end if;
        pieces := quantity::bigint * l.pack;
        targets := targets || jsonb_build_array(pieces);
        loads := loads || jsonb_build_array(jsonb_build_array(pieces, l.pack));
        total := total + quantity * rate;
        idx := idx + 1;
    end loop;
    for r in select value from jsonb_array_elements(s.crate_rows) loop
        e := p_terms -> 'lines' -> idx;
        quantity := (e ->> 'quantity')::integer; rate := (e ->> 'rate_minor')::bigint;
        if quantity is null or quantity <= 0 or rate is null or rate < 0 then
            perform alm_private.invalid('line');
        end if;
        total := total + quantity * rate;
        for c in select value from jsonb_array_elements(r -> 'components') loop
            select sl.pack_size as pack into strict l from public.sale_lines sl
                where sl.sale_id = s.id and sl.position = jsonb_array_length(targets);
            pieces := (c ->> 1)::bigint * quantity * case when (c ->> 2)::boolean then 1 else l.pack end;
            targets := targets || jsonb_build_array(pieces);
            loads := loads || jsonb_build_array(jsonb_build_array(pieces, l.pack));
        end loop;
        rows_new := rows_new || jsonb_build_array(r || jsonb_build_object('quantity', quantity, 'rate', rate));
        idx := idx + 1;
    end loop;
    total := total + alm_private.piece_loading(s.loading_minor, loads);
    if total < s.paid_minor then raise exception 'invalid_terms: below paid' using errcode = 'ALM05'; end if;
    perform 1 from public.products where id in (select product_id from public.sale_lines
        where sale_id = s.id) order by id for update;
    rev := alm_private.bump();
    for l in select sl.*, sl.piece_qty as pieces, sl.pack_size as pack from public.sale_lines sl
        where sl.sale_id = s.id order by sl.position loop
        new_pieces := (targets ->> l.position)::bigint;
        if new_pieces > l.pieces then
            perform alm_private.allocate_pieces(s.id, l.position, l.product_id, new_pieces - l.pieces);
        elsif new_pieces < l.pieces then
            perform alm_private.release_pieces(s.id, l.position, l.product_id, l.pieces - new_pieces);
        end if;
        new_cost := case when l.cost_basis_numerator is null then null else
            div(2 * l.cost_basis_numerator * new_pieces + l.cost_basis_denominator * l.cost_basis_pieces,
                2 * l.cost_basis_denominator * l.cost_basis_pieces)::bigint end;
        if new_cost is null then known := false; else total_cost := total_cost + new_cost; end if;
        if l.position < ordinary then
            e := p_terms -> 'lines' -> l.position;
            quantity := (e ->> 'quantity')::integer; rate := (e ->> 'rate_minor')::bigint;
            update public.sale_lines set quantity = quantity, unit_price_minor = rate,
                amount_minor = quantity::bigint * rate, cost_minor = new_cost, piece_qty = new_pieces
                where sale_id = s.id and position = l.position;
        else
            update public.sale_lines set quantity = new_pieces::integer, cost_minor = new_cost, piece_qty = new_pieces
                where sale_id = s.id and position = l.position;
        end if;
        update public.products set rev = rev where id = l.product_id;
    end loop;
    update public.sales set total_minor = total, cost_minor = case when known then total_cost end,
        crate_rows = rows_new, rev = rev, epoch = alm_private.move() where id = s.id;
    return alm_private.record(p_request_id, 'edit_sale', p_terms,
        jsonb_build_object('draft_id', s.draft_id, 'invoice', s.invoice_no,
            'quantity', alm_private.piece_packet_count(loads), 'total_minor', total));
end;
$$;

create or replace function alm_private.sell_crate_api(p_request_id text, p_terms jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
    done jsonb;
    template public.crate_templates%rowtype;
    components jsonb;
    sale_terms jsonb;
    receipt jsonb;
    loading bigint;
begin
    perform alm_private.require_member();
    if p_request_id is null or p_terms ->> 'draft_id' is null
        or (p_terms ->> 'quantity')::integer is null or (p_terms ->> 'quantity')::integer <= 0
        or (p_terms ->> 'paid_minor')::bigint is null or p_terms -> 'rate_minor' is null then
        raise exception 'invalid_terms' using errcode = 'ALM05';
    end if;
    done := alm_private.replay(p_request_id, 'sell_crate', p_terms);
    if done is not null then return done; end if;
    select * into template from public.crate_templates where id = (p_terms ->> 'template')::bigint;
    if not found then raise exception 'not_found: crate' using errcode = 'ALM07'; end if;
    select coalesce(jsonb_agg(jsonb_build_object('product_id', product_id, 'quantity', quantity,
        'piece', piece) order by position), '[]') into components
        from public.crate_components where crate_id = template.id;
    if template.price_minor <> (p_terms ->> 'rate_minor')::bigint
        or components <> coalesce(p_terms -> 'components', '[]') then
        raise exception 'stale_review' using errcode = 'ALM03';
    end if;
    select loading_minor into loading from public.authority_state where id = 1;
    sale_terms := p_terms || jsonb_build_object('lines', '[]'::jsonb, 'loading_minor', loading,
        'crates', jsonb_build_array(jsonb_build_object('name', template.name,
            'rate_minor', template.price_minor, 'quantity', (p_terms ->> 'quantity')::integer,
            'components', components)));
    receipt := alm_private.post_piece_sale_body(p_request_id, sale_terms, p_terms);
    perform alm_private.after_bill(p_terms ->> 'draft_id');
    return receipt;
end;
$$;

revoke all on all functions in schema alm_private from public, anon, authenticated;
