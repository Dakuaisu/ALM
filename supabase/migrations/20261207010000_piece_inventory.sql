-- Piece quantities are authoritative. Existing packet columns remain available to older
-- clients; a partial packet is projected as the number of complete packets.
-- Historical packet quantities are interpreted using the product's current checkout pack:
-- earlier migrations did not record a pack on stock or lot allocations.
alter table public.products add column piece_qty bigint;
alter table public.products add column pack_size integer;
alter table public.product_lots add column piece_qty bigint;
alter table public.product_lots add column pack_size integer;
alter table public.sale_line_lots add column piece_qty bigint;
alter table public.sale_line_lots add column pack_size integer;
alter table public.sale_lines add column piece_qty bigint;
alter table public.sale_lines add column pack_size integer;
alter table public.stock_counts add column from_piece_qty bigint;
alter table public.stock_counts add column to_piece_qty bigint;
alter table public.stock_counts add column pack_size integer;

update public.products p set pack_size = coalesce(t.pack, 1),
    piece_qty = p.stock::bigint * coalesce(t.pack, 1)
from (select p2.id, c.pack from public.products p2
      left join public.checkout_terms c on c.product_id = p2.id) t
where p.id = t.id;
update public.product_lots l set pack_size = p.pack_size,
    piece_qty = l.remaining::bigint * p.pack_size
from public.products p where p.id = l.product_id;
update public.sale_line_lots a set pack_size = p.pack_size,
    piece_qty = a.quantity::bigint * p.pack_size
from public.product_lots l join public.products p on p.id = l.product_id
where l.id = a.lot_id;
update public.sale_lines l set pack_size = p.pack_size,
    piece_qty = l.quantity::bigint * p.pack_size
from public.products p where p.id = l.product_id;
update public.stock_counts c set pack_size = p.pack_size,
    from_piece_qty = c.from_qty::bigint * p.pack_size,
    to_piece_qty = c.to_qty::bigint * p.pack_size
from public.products p where p.id = c.product_id;

alter table public.products alter column piece_qty set not null,
    alter column pack_size set not null,
    add constraint products_piece_qty_nonnegative check (piece_qty >= 0),
    add constraint products_pack_size_positive check (pack_size > 0);
alter table public.product_lots alter column piece_qty set not null,
    alter column pack_size set not null,
    add constraint product_lots_piece_qty_nonnegative check (piece_qty >= 0),
    add constraint product_lots_pack_size_positive check (pack_size > 0);
alter table public.sale_line_lots alter column piece_qty set not null,
    alter column pack_size set not null,
    add constraint sale_line_lots_piece_qty_positive check (piece_qty > 0),
    add constraint sale_line_lots_pack_size_positive check (pack_size > 0);
alter table public.sale_lines alter column piece_qty set not null,
    alter column pack_size set not null,
    add constraint sale_lines_piece_qty_positive check (piece_qty > 0),
    add constraint sale_lines_pack_size_positive check (pack_size > 0);
alter table public.stock_counts alter column from_piece_qty set not null,
    alter column to_piece_qty set not null, alter column pack_size set not null,
    add constraint stock_counts_piece_qty_nonnegative check (from_piece_qty >= 0 and to_piece_qty >= 0),
    add constraint stock_counts_pack_size_positive check (pack_size > 0);

-- Old writers change packet columns. Translate their delta instead of multiplying the
-- new total, so a pre-existing partial packet is not lost.
create function alm_private.product_piece_sync() returns trigger
language plpgsql set search_path = '' as $$
begin
    if tg_op = 'INSERT' then
        new.pack_size := coalesce(new.pack_size,
            (select pack from public.checkout_terms where product_id = new.id), 1);
        new.piece_qty := coalesce(new.piece_qty, new.stock::bigint * new.pack_size);
    elsif new.piece_qty is not distinct from old.piece_qty and new.stock is distinct from old.stock then
        new.piece_qty := old.piece_qty + (new.stock::bigint - old.stock) * old.pack_size;
    end if;
    new.stock := (new.piece_qty / new.pack_size)::integer;
    return new;
end;
$$;
create trigger product_piece_sync before insert or update on public.products
for each row execute function alm_private.product_piece_sync();

