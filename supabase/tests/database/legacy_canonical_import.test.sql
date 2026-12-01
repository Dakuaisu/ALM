begin;
select plan(18);
select set_config('request.jwt.claims', '{"sub":"canonical-owner","app_metadata":{"role":"owner"}}', true);

create temp table canonical_fixture as
with backup(raw) as (values ('{"meta":{"schema":3,"name":"Synthetic"},"products":[{"id":"p","item":"Local","buyRate":8},null,{"id":"p","item":"Duplicate"}],"stock":{"p":{"opening":2}}}'::text))
select jsonb_build_object('version','legacy-map-2','source',raw,
    'digest',encode(extensions.digest(convert_to(raw,'UTF8'),'sha256'),'hex'),
    'records','[
      {"kind":"meta","legacy_id":"meta","source":"/meta","refs":[],"body":{"name":"Synthetic","tagline":"","loadingCharge":0,"defaultReorder":5,"gstRate":1800,"gstHsn":"2202","schema":3}},
      {"kind":"product","legacy_id":"p","source":"/products/0","refs":[],"body":{"item":"Local","company":"","packSize":"","uom":"","packetQty":0,"mrp":0,"buyRate":800,"avgCost":800,"openingCost":800,"margin":0,"sellRate":0,"reorderLevel":null,"gstRate":null,"cess":null,"hsn":null}},
      {"kind":"stock","legacy_id":"p","source":"/stock/p","refs":[["product","p"]],"body":{"opening":2,"fridge":0}}
    ]'::jsonb,
    'quarantine','[{"kind":"product","legacy_id":"p","source":"/products/2","reason":"duplicate legacy ID in the file"}]'::jsonb) as terms
from backup;

create function pg_temp.import_variant(k text, path text[], value jsonb) returns jsonb language sql as $$
    select public.import_legacy(k, jsonb_set(terms, path, value)) from canonical_fixture;
$$;
select throws_ok($$select pg_temp.import_variant('legacy-body','{records,1,body,buyRate}','900')$$,
    'ALM05', 'invalid_terms: legacy mapping differs from source', 'same digest does not authenticate a changed body');
select throws_ok($$select pg_temp.import_variant('legacy-id','{records,1,legacy_id}','"another"')$$,
    'ALM05', 'invalid_terms: legacy mapping differs from source', 'identity is derived');
select throws_ok($$select pg_temp.import_variant('legacy-ref','{records,2,refs}','[]')$$,
    'ALM05', 'invalid_terms: legacy mapping differs from source', 'references are derived');
select throws_ok($$select pg_temp.import_variant('legacy-position','{quarantine,0,source}','"/products/0"')$$,
    'ALM05', 'invalid_terms: legacy mapping differs from source', 'the quarantined occurrence keeps its actual index');
select throws_ok($$select pg_temp.import_variant('legacy-quarantine','{quarantine}','[]')$$,
    'ALM05', 'invalid_terms: legacy mapping differs from source', 'quarantines cannot be dropped');
