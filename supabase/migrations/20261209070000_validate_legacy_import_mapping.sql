-- Independent legacy-map-2 verifier for schema 3 backups with typed, exact-cent fields.
-- Older schema repairs and coercions outside this domain must not enter the staging writer.
create function alm_private.legacy_exact_number(v jsonb, scale_factor integer) returns bigint
language plpgsql immutable set search_path = '' as $$
declare
    n numeric;
begin
    if v is null or v = 'null'::jsonb then return 0; end if;
    if jsonb_typeof(v) <> 'number' then perform alm_private.invalid('unsupported legacy numeric field'); end if;
    n := (v #>> '{}')::numeric;
    if abs(n) > (case when scale_factor = 100 then 10000000 else 8999999999999999 end)
        or trunc(n * scale_factor) <> n * scale_factor then
        perform alm_private.invalid('unsupported legacy numeric precision or range');
    end if;
    return (n * scale_factor)::bigint;
end;
$$;

create function alm_private.legacy_exact_text(v jsonb) returns text
language plpgsql immutable set search_path = '' as $$
begin
    if v is null or v = 'null'::jsonb then return null; end if;
    if jsonb_typeof(v) <> 'string' then perform alm_private.invalid('unsupported legacy text field'); end if;
    return v #>> '{}';
end;
$$;

-- Field types and child shapes mirror core legacy/import.rs, not any fields supplied by the client.
create function alm_private.legacy_exact_body(row_value jsonb, shape text) returns jsonb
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
        when 'sale' then 'no:q date:t customerId:t customerName:t paymentMode:t items:sale_line loading:m loadingRate:m subtotal:m total:m paid:m cancelled:b note:t created:q'
        when 'payment' then 'customerId:t customerName:t amount:m mode:t date:t note:t'
        when 'gst_bill' then 'no:q date:t customerId:t customerName:t custGstin:t cancelled:b items:gst_line'
        when 'cash_day' then 'date:t cash:m paytm:m phonepe:m debt:m goodsDesc:t goodsAmt:m miscDesc:t miscAmt:m salary:m'
        when 'godown' then 'item:t qty:q note:t'
        when 'log' then 'ts:q date:t device:t type:t msg:t'
        when 'deleted' then 'coll:t rid:t ts:q'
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
    body jsonb := '{}'::jsonb;
begin
    if spec is null then perform alm_private.invalid('unsupported legacy shape'); end if;
    foreach field in array string_to_array(spec, ' ') loop
        key := split_part(field, ':', 1);
        tag := split_part(field, ':', 2);
        v := nullif(row_value -> key, 'null'::jsonb);
        case tag
            when 't' then mapped := to_jsonb(coalesce(alm_private.legacy_exact_text(v), ''));
            when 'T' then mapped := to_jsonb(alm_private.legacy_exact_text(v));
            when 'q' then mapped := to_jsonb(alm_private.legacy_exact_number(v, 1));
            when 'Q' then mapped := case when v is not null then to_jsonb(alm_private.legacy_exact_number(v, 1)) end;
            when 'm' then mapped := to_jsonb(alm_private.legacy_exact_number(v, 100));
            when 'M' then mapped := case when v is not null then to_jsonb(alm_private.legacy_exact_number(v, 100)) end;
            when 'b' then
                if v is not null and jsonb_typeof(v) <> 'boolean' then
                    perform alm_private.invalid('unsupported legacy boolean field');
                end if;
                mapped := coalesce(v, 'false'::jsonb);
            else
                select coalesce(jsonb_agg(alm_private.legacy_exact_body(e.value, tag) order by e.ord), '[]'::jsonb)
                    into mapped from jsonb_array_elements(case when jsonb_typeof(v) = 'array' then v else '[]'::jsonb end)
                    with ordinality as e(value, ord) where jsonb_typeof(e.value) = 'object';
        end case;
        body := jsonb_set(body, array[key], coalesce(mapped, 'null'::jsonb));
    end loop;
    if shape = 'product' and row_value ? 'supplierPrices' then
        v := row_value -> 'supplierPrices';
        if jsonb_typeof(v) = 'object' then
            perform alm_private.legacy_exact_number(e.value, 100) from jsonb_each(v) e;
        elsif v <> 'null'::jsonb then
            perform alm_private.invalid('unsupported legacy supplier quote map');
        end if;
        body := body || jsonb_build_object('supplierPrices', v);
    end if;
    return body;
end;
$$;

create function alm_private.legacy_exact_refs(kind text, rid text, body jsonb) returns jsonb
language plpgsql immutable set search_path = '' as $$
declare
    refs jsonb := '[]'::jsonb;
    id text;
    line jsonb;
    pair jsonb;
begin
    if kind in ('sale', 'payment', 'gst_bill') and body ->> 'customerId' <> '' then
        refs := jsonb_build_array(jsonb_build_array('customer', body ->> 'customerId'));
    elsif kind = 'purchase_order' and body ->> 'supId' <> '' then
        refs := jsonb_build_array(jsonb_build_array('supplier', body ->> 'supId'));
    elsif kind = 'stock' and not starts_with(rid, 'n:') then
        refs := jsonb_build_array(jsonb_build_array('product', rid));
    elsif kind = 'stock_log' and body ->> 'key' <> '' and not starts_with(body ->> 'key', 'n:') then
        refs := jsonb_build_array(jsonb_build_array('product', body ->> 'key'));
    end if;
    for line in select e.value from jsonb_array_elements(coalesce(body -> 'items', '[]'::jsonb)
            || coalesce(body -> 'components', '[]'::jsonb)) with ordinality as e(value, ord) order by e.ord loop
        for id in select pid from (
                select line ->> 'pid' as pid, 0::bigint as ord union all
                select e.value ->> 'pid', e.ord from jsonb_array_elements(coalesce(line -> 'components', '[]'::jsonb))
                    with ordinality as e(value, ord)
            ) as ids where pid <> '' order by ord loop
            pair := jsonb_build_array('product', id);
            if not exists (select 1 from jsonb_array_elements(refs) e where e.value = pair) then
                refs := refs || jsonb_build_array(pair);
            end if;
        end loop;
    end loop;
    return refs;
end;
$$;

create function alm_private.legacy_exact_plan(raw text) returns jsonb
language plpgsql immutable set search_path = '' as $$
declare
    db jsonb;
    meta jsonb;
    spec record;
    row_data record;
    rows jsonb;
    row_value jsonb;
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
    db := raw::jsonb;
    if exists (
        with recursive nodes(v, depth) as (
            select db, 1
            union all
            select child.v, n.depth + 1 from nodes n cross join lateral (
                select e.value as v from jsonb_each(case when jsonb_typeof(n.v) = 'object' then n.v else '{}'::jsonb end) e
                union all
                select e.value from jsonb_array_elements(case when jsonb_typeof(n.v) = 'array' then n.v else '[]'::jsonb end) e
            ) child where n.depth <= 120
        )
        select 1 from nodes where depth > 120 or case when jsonb_typeof(v) = 'number'
            then abs((v #>> '{}')::numeric) > 1e300 else false end
    ) then
        perform alm_private.invalid('unsupported legacy JSON depth or number');
    end if;
    if jsonb_typeof(db -> 'products') is distinct from 'array'
        or jsonb_typeof(db -> 'meta') is distinct from 'object'
        or db #> '{meta,schema}' is distinct from '3'::jsonb then
        perform alm_private.invalid('unsupported legacy schema: expected schema 3');
    end if;
    meta := '{"loadingCharge":0,"defaultReorder":5,"gstRate":18,"gstHsn":"2202"}'::jsonb
        || jsonb_strip_nulls(db -> 'meta');
    if meta -> 'gstHsn' in ('""'::jsonb, 'false'::jsonb, '0'::jsonb) then
        meta := jsonb_set(meta, '{gstHsn}', '"2202"'::jsonb);
    end if;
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
            select 'meta'::text as key, meta as value, 0::bigint as raw_index, 0::bigint as idx where spec.kind = 'meta'
            union all
            select s.key, s.value, 0::bigint, row_number() over (order by s.key collate "C") - 1
                from jsonb_each(case when spec.kind = 'stock' and jsonb_typeof(rows) = 'object' then rows else '{}'::jsonb end) s
            union all
            select null, e.value, e.ord - 1, row_number() over (order by e.ord) - 1
                from jsonb_array_elements(case when spec.kind not in ('meta','stock') and jsonb_typeof(rows) = 'array' then rows else '[]'::jsonb end)
                    with ordinality as e(value, ord)
                where spec.kind = 'price_supplier' or jsonb_typeof(e.value) = 'object'
            order by 4
        loop
            row_value := row_data.value;
            fallback := spec.collection || '[' || row_data.idx || ']';
            pointer := '/' || spec.collection || '/' || row_data.raw_index;
            if spec.kind = 'meta' then pointer := '/meta';
            elsif spec.kind = 'stock' then pointer := '/stock/' || replace(replace(row_data.key, '~', '~0'), '/', '~1');
            elsif spec.kind = 'price_supplier' then
                row_value := jsonb_build_object('name', alm_private.legacy_exact_text(row_value));
                if row_value -> 'name' = 'null'::jsonb then
                    perform alm_private.invalid('unsupported legacy price supplier entry');
                end if;
            end if;
            rid := case when spec.kind = 'price_supplier' then row_value ->> 'name'
                else coalesce(row_data.key, nullif(alm_private.legacy_exact_text(row_value -> 'id'), ''), fallback) end;
            reason := null;
            if row_value = 'null'::jsonb then reason := 'not a supplier name';
            elsif rid = fallback then reason := 'no legacy ID';
            elsif seen ? rid then reason := 'duplicate legacy ID in the file';
            else
                seen := seen || jsonb_build_object(rid, true);
                if exists (select 1 from jsonb_array_elements(case when jsonb_typeof(db -> 'deleted') = 'array'
                    then db -> 'deleted' else '[]'::jsonb end) t where jsonb_typeof(t.value) = 'object'
                    and coalesce(alm_private.legacy_exact_text(t.value -> 'coll'), '') = spec.collection
                    and coalesce(alm_private.legacy_exact_text(t.value -> 'rid'), '') = rid) then
                    reason := 'deleted in the same file (tombstone ' || spec.collection || ':' || rid || ')';
                end if;
            end if;
            if reason is not null then
                quarantine := array_append(quarantine, jsonb_build_object(
                    'kind', spec.kind, 'legacy_id', rid, 'reason', reason, 'source', pointer));
                continue;
            end if;
            if spec.kind = 'product' then
                if row_value -> 'avgCost' is null or row_value -> 'avgCost' = 'null'::jsonb then
                    row_value := jsonb_set(row_value, '{avgCost}', to_jsonb(alm_private.legacy_exact_number(row_value -> 'buyRate', 100)::numeric / 100));
                end if;
                if row_value -> 'openingCost' is null or row_value -> 'openingCost' = 'null'::jsonb then
                    row_value := jsonb_set(row_value, '{openingCost}', to_jsonb((case
                        when alm_private.legacy_exact_number(row_value -> 'avgCost', 100) > 0
                        then alm_private.legacy_exact_number(row_value -> 'avgCost', 100)
                        else alm_private.legacy_exact_number(row_value -> 'buyRate', 100) end)::numeric / 100));
                end if;
            end if;
            body := alm_private.legacy_exact_body(row_value, spec.kind);
            records := array_append(records, jsonb_build_object('kind', spec.kind, 'legacy_id', rid,
                'body', body, 'refs', alm_private.legacy_exact_refs(spec.kind, rid, body), 'source', pointer));
        end loop;
    end loop;
    return jsonb_build_object('digest', encode(extensions.digest(convert_to(raw, 'UTF8'), 'sha256'), 'hex'),
        'version', 'legacy-map-2', 'records', records, 'quarantine', quarantine, 'source', raw);
end;
$$;

do $migration$
declare
    source text := pg_get_functiondef('alm_private.import_legacy_api(text,jsonb)'::regprocedure);
    seam text := $seam$    perform pg_advisory_xact_lock(hashtextextended('legacy_import', 0));$seam$;
begin
    if (length(source) - length(replace(source, seam, ''))) / length(seam) <> 1 then
        raise exception 'legacy mapping guard: unexpected staging function';
    end if;
    execute replace(source, seam, $guard$    if p_terms ->> 'version' is distinct from 'legacy-map-2' then
        perform alm_private.invalid('unsupported legacy mapping version');
    end if;
    if p_terms is distinct from alm_private.legacy_exact_plan(p_terms ->> 'source') then
        perform alm_private.invalid('legacy mapping differs from source');
    end if;
$guard$ || seam);
end;
$migration$;

revoke all on function alm_private.legacy_exact_number(jsonb, integer), alm_private.legacy_exact_text(jsonb),
    alm_private.legacy_exact_body(jsonb, text), alm_private.legacy_exact_refs(text, text, jsonb),
    alm_private.legacy_exact_plan(text) from public, anon, authenticated;
