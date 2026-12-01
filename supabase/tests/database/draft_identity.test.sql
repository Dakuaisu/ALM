-- Shop-wide draft identity (migrations 20261129000000 and 20261209000000): two devices of one
-- account post their first draft (`<account>:<device>-1`), each gets its own invoice; the
-- earlier bare number is still accepted. A draft ID is exactly what the core's
-- `DraftId::parse` reads: post_sale and sell_crate refuse any other ID as invalid terms and
-- write nothing. alm-core's `draft_id_table` test reads the rows between the two markers below
-- and checks `DraftId::parse` against them, so the authority and the device cannot drift.
begin;
create extension if not exists pgtap with schema extensions;
select plan(8);
select set_config('request.jwt.claims', '{"app_metadata": {"role": "owner"}}', true);

insert into public.products (id, item, sell_minor, stock) values (1, 'Synthetic product', 125, 5);
insert into public.product_lots (product_id, remaining) values (1, 5);
insert into public.customers (id, name) values ('c1', 'Synthetic Customer');
insert into public.crate_templates (id, name, price_minor) values (1, 'Synthetic crate', 250);
insert into public.crate_components (crate_id, position, product_id, quantity, piece)
    values (1, 0, 1, 2, false);

create temp table draft_ids (id text primary key, accepted boolean not null);
insert into draft_ids (id, accepted) values
-- draft ids: begin
    ('0', true),
    ('7', true),
    ('18446744073709551615', true),
    ('owner:dev-00000000000000aa-1', true),
    ('owner:dev-00000000000000bb-18446744073709551615', true),
    ('aaaaaaaaaaaaaaaaaaaaaa:dev-0123456789abcdef-18446744073709551615', true),
    (':dev-1', true),
    ('owner:dev--1', true),
    ('abc', false),
    ('x-1', false),
    ('a:b:c-1', false),
    ('007', false),
    ('123456789012345678901', false),
    ('18446744073709551616', false),
    ('owner:dev-18446744073709551616', false),
    ('owner:dev-01', false),
    ('owner:dev-', false),
    ('owner:-1', false),
    ('owner-1', false),
    ('-1', false),
    ('+7', false),
    ('aaaaaaaaaaaaaaaaaaaaaaa:dev-0123456789abcdef-1', false),
    ('aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa', false),
    ('', false),
    ('a b-1', false),
    ('a/b-1', false),
    ('owner:dév-1', false),
    ('m1', false),
    ('p1', false),
    ('piece-draft', false),
    ('billing-1', false)
-- draft ids: end
;

-- Runs one post with draft ID `p_id` and rolls it back: 'committed' when it ran, else its
-- SQLSTATE.
create function pg_temp.attempt(p_command text, p_id text)
returns text
language plpgsql
as $$
begin
    begin
        if p_command = 'post_sale' then
            perform public.post_sale('ids-post', jsonb_build_object('draft_id', p_id,
                'lines', '[{"product_id": 1, "quantity": 1, "unit_price_minor": 125}]'::jsonb,
                'customer_id', 'c1', 'customer', 'Synthetic Customer', 'date', '2025-04-30'));
        else
            perform public.sell_crate('ids-crate', jsonb_build_object('draft_id', p_id,
                'template', 1, 'quantity', 1, 'customer_id', 'c1',
                'customer', 'Synthetic Customer', 'date', '2025-04-30', 'paid_minor', 0,
                'rate_minor', 250,
                'components', '[{"product_id": 1, "quantity": 2, "piece": false}]'::jsonb));
        end if;
        raise exception 'probe' using errcode = 'ALM99';
    exception when others then
        return case when sqlstate = 'ALM99' then 'committed' else sqlstate end;
    end;
end;
$$;

select is_empty($$ select id from draft_ids where alm_private.valid_draft_id(id) is distinct from accepted $$,
    'valid_draft_id accepts exactly the IDs in the table that the core reads');
select is_empty($$ select id || ': ' || pg_temp.attempt('post_sale', id) from draft_ids
    where pg_temp.attempt('post_sale', id) <> case when accepted then 'committed' else 'ALM05' end $$,
    'post_sale posts every accepted ID and refuses every other one as invalid terms');
select is_empty($$ select id || ': ' || pg_temp.attempt('sell_crate', id) from draft_ids
    where pg_temp.attempt('sell_crate', id) <> case when accepted then 'committed' else 'ALM05' end $$,
    'sell_crate posts every accepted ID and refuses every other one as invalid terms');

select is(
    public.post_sale('owner:dev-00000000000000aa-1', '{"draft_id": "owner:dev-00000000000000aa-1", "lines": [{"product_id": 1, "quantity": 1, "unit_price_minor": 125}], "customer_id": "c1", "customer": "Synthetic Customer", "date": "2025-04-30"}') ->> 'invoice',
    '1', 'device A''s first draft gets invoice 1');
select is(
    public.post_sale('owner:dev-00000000000000bb-1', '{"draft_id": "owner:dev-00000000000000bb-1", "lines": [{"product_id": 1, "quantity": 1, "unit_price_minor": 125}], "customer_id": "c1", "customer": "Synthetic Customer", "date": "2025-04-30"}') ->> 'invoice',
    '2', 'device B''s first draft is not refused and gets invoice 2');
select throws_ok(
    $$ select public.post_sale('owner:dev-00000000000000cc-1', '{"draft_id": "abc", "lines": [{"product_id": 1, "quantity": 1, "unit_price_minor": 125}], "customer_id": "c1", "customer": "Synthetic Customer", "date": "2025-04-30"}') $$,
    'ALM05', 'invalid_terms: draft id', 'a draft ID the core cannot read is refused');
select throws_ok(
    $$ select public.sell_crate('owner:dev-00000000000000cc-2', '{"draft_id": "x-1", "template": 1, "quantity": 1, "customer_id": "c1", "customer": "Synthetic Customer", "date": "2025-04-30", "paid_minor": 0, "rate_minor": 250, "components": [{"product_id": 1, "quantity": 2, "piece": false}]}') $$,
    'ALM05', 'invalid_terms: draft id', 'a crate sale under such an ID is refused');
select ok((select count(*) from public.sales) = 2 and (select count(*) from public.sale_requests) = 2
        and (select next_no from public.invoice_counters where series = 'sale') = 3
        and (select piece_qty from public.products where id = 1) = 3,
    'the refused drafts wrote no sale, request, invoice number or stock change');
select * from finish();
rollback;