create function alm_private.lot_piece_sync() returns trigger
language plpgsql set search_path = '' as $$
begin
    if tg_op = 'INSERT' then
        new.pack_size := coalesce(new.pack_size,
            (select pack_size from public.products where id = new.product_id));
        new.piece_qty := coalesce(new.piece_qty, new.remaining::bigint * new.pack_size);
    else
        if new.pack_size is distinct from old.pack_size then
            raise exception 'lot pack_size is frozen';
        end if;
        if new.piece_qty is not distinct from old.piece_qty and new.remaining is distinct from old.remaining then
            new.piece_qty := old.piece_qty + (new.remaining::bigint - old.remaining) * old.pack_size;
        end if;
    end if;
    new.remaining := (new.piece_qty / new.pack_size)::integer;
    return new;
end;
$$;
create trigger lot_piece_sync before insert or update on public.product_lots
for each row execute function alm_private.lot_piece_sync();

create function alm_private.allocation_piece_sync() returns trigger
language plpgsql set search_path = '' as $$
begin
    if tg_op = 'INSERT' then
        new.pack_size := coalesce(new.pack_size,
            (select p.pack_size from public.product_lots l
             join public.products p on p.id = l.product_id where l.id = new.lot_id));
        new.piece_qty := coalesce(new.piece_qty, new.quantity::bigint * new.pack_size);
    else
        if new.pack_size is distinct from old.pack_size then
            raise exception 'allocation pack_size is frozen';
        end if;
        if new.piece_qty is not distinct from old.piece_qty and new.quantity is distinct from old.quantity then
            new.piece_qty := old.piece_qty + (new.quantity::bigint - old.quantity) * old.pack_size;
        end if;
    end if;
    -- The old allocation column has a positive constraint; fractional allocations round up.
    new.quantity := (1 + (new.piece_qty - 1) / new.pack_size)::integer;
    return new;
end;
$$;
create trigger allocation_piece_sync before insert or update on public.sale_line_lots
for each row execute function alm_private.allocation_piece_sync();

create function alm_private.sale_line_piece_sync() returns trigger
language plpgsql set search_path = '' as $$
begin
    if tg_op = 'INSERT' then
        new.pack_size := coalesce(new.pack_size,
            (select pack_size from public.products where id = new.product_id));
        new.piece_qty := coalesce(new.piece_qty, new.quantity::bigint * new.pack_size);
    else
        if new.pack_size is distinct from old.pack_size then
            raise exception 'sale line pack_size is frozen';
        end if;
        if new.piece_qty is not distinct from old.piece_qty and new.quantity is distinct from old.quantity then
            new.piece_qty := old.piece_qty + (new.quantity::bigint - old.quantity) * old.pack_size;
        end if;
    end if;
    return new;
end;
$$;
create trigger sale_line_piece_sync before insert or update on public.sale_lines
for each row execute function alm_private.sale_line_piece_sync();

create function alm_private.stock_count_piece_sync() returns trigger
language plpgsql set search_path = '' as $$
begin
    new.pack_size := coalesce(new.pack_size,
        (select pack_size from public.products where id = new.product_id));
    new.from_piece_qty := coalesce(new.from_piece_qty, new.from_qty::bigint * new.pack_size);
    new.to_piece_qty := coalesce(new.to_piece_qty, new.to_qty::bigint * new.pack_size);
    return new;
end;
$$;
create trigger stock_count_piece_sync before insert on public.stock_counts
for each row execute function alm_private.stock_count_piece_sync();

-- Changing checkout terms changes the current display pack, never historical pieces.
create function alm_private.checkout_pack_sync() returns trigger
language plpgsql set search_path = '' as $$
begin
    if tg_op = 'DELETE' then
        update public.products set pack_size = 1 where id = old.product_id;
        return old;
    end if;
    update public.products set pack_size = new.pack where id = new.product_id;
    return new;
end;
$$;
create trigger checkout_pack_sync after insert or update of pack or delete on public.checkout_terms
for each row execute function alm_private.checkout_pack_sync();

create function alm_private.take_lot_pieces(p_product bigint, p_piece_qty bigint)
returns void language plpgsql set search_path = '' as $$
declare
    v_lot record;
    v_left bigint := p_piece_qty;
    v_take bigint;
