-- Dates in command terms (migration 20261209000000): every command that takes a date accepts
-- only a real calendar date written YYYY-MM-DD in years 0001-9999, which is what a device's
-- `BillDate::from_str` reads back, and refuses anything else PostgreSQL would read as a date
-- with ALM05, writing nothing. Each probe runs as the Owner and is rolled back.
begin;
create extension if not exists pgtap with schema extensions;
select plan(19);
select set_config('request.jwt.claims', '{"sub": "dates-owner", "app_metadata": {"role": "owner"}}', true);

insert into public.products (id, item, sell_minor, buy_minor, stock) values
    (1, 'Synthetic Lime', 12050, 7000, 50), (2, 'Synthetic Soda', 6250, 3800, 40);
insert into public.product_lots (product_id, remaining, unit_cost_minor) values (1, 50, 7000), (2, 40, 3800);
insert into public.customers (id, name) values ('c1', 'Synthetic Customer');
select public.save_purchase_order('dates-po', '{"supplier": {"id": null, "name": "Synthetic Wholesale"}, "date": "2025-04-30", "note": "", "lines": [{"item": "Synthetic Soda", "product_id": 2, "ordered": 10, "rate_minor": 3600}]}');

create temp table date_inputs (input jsonb primary key, accepted boolean not null);
insert into date_inputs (input, accepted) values
    ('"2025-04-30"', true), ('"infinity"', false), ('"epoch"', false), ('"today"', false),
    ('"tomorrow"', false), ('"20000-01-01"', false), ('"0044-03-15 BC"', false),
    ('"2025-4-5"', false), ('"05/04/2025"', false), ('"0000-01-01"', false),
    ('"2025-02-29"', false), ('"2025-04-30T00:00:00"', false), ('20250430', false);

-- Each command's terms; `date` (and `today`, where the command has one) is replaced per input.
create temp table date_commands (command text primary key, terms jsonb not null);
insert into date_commands (command, terms) values
    ('post_sale', '{"draft_id": "1", "lines": [{"product_id": 1, "quantity": 1, "unit_price_minor": 12050}], "customer_id": "c1", "customer": "Synthetic Customer", "date": null}'),
    ('record_receipt', '{"customer_id": "c1", "date": null, "amount_minor": 1000, "online": false}'),
    ('save_cash_day', '{"id": null, "date": null, "amounts": {"cash": 2500, "paytm": 0, "phonepe": 0, "goods": 0, "misc": 0, "salary": 0, "debt": 0}}'),
    ('count_stock', '{"product_id": 2, "counted": 41, "fridge": 2, "date": null, "reason": "damage", "note": "tap", "on_hand": 40}'),
    ('receive_purchase_order', jsonb_build_object('po', (select max(id) from public.purchase_orders),
        'date', null, 'today', null, 'lines', '[{"quantity": 4, "rate_minor": 3500}]'::jsonb,
        'remaining', '[10]'::jsonb)),
    ('save_purchase_order', '{"supplier": {"id": null, "name": "Synthetic Wholesale"}, "date": null, "note": "", "lines": [{"item": "Synthetic Soda", "product_id": 2, "ordered": 10, "rate_minor": 3600}]}'),
    ('save_opening', '{"customer_id": "c1", "amount_minor": 15000, "date": null}');

create function pg_temp.dated(p_terms jsonb, p_date jsonb)
returns jsonb
language sql
as $$
    select p_terms || jsonb_build_object('date', p_date)
        || case when p_terms ? 'today' then jsonb_build_object('today', p_date) else '{}' end
$$;

create function pg_temp.call(p_command text, p_request text, p_terms jsonb)
returns jsonb
language plpgsql
as $$
declare
    v jsonb;
begin
    execute format('select public.%I(%L, %L::jsonb)', p_command, p_request, p_terms) into v;
    return v;
end;
$$;

-- Runs the call and rolls it back: 'committed' when it ran, else its SQLSTATE.
create function pg_temp.attempt(p_command text, p_terms jsonb)
returns text
language plpgsql
as $$
begin
    begin
        perform pg_temp.call(p_command, 'dates-probe', p_terms);
        raise exception 'probe' using errcode = 'ALM99';
    exception when others then
        return case when sqlstate = 'ALM99' then 'committed' else sqlstate end;
    end;
