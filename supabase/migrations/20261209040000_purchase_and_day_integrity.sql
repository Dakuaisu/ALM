-- The receiving body creates each lot at that receipt's effective cost: a typed rate,
-- then the order rate, then the pre-receipt average when neither supplies a price.
do $migration$
declare
    source text := pg_get_functiondef('alm_private.receive_purchase_order_body(text,jsonb)'::regprocedure);
    old_cost text := 'values (v_product, v_day, v_quantity, v_line.rate_minor);';
begin
    if (length(source) - length(replace(source, old_cost, ''))) / length(old_cost) <> 1 then
        raise exception 'receive lot cost not found';
    end if;
    execute replace(source, old_cost, $replace$values (v_product, v_day, v_quantity,
                coalesce(nullif(v_line.rate_minor, 0),
                    (select coalesce(purchase_avg_minor, purchase_buy_minor) from public.products where id = v_product), 0));$replace$);
end;
$migration$;

-- An actionable order or crate is still using the identity even before it appears on a bill.
do $migration$
declare
    source text := pg_get_functiondef('alm_private.delete_product_api(text,jsonb)'::regprocedure);
    old_guard text := 'if exists (select 1 from public.sale_lines where product_id = v_id) then';
begin
    if (length(source) - length(replace(source, old_guard, ''))) / length(old_guard) <> 1 then
        raise exception 'product use guard not found';
    end if;
    execute replace(source, old_guard, $replace$if exists (select 1 from public.sale_lines where product_id = v_id)
        or exists (select 1 from public.purchase_lines where product_id = v_id and ordered > received + closed)
        or exists (select 1 from public.crate_components where product_id = v_id) then$replace$);
end;
$migration$;
