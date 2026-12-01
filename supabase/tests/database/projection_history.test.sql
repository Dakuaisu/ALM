begin;
select plan(4);
select set_config('request.jwt.claims', '{"sub":"history-owner","app_metadata":{"role":"owner"}}', true);

create temp table pulls (tag text primary key, body jsonb);
insert into pulls values ('older', public.pull_changes(null, 'owner'));
insert into public.products (id, item, sell_minor, stock) values (901, 'Synthetic history product', 100, 0);
select alm_private.bump();
insert into pulls values ('newer', public.pull_changes(null, 'owner'));
create temp table log_before as select * from alm_private.projection_log;
create temp table rows_before as select * from alm_private.projection_rows;
create temp table lists_before as select * from alm_private.projection_lists;

-- Simulate applying a prebuilt older snapshot after the newer one has already been logged.
truncate pg_temp.projection_now;
insert into pg_temp.projection_now
    select r.path, e.ord, left(md5(e.value::text), 16), e.value
    from pulls p cross join lateral alm_private.row_lists(p.body -> 'rows') r
        cross join lateral jsonb_array_elements(r.items) with ordinality e(value, ord)
    where p.tag = 'older';
select alm_private.sync_projection('owner', (body ->> 'checkpoint')::bigint, body -> 'rows')
    from pulls where tag = 'older';
select set_eq('table alm_private.projection_log', 'table log_before', 'synced did not regress');
select set_eq('table alm_private.projection_rows', 'table rows_before', 'row history did not regress');
select set_eq('table alm_private.projection_lists', 'table lists_before', 'list history did not regress');

delete from public.products where id = 901;
select alm_private.bump();
insert into pulls select 'delta', public.pull_changes((body ->> 'checkpoint')::bigint, 'owner')
    from pulls where tag = 'newer';
select is((select body #> '{delta,removed,products}' from pulls where tag = 'delta'),
    (select body #> '{row_hashes,products}' from pulls where tag = 'newer'),
    'the delta removes the product seen at the newer checkpoint');
select * from finish();
rollback;