begin
    if v_left < 0 then
        raise exception 'invalid_terms: piece quantity' using errcode = 'ALM05';
    end if;
    for v_lot in select id, piece_qty from public.product_lots
        where product_id = p_product and piece_qty > 0
        order by received_on nulls first, id for update
    loop
        exit when v_left = 0;
        v_take := least(v_left, v_lot.piece_qty);
        update public.product_lots set piece_qty = piece_qty - v_take where id = v_lot.id;
        v_left := v_left - v_take;
    end loop;
    if v_left <> 0 then
        raise exception 'insufficient_stock' using errcode = 'ALM04';
    end if;
end;
$$;

-- Existing packet count inputs still work; piece inputs permit an exact partial packet.
create or replace function alm_private.count_stock_api(p_request_id text, p_terms jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
    v_done jsonb;
    v_product public.products%rowtype;
    v_counted bigint;
    v_expected bigint;
    v_rev bigint;
begin
    perform alm_private.require_member();
    v_done := alm_private.replay(p_request_id, 'count_stock', p_terms);
    if v_done is not null then return v_done; end if;
    select * into v_product from public.products where id = (p_terms ->> 'product_id')::bigint for update;
    if not found then raise exception 'not_found: product' using errcode = 'ALM07'; end if;
    v_counted := coalesce((p_terms ->> 'counted_piece_qty')::bigint,
        (p_terms ->> 'counted')::bigint * v_product.pack_size);
    v_expected := case when p_terms ? 'on_hand_piece_qty' then (p_terms ->> 'on_hand_piece_qty')::bigint
        when (p_terms ->> 'on_hand')::integer = v_product.stock then v_product.piece_qty end;
    if v_counted is null or v_counted < 0 or coalesce((p_terms ->> 'fridge')::integer, 0) < 0 then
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
        values (v_product.id, alm_private.text_date(p_terms -> 'date'), v_product.stock,
            (v_counted / v_product.pack_size)::integer, p_terms ->> 'reason', p_terms ->> 'note',
            v_product.piece_qty, v_counted, v_product.pack_size);
        if v_counted > v_product.piece_qty then
            insert into public.product_lots (product_id, received_on, remaining, unit_cost_minor, piece_qty, pack_size)
            values (v_product.id, alm_private.text_date(p_terms -> 'date'), 0, null,
                v_counted - v_product.piece_qty, v_product.pack_size);
        else
            perform alm_private.take_lot_pieces(v_product.id, v_product.piece_qty - v_counted);
        end if;
    end if;
    update public.products set piece_qty = v_counted,
        fridge = coalesce((p_terms ->> 'fridge')::integer, fridge), rev = v_rev where id = v_product.id;
    return alm_private.record(p_request_id, 'count_stock', p_terms, '{"done": true}');
end;
$$;

-- Cancellation/restoration must return precisely the pieces allocated, not the rounded
-- compatibility packet quantity. Keep all existing authorization and movement checks.
do $migration$
declare
    v_source text := pg_get_functiondef('alm_private.set_sale_cancelled_body(text,jsonb)'::regprocedure);
    v_old text;
    v_new text;
begin
    for v_old, v_new in select * from (values
        ('select a.lot_id, a.quantity, l.product_id', 'select a.lot_id, a.piece_qty, l.product_id'),
        ('set remaining = remaining + v_held.quantity', 'set piece_qty = piece_qty + v_held.piece_qty'),
        ('set stock = stock + v_held.quantity', 'set piece_qty = piece_qty + v_held.piece_qty'),
        ('select remaining from public.product_lots', 'select piece_qty from public.product_lots'),
        ('select stock from public.products', 'select piece_qty from public.products'),
        ('< v_held.quantity', '< v_held.piece_qty'),
        ('set remaining = remaining - v_held.quantity', 'set piece_qty = piece_qty - v_held.piece_qty'),
        ('set stock = stock - v_held.quantity', 'set piece_qty = piece_qty - v_held.piece_qty')
    ) replacements(old_text, new_text) loop
        if position(v_old in v_source) = 0 then
            raise exception 'piece inventory: cancellation body missing %', v_old;
        end if;
        v_source := replace(v_source, v_old, v_new);
    end loop;
    execute v_source;
end;
$migration$;

revoke all on all functions in schema alm_private from public, anon, authenticated;
