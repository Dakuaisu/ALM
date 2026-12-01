begin;
create extension if not exists pgtap with schema extensions;
select no_plan();
select set_config('request.jwt.claims', '{"sub":"projection-owner","app_metadata":{"role":"owner"}}', true);
insert into public.products (id, item, sell_minor, stock) values (98521, 'Synthetic piece projection', 300, 2);
insert into public.product_lots (product_id, remaining, unit_cost_minor) values (98521, 2, 120);
insert into public.checkout_terms values (98521, 3, 100, 300);
insert into public.customers (id, name) values ('projection-customer', 'Synthetic Projection Customer');
select is((select piece_qty from public.products where id = 98521), 6::bigint, 'first pack converts existing stock');
select is((select piece_qty from public.product_lots where product_id = 98521), 6::bigint, 'first pack converts existing lot');
create temp table piece_pulls (tag text primary key, body jsonb);
insert into piece_pulls select 'owner-before', public.pull_changes(null, 'owner');
select set_config('request.jwt.claims', '{"sub":"projection-manager","app_metadata":{"role":"manager"}}', true);
insert into piece_pulls select 'manager-before', public.pull_changes(null, 'manager');
select set_config('request.jwt.claims', '{"sub":"projection-owner","app_metadata":{"role":"owner"}}', true);
select public.post_sale('projection-sale', '{"draft_id":"tap:projection-sale-1","lines":[],"customer_id":"projection-customer","customer":"Synthetic Projection Customer","date":"2026-01-01","paid_minor":1,"loading_minor":149,"crates":[{"name":"piece crate","quantity":1,"rate_minor":1000,"components":[{"product_id":98521,"quantity":1,"piece":true}]}]}');
insert into piece_pulls select 'owner-full', public.pull_changes(null, 'owner');
insert into piece_pulls select 'owner-delta', public.pull_changes(
    (select (body ->> 'checkpoint')::bigint from piece_pulls where tag = 'owner-before'), 'owner');
select is((select (p ->> 'piece_qty')::bigint from piece_pulls,
    jsonb_array_elements(body #> '{rows,owner,book,products}') p where tag = 'owner-full' and p ->> 'id' = '98521'), 5::bigint, 'owner book retains loose stock');
select is((select (p -> 'lots' -> 0 ->> 3)::bigint from piece_pulls,
    jsonb_array_elements(body #> '{rows,owner,book,products}') p where tag = 'owner-full' and p ->> 'id' = '98521'), 5::bigint, 'owner book retains loose lot pieces');
select is((select (s -> 'allocations' -> 0 ->> 5)::bigint from piece_pulls,
    jsonb_array_elements(body #> '{rows,owner,book,sales}') s where tag = 'owner-full' and s ->> 'draft' = 'tap:projection-sale-1'), 1::bigint, 'owner book retains allocated pieces');
select is((select s -> 'allocations' -> 0 -> 7 from piece_pulls,
    jsonb_array_elements(body #> '{rows,owner,book,sales}') s where tag = 'owner-full' and s ->> 'draft' = 'tap:projection-sale-1'), '["120", "3", 1]'::jsonb, 'owner book retains the exact cost basis');
select ok((select body ->> 'full' = 'false' and (body -> 'delta' -> 'added')::text like '%"piece_qty": 5%'
    from piece_pulls where tag = 'owner-delta'), 'owner incremental changes carry exact pieces');
select set_config('request.jwt.claims', '{"sub":"projection-manager","app_metadata":{"role":"manager"}}', true);
insert into piece_pulls select 'manager-delta', public.pull_changes(
    (select (body ->> 'checkpoint')::bigint from piece_pulls where tag = 'manager-before'), 'manager');
insert into piece_pulls select 'manager-full', public.pull_changes(null, 'manager');
select is((select (p ->> 'piece_qty')::bigint from piece_pulls,
    jsonb_array_elements(body #> '{rows,manager,book,products}') p where tag = 'manager-full' and p ->> 'id' = '98521'), 5::bigint, 'manager book retains loose stock');
select ok((select body ->> 'full' = 'false' and (body -> 'delta' -> 'added')::text like '%"piece_qty": 5%'
    from piece_pulls where tag = 'manager-delta'), 'manager incremental changes carry exact pieces');
select ok((select (body -> 'delta')::text !~ 'unit_cost|cost_basis|allocations|"lots"'
    from piece_pulls where tag = 'manager-delta'), 'manager delta redacts FIFO and costs');
select set_config('request.jwt.claims', '{"sub":"projection-owner","app_metadata":{"role":"owner"}}', true);
select public.set_sale_cancelled('projection-cancel', '{"draft_id":"tap:projection-sale-1","cancel":true}');
select is((select piece_qty from public.products where id = 98521), 6::bigint, 'cancel restores exact stock');
select public.set_sale_cancelled('projection-restore', '{"draft_id":"tap:projection-sale-1","cancel":false}');
select is((select piece_qty from public.products where id = 98521), 5::bigint, 'restore consumes exact stock');
select public.save_purchase_order('projection-po', '{"supplier":{"id":null,"name":"Synthetic Projection Depot"},"date":"2026-01-01","note":"","lines":[{"item":"Synthetic piece projection","product_id":98521,"ordered":1,"rate_minor":120}]}');
select public.receive_purchase_order('projection-receipt', jsonb_build_object('po',
    (select max(id) from public.purchase_orders), 'date', '2026-01-01', 'today', '2026-01-01',
    'lines', '[{"quantity":1}]'::jsonb, 'remaining', '[1]'::jsonb));
update public.checkout_terms set pack = 4 where product_id = 98521;
select is((select r -> 3 from jsonb_array_elements(alm_private.owner_book() #> '{purchasing,orders}') o,
    jsonb_array_elements(o -> 'lines') l, jsonb_array_elements(l -> 'receipts') r
    where l ->> 'product' = '98521'), '[98521,3]'::jsonb, 'receipt inventory keeps product and historical pack');
select is((select r -> 3 from jsonb_array_elements(alm_private.manager_book(alm_private.owner_book(), current_date) #> '{purchasing,orders}') o,
    jsonb_array_elements(o -> 'lines') l, jsonb_array_elements(l -> 'receipts') r
    where l ->> 'product' = '98521'), '[98521,3]'::jsonb, 'manager receipt retains inventory snapshot without rate');
select * from finish();
rollback;
