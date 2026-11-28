-- Enrich the production book before the existing role redaction and delta hashing.
alter table public.purchase_receipts add column pack_size integer check (pack_size > 0),
    add column inventory_product bigint,
    add column inventory_recorded boolean not null default false;

create function alm_private.receipt_pack_snapshot() returns trigger
language plpgsql set search_path = '' as $$
begin
    select p.id, p.pack_size into new.inventory_product, new.pack_size from public.purchase_lines l
        join public.products p on p.id = l.product_id
        where l.po_id = new.po_id and l.position = new.position;
    new.inventory_recorded := true;
    return new;
end;
$$;

create trigger receipt_pack_snapshot before insert on public.purchase_receipts
for each row execute function alm_private.receipt_pack_snapshot();

create function alm_private.piece_whole(p_demands jsonb)
returns bigint language plpgsql immutable set search_path = '' as $$
declare
    x jsonb;
    n numeric := 0;
    d numeric := 1;
    a numeric;
    b numeric;
    t numeric;
begin
    for x in select value from jsonb_array_elements(p_demands) loop
        n := n * (x ->> 1)::numeric + (x ->> 0)::numeric * d;
        d := d * (x ->> 1)::numeric;
        a := n; b := d;
        while b <> 0 loop t := mod(a, b); a := b; b := t; end loop;
        n := div(n, a); d := div(d, a);
    end loop;
    return div(n, d)::bigint;
end;
$$;

alter function alm_private.owner_book() rename to owner_book_before_pieces;