select throws_ok($$select public.import_legacy('legacy-order', jsonb_set(terms,'{records}',
    jsonb_build_array(terms #> '{records,1}',terms #> '{records,0}',terms #> '{records,2}'))) from canonical_fixture$$,
    'ALM05', 'invalid_terms: legacy mapping differs from source', 'record order is canonical');
select throws_ok($$select pg_temp.import_variant('legacy-version','{version}','"legacy-map-1"')$$,
    'ALM05', 'invalid_terms: unsupported legacy mapping version', 'historical mapping is not accepted for a new SQL request');
select throws_ok($$select public.import_legacy('legacy-ambiguous-json', jsonb_build_object(
    'source', raw, 'digest', encode(extensions.digest(convert_to(raw, 'UTF8'), 'sha256'), 'hex'),
    'version', 'legacy-map-2', 'records', '[]'::jsonb, 'quarantine', '[]'::jsonb))
    from (values ('{"meta":{"schema":2,"schema":3},"products":[]}'::text)) f(raw)$$,
    'ALM05', 'invalid_terms: unsupported legacy JSON', 'ambiguous duplicate key fails closed');
select is((select count(*) from public.legacy_sources) + (select count(*) from public.legacy_records)
    + (select count(*) from public.legacy_manifests) + (select count(*) from public.command_requests where request_id like 'legacy-%'),
    0::bigint, 'refusals wrote neither staged data nor request outcomes');
select results_eq($$select public.import_legacy('legacy-valid', terms) from canonical_fixture$$,
    $$values ('{"created":1}'::jsonb)$$, 'independent schema 3 plan is accepted');
select results_eq($$select public.import_legacy('legacy-valid', terms) from canonical_fixture$$,
    $$values ('{"created":1}'::jsonb)$$, 'exact request retry replays');
select results_eq($$select public.import_legacy('legacy-repeat', terms) from canonical_fixture$$,
    $$values ('{"created":1}'::jsonb)$$, 'same digest/version still identifies the manifest');
create temp table repair_fixture as select alm_private.legacy_exact_plan($backup$
    {"products":[null,{"item":42}],"stock":{"42":{"opening":2,"adjust":1}},
      "purchaseOrders":[{"id":"po","items":[{"item":42,"rate":"10.005","ordered":1.5}]}],
      "log":[{"ts":1748736000000}],"godown":[{"id":"keep","item":"Another item","qty":2}]}
$backup$) as terms;
select is((select terms #> '{quarantine,0}' from repair_fixture),
    '{"kind":"purchase_order","legacy_id":"po","source":"/purchaseOrders/0","reason":"rate 10.005 is below a paisa; ordered 1.5 is not a whole quantity"}'::jsonb,
    'row issues retain nested field order and exact reason text');
select is((select jsonb_build_object('id', e.value -> 'legacy_id', 'source', e.value -> 'source', 'item', e.value #> '{body,item}')
    from repair_fixture cross join lateral jsonb_array_elements(terms -> 'records') e where e.value ->> 'kind' = 'product'),
    '{"id":"p_mig1","source":"/products/1","item":"42"}'::jsonb, 'generated identity on a repaired original retains its source index');
select is((select jsonb_build_object('source', e.value -> 'source', 'date', e.value #> '{body,date}', 'refs', e.value -> 'refs')
    from repair_fixture cross join lateral jsonb_array_elements(terms -> 'records') e where e.value ->> 'legacy_id' = 'adj_mig2'),
    '{"source":"","date":"2025-06-01","refs":[["product","p_mig1"]]}'::jsonb, 'generated stock adjustment has a source-derived date, ordered ref and no original position');
select is((select jsonb_build_array(terms #> '{records,0,body,schema}', terms #> '{records,1,legacy_id}',
    terms #> '{records,1,source}', terms #> '{records,2}') from (
    select alm_private.legacy_exact_plan('{"meta":{"schema":2},"products":[],"log":[{"ts":1748736000000}]}') as terms
) s), '[3,"lg_mig1","/log/0",null]'::jsonb, 'schema 2 repairs the original log without inventing v1.3 rows');
select alm_private.record('legacy-historical', 'import_legacy',
    jsonb_set(terms, '{version}', '"legacy-map-1"'), '{"created":87}'::jsonb) from canonical_fixture;
select results_eq($$select public.import_legacy('legacy-historical', jsonb_set(terms, '{version}', '"legacy-map-1"')) from canonical_fixture$$,
    $$values ('{"created":87}'::jsonb)$$, 'historically committed requests still replay exactly');
select set_config('request.jwt.claims', '{"sub":"canonical-manager","app_metadata":{"role":"manager"}}', true);
select throws_ok($$select public.import_legacy('legacy-manager', terms) from canonical_fixture$$,
    'ALM06', 'denied', 'Manager cannot import');
select * from finish();
rollback;
