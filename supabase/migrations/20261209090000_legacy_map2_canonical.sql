create function alm_private.legacy_map_body(row_value jsonb, shape text) returns jsonb
language plpgsql immutable set search_path = '' as $$
declare
    spec text := case shape
        when 'meta' then 'name:t tagline:t loadingCharge:m defaultReorder:q gstRate:m gstHsn:t schema:q'
        when 'customer' then 'name:t mobile:t addr1:t addr2:t openingBalance:m gstin:t'
        when 'supplier' then 'name:t'
        when 'price_supplier' then 'name:t'
        when 'product' then 'item:t company:t packSize:t uom:t packetQty:q mrp:m buyRate:m avgCost:m openingCost:m margin:m sellRate:m reorderLevel:Q gstRate:M cess:M hsn:T'
        when 'stock' then 'opening:q fridge:q'
        when 'stock_log' then 'key:t pid:T item:t date:t delta:q eff:b reason:t note:t'
        when 'purchase' then 'date:t supplier:t items:sale_line'
        when 'purchase_order' then 'no:q date:t supplier:t supId:T note:t cancelled:b items:po_line'
        when 'crate' then 'name:t price:m components:component'
        when 'sale' then 'no:q date:t customerId:t customerName:t paymentMode:t items:sale_line loading:m loadingRate:m subtotal:m total:m paid:m cancelled:b note:t created:i'
        when 'payment' then 'customerId:t customerName:t amount:m mode:t date:t note:t'
        when 'gst_bill' then 'no:q date:t customerId:t customerName:t custGstin:t cancelled:b items:gst_line'
        when 'cash_day' then 'date:t cash:m paytm:m phonepe:m debt:m goodsDesc:t goodsAmt:m miscDesc:t miscAmt:m salary:m'
        when 'godown' then 'item:t qty:q note:t'
        when 'log' then 'ts:i date:t device:t type:t msg:t'
        when 'deleted' then 'coll:t rid:t ts:i'
        when 'sale_line' then 'item:t pid:T isCrate:b name:t components:component unit:t packSize:t uom:t packetQty:q mrp:m rate:m qty:q amount:m costAtSale:M'
        when 'component' then 'item:t pid:T unit:t qty:q'
        when 'po_line' then 'item:t pid:T rate:m ordered:q received:q cancelled:q receipts:receipt'
        when 'receipt' then 'date:t qty:q rate:m'
        when 'gst_line' then 'item:t pid:T hsn:t unit:t qty:q rate:m gst:m packetQty:q amount:m'
    end;
    field text;
    key text;
    tag text;
    v jsonb;
    mapped jsonb;
    child jsonb;
    parts jsonb[];
    body jsonb := '{}'::jsonb;
    issues jsonb := '[]'::jsonb;
    n double precision;
    rounded double precision;
begin
    if spec is null then perform alm_private.invalid('unsupported legacy shape'); end if;
    foreach field in array string_to_array(spec, ' ') loop
        key := split_part(field, ':', 1);
        tag := split_part(field, ':', 2);
        v := nullif(row_value -> key, 'null'::jsonb);
        if v is null and tag in ('T','Q','M') then
            mapped := 'null'::jsonb;
        elsif tag in ('t','T') then
            mapped := to_jsonb(coalesce(alm_private.legacy_map_string(v), ''));
        elsif tag in ('q','Q','m','M','i') then
            n := alm_private.legacy_map_num(v);
            if tag in ('m','M') then n := n * 100::double precision; end if;
            rounded := trunc(n);
            if abs(n - rounded) >= 0.5 then rounded := rounded + sign(n); end if;
            if tag in ('q','Q') and (n <> trunc(n) or abs(n) >= 9e15) then
                issues := issues || jsonb_build_array(key || ' ' || alm_private.legacy_map_decimal(n) || ' is not a whole quantity');
            elsif tag in ('m','M') and abs(n - rounded) > 1e-6 then
                issues := issues || jsonb_build_array(key || ' ' || alm_private.legacy_map_decimal(n / 100::double precision) || ' is below a paisa');
            end if;
            mapped := to_jsonb(case when rounded >= 9223372036854775808::double precision then 9223372036854775807::bigint
                when rounded <= -9223372036854775808::double precision then (-9223372036854775808)::bigint
                else rounded::bigint end);
        elsif tag = 'b' then
            mapped := to_jsonb(alm_private.legacy_map_truthy(v));
        else
            parts := '{}';
            for child in select alm_private.legacy_map_body(e.value, tag)
                from jsonb_array_elements(alm_private.legacy_map_array(v)) with ordinality as e(value, ord)
                where jsonb_typeof(e.value) = 'object' order by e.ord loop
                parts := array_append(parts, child -> 'body');
                issues := issues || (child -> 'issues');
            end loop;
            mapped := to_jsonb(parts);
        end if;
        body := jsonb_set(body, array[key], mapped);
    end loop;
    if shape = 'product' and row_value ? 'supplierPrices' then
        body := body || jsonb_build_object('supplierPrices', row_value -> 'supplierPrices');
    end if;
    return jsonb_build_object('body', body, 'issues', issues);
