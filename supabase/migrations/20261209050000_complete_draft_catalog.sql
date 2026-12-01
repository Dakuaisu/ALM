-- Every active SKU is a draft choice; an explicit provisional rate still overrides sell.
do $migration$
declare
    source text := pg_get_functiondef('alm_private.pull_projection_body(bigint)'::regprocedure);
    old_catalog text := $old$'id', id, 'name', item, 'rate', provisional_minor) order by id)
        from public.products where provisional_minor is not null and rev > v_since$old$;
    new_catalog text := $new$'id', id, 'name', item, 'rate', coalesce(provisional_minor, sell_minor)) order by id)
        from public.products where rev > v_since$new$;
begin
    if (length(source) - length(replace(source, old_catalog, ''))) / length(old_catalog) <> 1 then
        raise exception 'draft catalog not found';
    end if;
    execute replace(source, old_catalog, new_catalog);
end;
$migration$;
