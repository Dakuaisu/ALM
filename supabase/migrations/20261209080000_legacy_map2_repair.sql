-- legacy/js.rs coercions. All numeric mapping and migration arithmetic uses binary64.
create function alm_private.legacy_map_num(v jsonb) returns double precision
language plpgsql immutable set search_path = '' as $$
declare
    s text;
    n double precision;
begin
    case jsonb_typeof(v)
        when 'number' then s := v #>> '{}';
        when 'boolean' then return case when v = 'true'::jsonb then 1 else 0 end;
        when 'string' then
            -- Rust str::trim uses Unicode White_Space, not the database locale's classification.
            s := btrim(v #>> '{}', U&'\0009\000A\000B\000C\000D\0020\0085\00A0\1680\2000\2001\2002\2003\2004\2005\2006\2007\2008\2009\200A\2028\2029\202F\205F\3000');
            if lower(s collate "C") ~ '^[+-]?(inf|infinity)$' then
                perform alm_private.invalid('unsupported non-finite legacy number');
            end if;
        else return 0;
    end case;
    if s collate "C" !~ '^[+-]?([0-9]+([.][0-9]*)?|[.][0-9]+)([eE][+-]?[0-9]+)?$' then return 0; end if;
    begin
        n := s::double precision;
    exception when numeric_value_out_of_range then
        perform alm_private.invalid('unsupported legacy numeric range');
    end;
    if not (abs(n) <= 1e300::double precision) then
        perform alm_private.invalid('unsupported legacy numeric range');
    end if;
    return n;
end;
$$;

create function alm_private.legacy_map_truthy(v jsonb) returns boolean
language sql immutable set search_path = '' as $$
    select case jsonb_typeof(v)
        when 'boolean' then v = 'true'::jsonb
        when 'number' then alm_private.legacy_map_num(v) <> 0
        when 'string' then v <> '""'::jsonb
        when 'array' then true when 'object' then true else false end;
$$;

create function alm_private.legacy_map_decimal(n double precision) returns text
language plpgsql immutable set search_path = '' set extra_float_digits = 3 as $$
declare
    shortest numeric;
    bits bytea;
    mantissa bigint;
    exponent integer;
    exact numeric;
begin
    if not (abs(n) <= 1e300::double precision) then
        perform alm_private.invalid('unsupported legacy numeric spelling');
    end if;
    shortest := trim_scale(n::text::numeric);
    if n = trunc(n) and abs(n) < 1e21::double precision then
        if n = 0 then return n::text; end if;
        if abs(n) < 9007199254740992::double precision then return trunc(n)::bigint::text; end if;
    end if;
    if n = 0 then return n::text; end if;
    bits := float8send(abs(n));
    exponent := (get_byte(bits, 0) & 127) * 16 + (get_byte(bits, 1) >> 4);
    mantissa := get_byte(bits, 1) & 15;
    for i in 2..7 loop mantissa := mantissa * 256 + get_byte(bits, i); end loop;
    if exponent = 0 then
        exponent := -1074;
    else
        mantissa := mantissa + 4503599627370496;
        exponent := exponent - 1075;
    end if;
    exact := case when exponent >= 0 then mantissa * power(2::numeric, exponent)
        else mantissa * power(5::numeric, -exponent) * ('1e' || exponent)::numeric end;
    exact := case when n < 0 then -exact else exact end;
    if n = trunc(n) and abs(n) < 1e21::double precision then return trunc(exact)::text; end if;
    -- Shortest-round-trip printers can choose different last digits on an exact decimal tie.
    if abs(exact - shortest) * 2 = ('1e-' || scale(shortest))::numeric then
        perform alm_private.invalid('ambiguous legacy numeric spelling');
    end if;
    return shortest::text;
end;
$$;

create function alm_private.legacy_map_string(v jsonb) returns text
language plpgsql immutable set search_path = '' as $$
declare
    joined text;
begin
    case jsonb_typeof(v)
        when 'string' then return v #>> '{}';
        when 'boolean' then return v::text;
        when 'number' then return alm_private.legacy_map_decimal(alm_private.legacy_map_num(v));
        when 'object' then return '[object Object]';
        when 'array' then
            select coalesce(string_agg(case when e.value = 'null'::jsonb then ''
                else alm_private.legacy_map_string(e.value) end, ',' order by e.ord), '') into joined
            from jsonb_array_elements(v) with ordinality as e(value, ord);
            return joined;
        else return case when v is null then null else 'null' end;
    end case;
end;
$$;

create function alm_private.legacy_map_array(v jsonb) returns jsonb
language sql immutable set search_path = '' as $$
    select case when jsonb_typeof(v) = 'array' then v else '[]'::jsonb end;
$$;

create function alm_private.legacy_map_clock(db jsonb) returns bigint
language sql immutable set search_path = '' as $$
    select trunc(greatest(0, max(alm_private.legacy_map_num(r.v -> k.key))))::bigint
    from jsonb_each(db) c cross join lateral (
        select e.value from jsonb_array_elements(alm_private.legacy_map_array(c.value)) e
        union all select c.value where jsonb_typeof(c.value) = 'object'
        union all select e.value from jsonb_each(case when jsonb_typeof(c.value) = 'object'
            then c.value else '{}'::jsonb end) e
    ) as r(v) cross join (values ('ts'), ('_m'), ('created'), ('upd')) k(key);
$$;

create function alm_private.legacy_map_link(row_value jsonb, names jsonb) returns jsonb
language sql immutable set search_path = '' as $$
    select case when jsonb_typeof(row_value) = 'object' and not alm_private.legacy_map_truthy(row_value -> 'pid')
        then row_value || jsonb_build_object('pid', names -> alm_private.legacy_map_string(nullif(row_value -> 'item', 'null'::jsonb)))
        else row_value end;
$$;

-- The v1.3 repair allocates all product IDs first, then adjustments sorted by old stock key,
-- then supplier IDs and the hygiene log. v1.4 continues the same ID stream.
create function alm_private.legacy_map_upgrade(db jsonb, stamp bigint) returns jsonb
language plpgsql immutable set search_path = '' set extra_float_digits = 3 as $$
declare
    serial bigint := 0;
    today text := case when stamp / 86400000 <= date '9999-12-31' - date '1970-01-01'
        then to_char(date '1970-01-01' + (stamp / 86400000)::integer, 'YYYY-MM-DD') else '1970-01-01' end;
    schema_number double precision := alm_private.legacy_map_num(db #> '{meta,schema}');
    products jsonb := '{}'::jsonb;
    suppliers jsonb := '{}'::jsonb;
    stock jsonb := '{}'::jsonb;
    adjustments jsonb[] := '{}';
    duplicates text[] := '{}';
    orphans text[];
    entry record;
    r jsonb;
    lines jsonb;
    new_rows jsonb[];
    collection text;
    name text;
    stock_key text;
    delta double precision;
    msg text;
    row_stamp double precision;
begin
    if schema_number < 2 then
        foreach collection in array array['products','suppliers'] loop
            -- The stock pass between these collections is part of the ID allocation contract.
            if collection = 'suppliers' then
                for entry in select e.key, e.value from jsonb_each(db -> 'stock') e order by e.key collate "C" loop
                    stock_key := coalesce(products ->> entry.key, 'n:' || entry.key);
                    r := coalesce(stock -> stock_key, jsonb_build_object('_v', 1, '_m', stamp, '_d', 'legacy'));
                    stock := jsonb_set(stock, array[stock_key], r || jsonb_build_object(
                        'opening', alm_private.legacy_map_num(r -> 'opening') + alm_private.legacy_map_num(entry.value -> 'opening'),
                        'fridge', alm_private.legacy_map_num(r -> 'fridge') + alm_private.legacy_map_num(entry.value -> 'fridge')));
                    delta := alm_private.legacy_map_num(entry.value -> 'adjust');
                    if delta <> 0 then
                        serial := serial + 1;
                        adjustments := array_append(adjustments, jsonb_build_object('id', 'adj_mig' || serial,
                            'ts', stamp, 'date', today, 'device', 'migrate', 'key', stock_key, 'item', entry.key,
                            'from', 0, 'to', 0, 'delta', -delta, 'reason', 'Migrated balance (old adjustments)',
                            'note', '', 'eff', true, 'migrated', true, '_v', 1, '_m', stamp, '_d', 'legacy'));
                    end if;
                end loop;
                db := jsonb_set(db, '{stock}', stock);
            end if;
            new_rows := '{}';
            for r in select value from jsonb_array_elements(db -> collection) with ordinality as e(value, ord) order by ord loop
                if not alm_private.legacy_map_truthy(r -> 'id') then
                    serial := serial + 1;
                    r := r || jsonb_build_object('id', left(collection, 1) || '_mig' || serial);
                end if;
                if collection = 'products' then
                    name := r ->> 'item';
                    if products ? name then duplicates := array_append(duplicates, name);
                    else products := products || jsonb_build_object(name, alm_private.legacy_map_string(r -> 'id')); end if;
                else
                    name := r ->> 'name';
                    if not suppliers ? name then
                        suppliers := suppliers || jsonb_build_object(name, alm_private.legacy_map_string(r -> 'id'));
                    end if;
                end if;
                new_rows := array_append(new_rows, r);
            end loop;
            db := jsonb_set(db, array[collection], to_jsonb(new_rows));
        end loop;
        new_rows := '{}';
        for r in select value from jsonb_array_elements(db -> 'stockLog') with ordinality as e(value, ord) order by ord loop
            if nullif(r -> 'eff', 'null'::jsonb) is null then r := r || '{"eff":false}'::jsonb; end if;
            if not alm_private.legacy_map_truthy(r -> 'key') then
                name := alm_private.legacy_map_string(nullif(r -> 'item', 'null'::jsonb));
                stock_key := coalesce(products ->> name, 'n:' || case when alm_private.legacy_map_truthy(r -> 'item') then name else '' end);
                r := r || jsonb_build_object('key', stock_key);
            end if;
            new_rows := array_append(new_rows, r);
        end loop;
        db := jsonb_set(db, '{stockLog}', to_jsonb(new_rows || adjustments));
        foreach collection in array array['sales','purchases','purchaseOrders','gstBills','crates'] loop
            new_rows := '{}';
            for r in select value from jsonb_array_elements(db -> collection) with ordinality as e(value, ord) order by ord loop
                if collection = 'crates' then
                    if jsonb_typeof(r -> 'components') = 'array' then
                        select coalesce(jsonb_agg(alm_private.legacy_map_link(e.value, products) order by e.ord), '[]'::jsonb)
                            into lines from jsonb_array_elements(r -> 'components') with ordinality as e(value, ord);
                        r := jsonb_set(r, '{components}', lines);
                    end if;
                else
                    select coalesce(jsonb_agg(case when jsonb_typeof(e.value -> 'components') = 'array' then
                        jsonb_set(alm_private.legacy_map_link(e.value, products), '{components}',
                            (select coalesce(jsonb_agg(alm_private.legacy_map_link(c.value, products) order by c.ord), '[]'::jsonb)
                             from jsonb_array_elements(e.value -> 'components') with ordinality as c(value, ord)))
                        else alm_private.legacy_map_link(e.value, products) end order by e.ord), '[]'::jsonb)
                        into lines from jsonb_array_elements(r -> 'items') with ordinality as e(value, ord);
                    r := jsonb_set(r, '{items}', lines);
                    if collection = 'purchaseOrders' and not alm_private.legacy_map_truthy(r -> 'supId') then
                        name := case when alm_private.legacy_map_truthy(r -> 'supplier')
                            then alm_private.legacy_map_string(r -> 'supplier') else '' end;
                        r := r || jsonb_build_object('supId', suppliers -> name);
                    end if;
                end if;
                new_rows := array_append(new_rows, r);
            end loop;
            db := jsonb_set(db, array[collection], to_jsonb(new_rows));
        end loop;
        foreach collection in array array['sales','gstBills','payments','expenses','purchaseOrders','purchases',
            'products','customers','suppliers','crates','godown','stockLog'] loop
            new_rows := '{}';
            for r in select e.value from jsonb_array_elements(db -> collection) with ordinality as e(value, ord) order by e.ord loop
                if nullif(r -> '_v', 'null'::jsonb) is null then
                    row_stamp := coalesce(nullif(alm_private.legacy_map_num(r -> 'created'), 0),
                        nullif(alm_private.legacy_map_num(r -> 'ts'), 0), stamp::double precision);
                    r := r || jsonb_build_object('_v', 1, '_m', row_stamp, '_d', 'legacy');
                end if;
                new_rows := array_append(new_rows, r);
            end loop;
            db := jsonb_set(db, array[collection], to_jsonb(new_rows));
        end loop;
        select array_agg(substr(k, 3) order by k collate "C") into orphans
            from jsonb_object_keys(stock) as keys(k) where starts_with(k, 'n:');
        if cardinality(duplicates) > 0 or orphans is not null then
            msg := 'Data hygiene: '
                || case when cardinality(duplicates) > 0 then 'duplicate product name(s): ' || array_to_string(duplicates, ', ') || '. ' else '' end
                || case when orphans is not null then cardinality(orphans) || ' old product name(s) still hold stock history from renames: '
                    || array_to_string(orphans[1:12], ', ') else '' end;
            serial := serial + 1;
            db := jsonb_set(db, '{log}', (db -> 'log') || jsonb_build_array(jsonb_build_object(
                'id', 'lg_mig' || serial, 'ts', stamp, 'date', today, 'device', 'migrate', 'type', 'migrate', 'msg', msg,
                '_v', 1, '_m', stamp, '_d', 'legacy')));
        end if;
        db := jsonb_set(db, '{log}', (db -> 'log') || jsonb_build_array(jsonb_build_object(
            'ts', stamp, 'date', today, 'device', 'migrate', 'type', 'migrate',
            'msg', 'Upgraded data to v1.3 (id-linked stock & lines, log-derived adjustments)')));
        db := jsonb_set(db, '{meta,schema}', '2'::jsonb);
    end if;
    if schema_number < 3 then
        new_rows := '{}';
        for r in select value from jsonb_array_elements(db -> 'log') with ordinality as e(value, ord) order by ord loop
            if not alm_private.legacy_map_truthy(r -> 'id') then
                serial := serial + 1;
                r := r || jsonb_build_object('id', 'lg_mig' || serial);
            end if;
            if nullif(r -> '_v', 'null'::jsonb) is null then
                row_stamp := coalesce(nullif(alm_private.legacy_map_num(r -> 'ts'), 0), stamp::double precision);
                r := r || jsonb_build_object('_v', 1, '_m', row_stamp, '_d',
                    case when alm_private.legacy_map_truthy(r -> 'device') then alm_private.legacy_map_string(r -> 'device') else 'legacy' end);
            end if;
            new_rows := array_append(new_rows, r);
        end loop;
        db := jsonb_set(jsonb_set(db, '{log}', to_jsonb(new_rows)), '{meta,schema}', '3'::jsonb);
        if nullif(db #> '{meta,_v}', 'null'::jsonb) is null then
            db := jsonb_set(db, '{meta}', (db -> 'meta') || jsonb_build_object('_v', 1, '_m', stamp, '_d', 'legacy'));
        end if;
    end if;
    return db;
end;
$$;

create function alm_private.legacy_map_repair(src jsonb, marker text, stamp bigint) returns jsonb
language plpgsql immutable set search_path = '' set extra_float_digits = 3 as $$
declare
    db jsonb := src;
    meta jsonb;
    collection text;
    r jsonb;
    at_index bigint;
    new_rows jsonb[];
    field text;
    average double precision;
begin
    meta := '{"name":"","tagline":"","owner":"","mobile":"","address":"","gst":"","fssai":"","msme":"", "loadingCharge":0,"syncUrl":"","lastSync":0,"defaultReorder":5,"gstRate":18,"gstHsn":"2202"}'::jsonb
        || (select coalesce(jsonb_object_agg(e.key, e.value), '{}'::jsonb)
            from jsonb_each(case when jsonb_typeof(src -> 'meta') = 'object' then src -> 'meta' else '{}'::jsonb end) e
            where e.value <> 'null'::jsonb);
    if not alm_private.legacy_map_truthy(meta -> 'gstHsn') then meta := jsonb_set(meta, '{gstHsn}', '"2202"'); end if;
    if alm_private.legacy_map_num(meta -> 'rev') <= 0 then meta := jsonb_set(meta, '{rev}', '0'); end if;
    db := jsonb_set(db, '{meta}', meta);
    if jsonb_typeof(db -> 'stock') is distinct from 'object' then db := jsonb_set(db, '{stock}', '{}'::jsonb); end if;
    foreach collection in array array['products','customers','suppliers','sales','purchases','purchaseOrders',
        'expenses','payments','crates','priceSuppliers','gstBills','stockLog','log','godown','deleted'] loop
        new_rows := '{}';
        for r, at_index in select e.value, e.ord - 1
            from jsonb_array_elements(alm_private.legacy_map_array(src -> collection)) with ordinality as e(value, ord)
            where collection = 'priceSuppliers' or jsonb_typeof(e.value) = 'object' order by e.ord loop
            if jsonb_typeof(r) = 'object' then r := r || jsonb_build_object(marker, at_index); end if;
            field := case collection when 'products' then 'item' when 'godown' then 'item'
                when 'customers' then 'name' when 'suppliers' then 'name' end;
            if field is not null then r := r || jsonb_build_object(field,
                coalesce(alm_private.legacy_map_string(nullif(r -> field, 'null'::jsonb)), '')); end if;
            if collection = 'products' then
                if nullif(r -> 'avgCost', 'null'::jsonb) is null then
                    r := r || jsonb_build_object('avgCost', alm_private.legacy_map_num(r -> 'buyRate'));
                end if;
                if nullif(r -> 'openingCost', 'null'::jsonb) is null then
                    average := alm_private.legacy_map_num(r -> 'avgCost');
                    r := r || jsonb_build_object('openingCost', case when average > 0 then average
                        else alm_private.legacy_map_num(r -> 'buyRate') end);
                end if;
            elsif collection in ('sales','purchases','purchaseOrders','gstBills') then
                r := r || jsonb_build_object('items', (select coalesce(jsonb_agg(e.value order by e.ord), '[]'::jsonb)
                    from jsonb_array_elements(alm_private.legacy_map_array(r -> 'items')) with ordinality as e(value, ord)
                    where jsonb_typeof(e.value) = 'object'));
            end if;
            new_rows := array_append(new_rows, r);
        end loop;
        db := jsonb_set(db, array[collection], to_jsonb(new_rows));
    end loop;
    return alm_private.legacy_map_upgrade(db, stamp);
end;
$$;

revoke all on function alm_private.legacy_map_num(jsonb), alm_private.legacy_map_truthy(jsonb),
    alm_private.legacy_map_decimal(double precision), alm_private.legacy_map_string(jsonb),
    alm_private.legacy_map_array(jsonb), alm_private.legacy_map_clock(jsonb),
    alm_private.legacy_map_link(jsonb,jsonb), alm_private.legacy_map_upgrade(jsonb,bigint),
    alm_private.legacy_map_repair(jsonb,text,bigint) from public, anon, authenticated;