end;
$$;

-- Keep the RPC's existing replay, authorization and staging transaction. Only replace the
-- private canonical-plan function that is called before the first insert or replay outcome.
create or replace function alm_private.legacy_exact_plan(raw text) returns jsonb
language plpgsql immutable set search_path = '' set extra_float_digits = 3 as $$
declare
    src jsonb;
    db jsonb;
    stamp bigint;
    marker text := '_alm_source_position';
    spec record;
    row_data record;
    rows jsonb;
    row_value jsonb;
    encoded jsonb;
    body jsonb;
    rid text;
    pointer text;
    fallback text;
    seen jsonb;
    reason text;
    records jsonb[] := '{}';
    quarantine jsonb[] := '{}';
begin
    if raw is null or not (raw is json object with unique keys) then
        perform alm_private.invalid('unsupported legacy JSON');
    end if;
    if exists (
        with recursive nodes(v, depth) as (
            select raw::json, 1
            union all
            select child.v, n.depth + 1 from nodes n cross join lateral (
                select e.value as v from json_each(case when json_typeof(n.v) = 'object' then n.v else '{}'::json end) e
                union all
                select e.value from json_array_elements(case when json_typeof(n.v) = 'array' then n.v else '[]'::json end) e
            ) child where n.depth <= 120
        )
        select 1 from nodes where depth > 120 or case
            when json_typeof(v) <> 'number' then false
            when abs(v::text::numeric) > 1e300 or (left(v::text, 1) = '-' and v::text::numeric = 0) then true
            when v::text collate "C" ~ '[.eE]' then v::text::numeric <> (v::text::double precision)::text::numeric
            else v::text::numeric not between -9223372036854775808 and 18446744073709551615 end
    ) then
        perform alm_private.invalid('unsupported legacy JSON depth or number');
    end if;
    src := raw::jsonb;
    if not alm_private.legacy_map_truthy(src -> 'products') then perform alm_private.invalid('legacy backup has no products'); end if;
    stamp := alm_private.legacy_map_clock(src);
    while exists (select 1 from jsonb_each(src) c
        cross join lateral jsonb_array_elements(alm_private.legacy_map_array(c.value)) e
        where jsonb_typeof(e.value) = 'object' and e.value ? marker) loop
        marker := marker || '_';
    end loop;
    db := alm_private.legacy_map_repair(src, marker, stamp);

    for spec in select * from (values
        (1,'meta','meta'),(2,'customer','customers'),(3,'supplier','suppliers'),
        (4,'price_supplier','priceSuppliers'),(5,'product','products'),(6,'stock','stock'),
        (7,'stock_log','stockLog'),(8,'purchase','purchases'),(9,'purchase_order','purchaseOrders'),
        (10,'crate','crates'),(11,'sale','sales'),(12,'payment','payments'),(13,'gst_bill','gstBills'),
        (14,'cash_day','expenses'),(15,'godown','godown'),(16,'log','log'),(17,'deleted','deleted')
    ) as kinds(n, kind, collection) order by n loop
        seen := '{}'::jsonb;
        rows := db -> spec.collection;
        for row_data in
            select 'meta'::text as key, rows as val, 0::bigint as idx where spec.kind = 'meta'
            union all
            select s.key, s.value, row_number() over (order by s.key collate "C") - 1
                from jsonb_each(case when spec.kind = 'stock' then rows else '{}'::jsonb end) s
            union all
            select null, e.value, e.ord - 1
                from jsonb_array_elements(alm_private.legacy_map_array(rows)) with ordinality as e(value, ord)
                where spec.kind not in ('meta','stock')
            order by 3
        loop
            row_value := row_data.val;
            fallback := spec.collection || '[' || row_data.idx || ']';
            pointer := coalesce('/' || spec.collection || '/' || (row_value ->> marker), '');
            if spec.kind = 'meta' then
                pointer := case when src ? 'meta' then '/meta' else '' end;
            elsif spec.kind = 'stock' then
                pointer := case when jsonb_typeof(src -> 'stock') = 'object' and (src -> 'stock') ? row_data.key
                    then '/stock/' || replace(replace(row_data.key, '~', '~0'), '/', '~1') else '' end;
            elsif spec.kind = 'price_supplier' then
                pointer := '/priceSuppliers/' || row_data.idx;
                row_value := case when jsonb_typeof(row_value) = 'string' then jsonb_build_object('name', row_value) else 'null'::jsonb end;
            end if;
            rid := coalesce(row_data.key, case when spec.kind = 'price_supplier' then row_value ->> 'name'
                when alm_private.legacy_map_truthy(row_value -> 'id') then alm_private.legacy_map_string(row_value -> 'id') end, fallback);
            reason := null;
            if row_value = 'null'::jsonb then reason := 'not a supplier name';
            elsif rid = fallback then reason := 'no legacy ID';
            elsif seen ? rid then reason := 'duplicate legacy ID in the file';
            else
                seen := seen || jsonb_build_object(rid, true);
                if exists (select 1 from jsonb_array_elements(db -> 'deleted') t
                    where coalesce(alm_private.legacy_map_string(t.value -> 'coll'), '') collate "C" = spec.collection
                    and coalesce(alm_private.legacy_map_string(t.value -> 'rid'), '') collate "C" = rid) then
                    reason := 'deleted in the same file (tombstone ' || spec.collection || ':' || rid || ')';
                else
                    encoded := alm_private.legacy_map_body(row_value, spec.kind);
                    select string_agg(e.value, '; ' order by e.ord) into reason
                        from jsonb_array_elements_text(encoded -> 'issues') with ordinality as e(value, ord);
                end if;
            end if;
            if reason is not null then
                quarantine := array_append(quarantine, jsonb_build_object(
                    'kind', spec.kind, 'legacy_id', rid, 'reason', reason, 'source', pointer));
            else
                body := encoded -> 'body';
                records := array_append(records, jsonb_build_object('kind', spec.kind, 'legacy_id', rid,
                    'body', body, 'refs', alm_private.legacy_exact_refs(spec.kind, rid, body), 'source', pointer));
            end if;
        end loop;
    end loop;
    return jsonb_build_object('digest', encode(extensions.digest(convert_to(raw, 'UTF8'), 'sha256'), 'hex'),
        'version', 'legacy-map-2', 'records', records, 'quarantine', quarantine, 'source', raw);
exception when numeric_value_out_of_range or untranslatable_character then
    perform alm_private.invalid('unsupported legacy JSON representation');
    return null;
end;
$$;

do $migration$
declare
    definition text := pg_get_functiondef('alm_private.import_legacy_api(text,jsonb)'::regprocedure);
    previous text := $previous$    if p_terms is distinct from alm_private.legacy_exact_plan(p_terms ->> 'source') then
        perform alm_private.invalid('legacy mapping differs from source');
    end if;$previous$;
begin
    if (length(definition) - length(replace(definition, previous, ''))) / length(previous) <> 1 then
        raise exception 'legacy canonical staging: unexpected authority function';
    end if;
    execute replace(definition, previous, $guard$    declare
        canonical jsonb := alm_private.legacy_exact_plan(p_terms ->> 'source');
    begin
        if p_terms is distinct from canonical then
            perform alm_private.invalid('legacy mapping differs from source');
        end if;
        p_terms := canonical;
    end;$guard$);
end;
$migration$;

revoke all on function alm_private.legacy_map_body(jsonb,text), alm_private.legacy_exact_plan(text)
    from public, anon, authenticated;
