begin;
select plan(9);
select set_config('request.jwt.claims', '{"sub":"identity-owner","app_metadata":{"role":"owner"}}', true);

insert into public.suppliers (id, name) values (29001, 'Synthetic Identity Supplier');
insert into public.purchase_orders (id, supplier_id, supplier_name, order_date, cancelled)
    values (29001, 29001, 'Synthetic Identity Supplier', '2025-04-30', true);
insert into public.purchase_lines (po_id, position, item, product_id, ordered, closed, rate_minor) values
    (29001, 0, 'Closed line', 29001, 1, 1, 100),
    (29001, 1, 'Receipt only', null, 1, 1, 100),
    (29001, 2, 'Historical receipt only', null, 1, 1, 100);
insert into public.purchase_receipts (po_id, position, receipt_date, quantity, rate_minor) values
    (29001, 1, '2025-04-30', 1, 100), (29001, 2, '2025-04-30', 1, 100);
update public.purchase_receipts set inventory_recorded = true, inventory_product = 29002 where po_id = 29001 and position = 1;
update public.purchase_receipts set inventory_recorded = false, inventory_product = null where po_id = 29001 and position = 2;

create function pg_temp.product_terms(i bigint, fresh boolean) returns jsonb language sql as $$
    select jsonb_build_object('id', i, 'new', fresh, 'item', 'Synthetic identity ' || i,
        'brand', '', 'sell_minor', 250, 'buy_minor', 100, 'reorder', 5);
$$;
select throws_ok($$select public.save_product('history-line', pg_temp.product_terms(29001, true))$$,
    'ALM08', 'invalid_state: retained purchase product ID', 'closed PO line reserves its ID');
select throws_ok($$select public.save_product('history-receipt', pg_temp.product_terms(29002, true))$$,
    'ALM08', 'invalid_state: retained purchase product ID', 'receipt attribution reserves its ID even without a line ID');
select is_empty($$select id from public.products where id in (29001, 29002)$$, 'refusals create no product');
select is_empty($$select request_id from public.command_requests where request_id in ('history-line', 'history-receipt')$$,
    'refusals record no outcome');
select lives_ok($$select public.save_product('history-fresh', pg_temp.product_terms(29003, true))$$,
    'null and absent attribution do not reserve unrelated IDs');
update public.purchase_lines set product_id = 29003 where po_id = 29001 and position = 2;
select lives_ok($$select public.save_product('history-edit', pg_temp.product_terms(29003, false))$$,
    'a referenced existing product remains editable');
select lives_ok($$select public.save_product('history-fresh', pg_temp.product_terms(29003, true))$$,
    'the exact committed create still replays after a reference is added');
select is((select count(*) from public.product_lots where product_id = 29003), 1::bigint, 'retry adds no lot');
select set_config('request.jwt.claims', '{"sub":"identity-manager","app_metadata":{"role":"manager"}}', true);
select throws_ok($$select public.save_product('history-manager', pg_temp.product_terms(29004, true))$$,
    'ALM06', 'denied', 'Manager cannot create a product');
select * from finish();
rollback;
