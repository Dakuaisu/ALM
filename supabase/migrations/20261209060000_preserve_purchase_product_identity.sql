do $migration$
declare
    source text := pg_get_functiondef('alm_private.save_product_api(text,jsonb)'::regprocedure);
    seam text := '    v_out := alm_private.save_product_body(p_request_id, p_terms);';
begin
    if (length(source) - length(replace(source, seam, ''))) / length(seam) <> 1 then
        raise exception 'save product create guard: unexpected authority function';
    end if;
    execute replace(source, seam, $guard$    if (p_terms ->> 'new')::boolean and (
        exists (select 1 from public.purchase_lines where product_id = v_id)
        or exists (select 1 from public.purchase_receipts
            where inventory_recorded and inventory_product = v_id)
    ) then
        raise exception 'invalid_state: retained purchase product ID' using errcode = 'ALM08';
    end if;
$guard$ || seam);
end;
$migration$;