end;
$$;

-- A fingerprint of every public table and the checkpoint.
create function pg_temp.digest()
returns text
language plpgsql
as $$
declare
    t text;
    v text;
    acc text := '';
begin
    for t in select tablename from pg_tables where schemaname = 'public' order by tablename loop
        execute format('select coalesce(string_agg(x::text, %L order by x::text), %L) from public.%I x',
            ',', '-', t) into v;
        acc := acc || t || ':' || v || '|';
    end loop;
    return md5(acc);
end;
$$;

-- One check per command: every input gives 'committed' when it is a canonical date, else ALM05.
create function pg_temp.mismatches(p_command text)
returns setof text
language sql
as $$
    select i.input::text || ': ' || a.got
    from date_commands c cross join date_inputs i
        cross join lateral (select pg_temp.attempt(c.command, pg_temp.dated(c.terms, i.input)) as got) a
    where c.command = p_command
        and a.got <> case when i.accepted then 'committed' else 'ALM05' end
$$;

select is_empty($$ select * from pg_temp.mismatches('post_sale') $$,
    'post_sale takes only a canonical date and refuses the rest as invalid terms');
select is_empty($$ select * from pg_temp.mismatches('record_receipt') $$,
    'record_receipt takes only a canonical date and refuses the rest as invalid terms');
select is_empty($$ select * from pg_temp.mismatches('save_cash_day') $$,
    'save_cash_day takes only a canonical date and refuses the rest as invalid terms');
select is_empty($$ select * from pg_temp.mismatches('count_stock') $$,
    'count_stock takes only a canonical date and refuses the rest as invalid terms');
select is_empty($$ select * from pg_temp.mismatches('receive_purchase_order') $$,
    'receive_purchase_order takes only a canonical date and refuses the rest as invalid terms');
select is_empty($$ select * from pg_temp.mismatches('save_purchase_order') $$,
    'save_purchase_order takes only a canonical date and refuses the rest as invalid terms');
select is_empty($$ select * from pg_temp.mismatches('save_opening') $$,
    'save_opening takes only a canonical date and refuses the rest as invalid terms');

-- The same refusals outside a probe leave every table as it was.
create temp table digest_before as select pg_temp.digest() as d;
select throws_ok(format('select pg_temp.call(%L, %L, %L::jsonb)', command, 'dates-' || command,
        pg_temp.dated(terms, '"infinity"')), 'ALM05', 'invalid_terms: date',
        command || ' refuses infinity')
    from date_commands order by command;
select is(pg_temp.digest(), (select d from digest_before), 'the refusals wrote nothing');
select throws_ok($$ select public.count_stock('dates-equal',
    '{"product_id":2,"counted":40,"fridge":2,"date":"today","on_hand":40}') $$,
    'ALM05', 'invalid_terms: date', 'a fridge-only count still validates its date');
select throws_ok(format('select pg_temp.call(%L, %L, %L::jsonb)', 'receive_purchase_order',
        'dates-fallback', pg_temp.dated(terms, '"2025-04-30"') || '{"today":"today"}'),
    'ALM05', 'invalid_terms: date', 'the receive fallback is validated even when an explicit date was sent')
    from date_commands where command = 'receive_purchase_order';

-- A Manager's Cash Book close reads its date the same way (DEC-034 limits apply to valid dates).
select set_config('request.jwt.claims', '{"sub": "dates-manager", "app_metadata": {"role": "manager"}}', true);
select throws_ok(format('select pg_temp.call(%L, %L, %L::jsonb)', 'save_cash_day', 'dates-manager-1',
        pg_temp.dated((select terms from date_commands where command = 'save_cash_day'), '"infinity"')),
    'ALM05', 'invalid_terms: date', 'a Manager''s Cash Book close with an invalid date is invalid terms');
select throws_ok(format('select pg_temp.call(%L, %L, %L::jsonb)', 'save_cash_day', 'dates-manager-2',
        pg_temp.dated((select terms from date_commands where command = 'save_cash_day'), '"2025-04-30"')),
    'ALM06', null, 'a Manager''s Cash Book close for another day is still denied');
select * from finish();
rollback;
