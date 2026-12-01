begin;
select plan(8);
select set_config('request.jwt.claims', '{"sub":"inventory-owner","app_metadata":{"role":"owner"}}', true);

insert into public.products (id, item, sell_minor, stock) values
    (100, 'Synthetic six-pack', 100, 5), (101, 'Synthetic three-pack', 80, 3);
insert into public.product_lots (product_id, remaining, unit_cost_minor)
    values (100, 5, 60), (101, 3, 40);
insert into public.checkout_terms values (100, 6, 20, 100), (101, 3, 30, 80);
select is((select piece_qty from public.products where id = 101), 9::bigint,
    'the first pack declaration converts legacy packets to pieces');
insert into public.customers (id, name) values ('inventory-buyer', 'Synthetic Buyer');
select public.post_sale('pack-sale', '{"draft_id":"15","lines":[],"customer_id":"inventory-buyer","customer":"Synthetic Buyer","date":"2025-04-30","crates":[{"name":"Mix","quantity":1,"rate_minor":100,"components":[{"product_id":100,"quantity":3,"piece":true},{"product_id":101,"quantity":1,"piece":true}]}]}');
select public.count_stock('pack-correction', '{"product_id":101,"counted_piece_qty":7,"on_hand_piece_qty":8,"date":"2025-05-01"}');

create temp table six_before as select movement, (select jsonb_agg(to_jsonb(l) order by id)
    from public.product_lots l where product_id = 100) as lots from public.authority_state;
select public.count_stock('same-count', '{"product_id":100,"counted":4,"on_hand":4,"fridge":2,"date":"2025-05-01"}');
select ok((select piece_qty = 27 and stock = 4 and fridge = 2 from public.products where id = 100),
    'the unchanged packet count keeps loose pieces and updates the fridge');
select is((select jsonb_agg(to_jsonb(l) order by id) from public.product_lots l where product_id = 100),
    (select lots from six_before), 'the same count leaves every lot intact');
select ok((select movement from public.authority_state) = (select movement from six_before)
    and not exists (select 1 from public.stock_counts where product_id = 100)
    and not exists (select 1 from public.activity where kind = 'adjust' and subject = 'Synthetic six-pack'),
    'there is no movement, epoch bump or stock activity for a fridge-only count');
select public.count_stock('piece-count', '{"product_id":100,"counted_piece_qty":26,"on_hand_piece_qty":27,"date":"2025-05-01"}');
select is((select detail from public.activity where kind = 'adjust' and subject = 'Synthetic six-pack'),
    '4 + 3pc → 4 + 2pc', 'a piece movement is logged even when the number of full packets is unchanged');

create function pg_temp.three_history() returns jsonb language sql as $$
    select jsonb_build_array(
        (select piece_qty from public.products where id = 101),
        (select jsonb_agg(to_jsonb(l) order by id) from public.product_lots l where product_id = 101),
        (select jsonb_agg(to_jsonb(a) order by sale_id, position, lot_id) from public.sale_line_lots a
            where lot_id in (select id from public.product_lots where product_id = 101)),
        (select jsonb_agg(to_jsonb(s) order by sale_id, position) from public.sale_lines s where product_id = 101),
        (select jsonb_agg(to_jsonb(c) order by id) from public.stock_counts c where product_id = 101));
$$;
create temp table three_before as select pg_temp.three_history() as history;
delete from public.checkout_terms where product_id = 101;
insert into public.checkout_terms values (101, 3, 30, 80);
select is(pg_temp.three_history(), (select history from three_before), 'reinsertion keeps all quantities and snapshots');
delete from public.checkout_terms where product_id = 101;
insert into public.checkout_terms values (101, 4, 20, 80);
select is(pg_temp.three_history(), (select history from three_before), 'a different pack keeps all quantities and snapshots');
select ok((select stock = 1 and pack_size = 4 and piece_qty = 7 from public.products where id = 101),
    'only the current pack and derived display count change');
select * from finish();
rollback;
