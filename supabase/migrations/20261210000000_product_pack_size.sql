-- Products: Pcs/Packet (the HTML's editProduct `packetQty`, a positive whole number). A save
-- naming `pack` sets the product's pack through checkout_terms, as the authority's pack has been
-- declared so far: the checkout_pack_sync trigger keeps products.pack_size and converts the
-- packets on hand into pieces on a product's first declaration. After that, DEC-035 keeps stock
-- in the pack it came in, so a declared pack changes only while no pieces are on hand. A save
-- without `pack` (or with null), as older devices send, leaves the pack as it is.
create or replace function alm_private.save_product_api(p_request_id text, p_terms jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_id bigint;
    v_buy bigint;
    v_out jsonb;
    v_pack integer;
    v_product public.products%rowtype;
begin
    perform alm_private.require_owner();
    v_out := alm_private.replay(p_request_id, 'save_product', p_terms);
    if v_out is not null then return v_out; end if;
    v_id := (p_terms ->> 'id')::bigint;
    if jsonb_typeof(p_terms -> 'pack') is distinct from 'null' and p_terms ? 'pack' then
        if jsonb_typeof(p_terms -> 'pack') <> 'number'
            or (p_terms ->> 'pack') !~ '^[1-9][0-9]{0,9}$'
            or (p_terms ->> 'pack')::bigint > 2147483647 then
            perform alm_private.invalid('Pcs/Packet must be a whole number.');
        end if;
        v_pack := (p_terms ->> 'pack')::integer;
    end if;
    select buy_minor into v_buy from public.products where id = v_id for update;
    if (p_terms ->> 'new')::boolean and (
        exists (select 1 from public.purchase_lines where product_id = v_id)
        or exists (select 1 from public.purchase_receipts
            where inventory_recorded and inventory_product = v_id)
    ) then
        raise exception 'invalid_state: retained purchase product ID' using errcode = 'ALM08';
    end if;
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
    if v_pack is not null then
        select * into v_product from public.products where id = v_id;
        if v_pack <> v_product.pack_size then
            if v_product.piece_qty <> 0 and (v_product.checkout_pack_declared
                    or exists (select 1 from public.checkout_terms where product_id = v_id)) then
                perform alm_private.invalid('Pcs/Packet can only change when this product has no stock on hand (stock keeps the pack size it came in).');
            end if;
            insert into public.checkout_terms (product_id, pack, piece_minor, case_minor)
                values (v_id, v_pack, (v_product.sell_minor + v_pack / 2) / v_pack,
                    v_product.sell_minor)
                on conflict (product_id) do update set pack = excluded.pack,
                    piece_minor = excluded.piece_minor, case_minor = excluded.case_minor;
        end if;
    end if;
    return v_out;
end;
$$;