create function alm_private.owner_book()
returns jsonb language sql stable set search_path = '' as $$
    with book as (select alm_private.owner_book_before_pieces() as value), products as (
    select jsonb_set(value, '{products}', coalesce((
        select jsonb_agg(e || jsonb_build_object(
            'piece_qty', p.piece_qty,
            'pack_size', p.pack_size,
            'lots', coalesce((select jsonb_agg(jsonb_build_array(l.received_on, l.remaining,
                l.unit_cost_minor, l.piece_qty, l.pack_size) order by l.id)
                from public.product_lots l where l.product_id = p.id), '[]'::jsonb),
            'counts', coalesce((select jsonb_agg(jsonb_build_object('date', c.count_date,
                'from', c.from_qty, 'to', c.to_qty, 'delta', c.to_qty - c.from_qty,
                'reason', c.reason, 'note', c.note,
                'pieces', jsonb_build_array(c.from_piece_qty, c.to_piece_qty, c.pack_size))
                order by c.id) from public.stock_counts c where c.product_id = p.id), '[]'::jsonb))
            order by t.ord)
        from jsonb_array_elements(value -> 'products') with ordinality t(e, ord)
        join public.products p on p.id = (e ->> 'id')::bigint), '[]'::jsonb)) as value
    from book)
    select jsonb_set(value, '{purchasing,orders}', coalesce((select jsonb_agg(
        o || jsonb_build_object('lines', coalesce((select jsonb_agg(
            line || jsonb_build_object('receipts', coalesce((select jsonb_agg(
                jsonb_build_array(r.receipt_date, r.quantity, r.rate_minor,
                    case when not r.inventory_recorded then null
                        when r.inventory_product is null then 'false'::jsonb
                        else jsonb_build_array(r.inventory_product, r.pack_size) end)
                order by r.seq) from public.purchase_receipts r
                where r.po_id = (o ->> 'id')::bigint and r.position = ln - 1), '[]'::jsonb))
            order by ln) from jsonb_array_elements(o -> 'lines') with ordinality q(line, ln)), '[]'::jsonb))
        order by onum) from jsonb_array_elements(value #> '{purchasing,orders}')
            with ordinality t(o, onum)), '[]'::jsonb)) from products;
$$;

alter function alm_private.crate_rows(jsonb) rename to crate_rows_before_pieces;

create function alm_private.crate_rows(p_out jsonb)
returns jsonb language plpgsql stable set search_path = '' as $$
declare
    v_out jsonb := alm_private.crate_rows_before_pieces(p_out);
    v_sales jsonb;
begin
    select coalesce(jsonb_agg(e || jsonb_build_object(
        'quantity', alm_private.piece_whole(coalesce((select jsonb_agg(
            jsonb_build_array(l.piece_qty, l.pack_size) order by l.position)
            from public.sale_lines l where l.sale_id = s.id), '[]'::jsonb)),
        'crate_packs', case when s.crate_rows = '[]'::jsonb then null
            when s.crate_rows is not null and exists (select 1 from public.sale_lines l
                    where l.sale_id = s.id and l.piece_billing) then
                (select jsonb_agg(l.pack_size order by l.position) from public.sale_lines l
                    where l.sale_id = s.id and l.position >=
                        (select count(*) from public.sale_lines n where n.sale_id = s.id)
                            - alm_private.crate_components(s.crate_rows))
            else s.crate_packs end,
        'checkout', case when exists (select 1 from public.command_requests r
                where r.command = 'sell_crate' and r.terms ->> 'draft_id' = s.draft_id)
            then jsonb_build_object('lines', '[]'::jsonb, 'loading', s.loading_minor)
            else e -> 'checkout' end,
        'allocations', coalesce((select jsonb_agg(jsonb_build_array(
                a.position, l.product_id, l.idx,
                (a.piece_qty + sl.pack_size - 1) / sl.pack_size,
                case when l.unit_cost_minor is not null then
                    div(2 * a.piece_qty::numeric * l.unit_cost_minor + l.pack_size,
                        2 * l.pack_size)::bigint end,
                a.piece_qty, sl.pack_size,
                case when sl.cost_basis_numerator is not null and sl.cost_basis_denominator is not null
                    then jsonb_build_array(sl.cost_basis_numerator::numeric(1000,0)::text,
                        sl.cost_basis_denominator::numeric(1000,0)::text, sl.cost_basis_pieces)
                end) order by a.position, l.product_id, l.idx)
            from public.sale_line_lots a
            join public.sale_lines sl on sl.sale_id = a.sale_id and sl.position = a.position
            join (select id, product_id, pack_size, unit_cost_minor,
                    row_number() over (partition by product_id order by id) - 1 as idx
                from public.product_lots) l on l.id = a.lot_id
            where a.sale_id = s.id), '[]'::jsonb)) order by ord), '[]'::jsonb)
    into v_sales
    from jsonb_array_elements(v_out #> '{rows,owner,book,sales}') with ordinality t(e, ord)
    join public.sales s on s.draft_id = e ->> 'draft';
    v_out := jsonb_set(v_out, '{rows,owner,book,sales}', v_sales);
    v_out := jsonb_set(v_out, '{rows,sales}', coalesce((select jsonb_agg(
        e || jsonb_build_object('packets', alm_private.piece_whole(coalesce((
            select jsonb_agg(jsonb_build_array(l.piece_qty, l.pack_size) order by l.position)
            from public.sale_lines l where l.sale_id = s.id), '[]'::jsonb))) order by t.ord)
        from jsonb_array_elements(v_out #> '{rows,sales}') with ordinality t(e, ord)
        join public.sales s on s.draft_id = e ->> 'draft_id'), '[]'::jsonb));
    if v_out #> '{rows,owner,stock_value}' is not null then
        v_out := jsonb_set(v_out, '{rows,owner,stock_value}', coalesce((select to_jsonb(
            case when bool_and(l.unit_cost_minor is not null) then sum(
                div(2 * l.piece_qty::numeric * l.unit_cost_minor + l.pack_size, 2 * l.pack_size))::bigint
            when count(*) = 0 then 0 end)
            from public.product_lots l where l.piece_qty > 0), 'null'::jsonb));
    end if;
    return v_out;
end;
$$;

do $migration$
declare
    source text := pg_get_functiondef('alm_private.allocate_pieces(bigint,integer,bigint,bigint)'::regprocedure);
    old_text text := $old$            n := n * l.pack_size + taken::numeric * l.unit_cost_minor * d;
            d := d * l.pack_size;
            a := n; b := d;
            while b <> 0 loop t := mod(a, b); a := b; b := t; end loop;
            n := div(n, a); d := div(d, a);$old$;
    new_text text := $new$            a := d; b := l.pack_size;
            while b <> 0 loop t := mod(a, b); a := b; b := t; end loop;
            n := n * div(l.pack_size, a) + taken::numeric * l.unit_cost_minor * div(d, a);
            d := d * div(l.pack_size, a);$new$;
begin
    if (length(source) - length(replace(source, old_text, ''))) / length(old_text) <> 1 then
        raise exception 'piece projection: allocator body does not match';
    end if;
    execute replace(source, old_text, new_text);
end;
$migration$;

do $migration$
declare
    source text := pg_get_functiondef('alm_private.edit_mixed_sale_body(text,jsonb)'::regprocedure);
    old_text text := $old$        new_pieces := (targets ->> l.position)::bigint;$old$;
    new_text text := $new$        if not l.frozen then
            update public.sale_lines set frozen = true,
                frozen_unit = case when l.cost_minor is null then null else
                    div(2 * l.cost_minor::numeric + l.pieces, 2 * l.pieces)::bigint end
                where sale_id = s.id and position = l.position;
        end if;
        new_pieces := (targets ->> l.position)::bigint;$new$;
begin
    if (length(source) - length(replace(source, old_text, ''))) / length(old_text) <> 1 then
        raise exception 'piece projection: edit body does not match';
    end if;
    execute replace(source, old_text, new_text);
end;
$migration$;

do $migration$
declare
    source text := pg_get_functiondef('alm_private.manager_book(jsonb,date)'::regprocedure);
    old_text text := 'jsonb_build_array(r -> 0, r -> 1)';
    new_text text := 'jsonb_build_array(r -> 0, r -> 1, null, r -> 3)';
begin
    if (length(source) - length(replace(source, old_text, ''))) / length(old_text) <> 1 then
        raise exception 'piece projection: manager receipt body does not match';
    end if;
    execute replace(source, old_text, new_text);
end;
$migration$;

-- Initial checkout terms interpret existing packet stock in the first declared pack.
-- Later pack changes must not rewrite historical quantities or lot snapshots.
do $migration$
declare
    fn regprocedure;
    source text;
    old_text text := 'if new.pack_size is distinct from old.pack_size then';
    new_text text := 'if new.pack_size is distinct from old.pack_size and pg_trigger_depth() < 2 then';
begin
    foreach fn in array array['alm_private.lot_piece_sync()'::regprocedure,
        'alm_private.allocation_piece_sync()'::regprocedure,
        'alm_private.sale_line_piece_sync()'::regprocedure] loop
        source := pg_get_functiondef(fn);
        if (length(source) - length(replace(source, old_text, ''))) / length(old_text) <> 1 then
            raise exception 'piece projection: pack trigger % does not match', fn;
        end if;
        execute replace(source, old_text, new_text);
    end loop;
end;
$migration$;

create or replace function alm_private.checkout_pack_sync() returns trigger
language plpgsql set search_path = '' as $$
begin
    if tg_op = 'DELETE' then
        update public.products set pack_size = 1 where id = old.product_id;
        return old;
    end if;
    if tg_op = 'INSERT' then
        update public.product_lots set piece_qty = piece_qty * new.pack, pack_size = new.pack
            where product_id = new.product_id;
        update public.sale_line_lots a set piece_qty = a.piece_qty * new.pack, pack_size = new.pack
            from public.product_lots l where l.id = a.lot_id and l.product_id = new.product_id;
        update public.sale_lines set piece_qty = piece_qty * new.pack, pack_size = new.pack,
            cost_basis_pieces = cost_basis_pieces * new.pack
            where product_id = new.product_id;
        update public.stock_counts set from_piece_qty = from_piece_qty * new.pack,
            to_piece_qty = to_piece_qty * new.pack, pack_size = new.pack
            where product_id = new.product_id;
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

revoke all on function alm_private.owner_book_before_pieces() from public, anon, authenticated;
revoke all on function alm_private.piece_whole(jsonb) from public, anon, authenticated;
revoke all on function alm_private.receipt_pack_snapshot() from public, anon, authenticated;
revoke all on function alm_private.owner_book() from public, anon, authenticated;
revoke all on function alm_private.crate_rows_before_pieces(jsonb) from public, anon, authenticated;
revoke all on function alm_private.crate_rows(jsonb) from public, anon, authenticated;
