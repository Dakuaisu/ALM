begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

select set_config('request.jwt.claims', '{"sub":"piece-owner","app_metadata":{"role":"owner"}}', true);
insert into public.products (id, item, sell_minor, buy_minor, stock)
values (98761, 'Synthetic Piece Product', 100, 60, 0);
insert into public.checkout_terms (product_id, pack, piece_minor, case_minor)
values (98761, 12, 10, 100);
update public.products set stock = 2 where id = 98761;
insert into public.product_lots (product_id, remaining, unit_cost_minor) values (98761, 2, 60);
select is((select piece_qty from public.products where id = 98761), 24::bigint, 'packet stock converts to pieces');
select public.count_stock('piece-count', '{"product_id":98761,"counted_piece_qty":19,"on_hand_piece_qty":24,"date":"2026-01-01","reason":"count"}');
select is((select piece_qty from public.products where id = 98761), 19::bigint, 'count records exact stock');
select is((select piece_qty from public.product_lots where product_id = 98761), 19::bigint, 'count removes exact FIFO pieces');
select is((select from_piece_qty - to_piece_qty from public.stock_counts where product_id = 98761), 5::bigint, 'count audit retains exact change');
select is((select stock from public.products where id = 98761), 1, 'legacy stock exposes complete packets');

select public.save_purchase_order('piece-po', '{"supplier":{"id":null,"name":"Synthetic Depot"},"date":"2026-01-01","note":"","lines":[{"item":"Synthetic Piece Product","product_id":98761,"ordered":4,"rate_minor":60}]}');
select set_config('request.jwt.claims', '{"sub":"piece-manager","app_metadata":{"role":"manager"}}', true);
select public.receive_purchase_order('piece-receive', jsonb_build_object('po', (select max(id) from public.purchase_orders),
    'date', '2026-01-01', 'today', '2026-01-01', 'lines', '[{"quantity":2}]'::jsonb, 'remaining', '[4]'::jsonb));
select is((select piece_qty from public.products where id = 98761), 43::bigint, 'receiving preserves partial stock and adds packets as pieces');
select is((select piece_qty from public.product_lots where product_id = 98761 order by id desc limit 1), 24::bigint, 'receipt lot freezes its pack');
select is((select pack_size from public.product_lots where product_id = 98761 order by id desc limit 1), 12, 'receipt pack is captured');
select ok(not (public.pull_projection(null)::text ~ 'unit_cost_minor|from_piece_qty|to_piece_qty'), 'manager projection hides lot and count details');

select set_config('request.jwt.claims', '{"sub":"piece-owner","app_metadata":{"role":"owner"}}', true);
insert into public.customers (id, name) values ('piece-customer', 'Synthetic Customer');
select public.post_sale('piece-sale', '{"draft_id":"tap:piece-draft-1","lines":[{"product_id":98761,"quantity":1,"unit_price_minor":100}],"customer_id":"piece-customer","customer":"Synthetic Customer","date":"2026-01-01","paid_minor":10}');
update public.product_lots set piece_qty = piece_qty + 7 where id = (select lot_id from public.sale_line_lots a join public.sales s on s.id = a.sale_id where s.draft_id = 'tap:piece-draft-1');
update public.products set piece_qty = piece_qty + 7 where id = 98761;
update public.sale_line_lots set piece_qty = 5 where sale_id = (select id from public.sales where draft_id = 'tap:piece-draft-1');
update public.sale_lines set piece_qty = 5 where sale_id = (select id from public.sales where draft_id = 'tap:piece-draft-1');
select set_config('request.jwt.claims', '{"sub":"piece-manager","app_metadata":{"role":"manager"}}', true);
select public.set_sale_cancelled('piece-cancel', '{"draft_id":"tap:piece-draft-1","cancel":true}');
select is((select piece_qty from public.products where id = 98761), 43::bigint, 'manager cancellation returns exact allocated pieces');
select throws_ok($$select public.set_sale_cancelled('piece-denied', '{"draft_id":"tap:piece-draft-1","cancel":false}')$$, 'ALM06', null, 'manager cannot restore');
select set_config('request.jwt.claims', '{"sub":"piece-owner","app_metadata":{"role":"owner"}}', true);
select public.set_sale_cancelled('piece-restore', '{"draft_id":"tap:piece-draft-1","cancel":false}');
select is((select piece_qty from public.products where id = 98761), 38::bigint, 'owner restoration consumes exact allocated pieces');
select is((select sum(piece_qty) from public.product_lots where product_id = 98761), 38::numeric, 'lots reconcile after restoration');

select * from finish();
rollback;
