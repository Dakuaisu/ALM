-- A standalone GST number is reserved for one record identity. Creating a body requires an
-- empty reservation; replacing a body requires the version actually seen by the editor.
-- The existing request journal still handles retries before any validation or write.
create or replace function alm_private.save_gst_bill_api(p_request_id text, p_terms jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
    v_done jsonb;
    v_bill jsonb := p_terms -> 'bill';
    v_key text := 'gst-' || (p_terms #>> '{bill,id}');
    v_row public.gst_bills%rowtype;
    v_previous bigint;
    v_version bigint;
    v_total numeric;
begin
    perform alm_private.require_owner();
    v_done := alm_private.replay(p_request_id, 'save_gst_bill', p_terms);
    if v_done is not null then return v_done; end if;
    if btrim(coalesce(v_bill ->> 'customer', '')) = ''
        or jsonb_typeof(v_bill -> 'lines') is distinct from 'array'
        or alm_private.text_date(v_bill -> 'date') is null then
        perform alm_private.invalid('bill');
    end if;
    if jsonb_array_length(v_bill -> 'lines') = 0 then perform alm_private.invalid('bill'); end if;
    if exists (select 1 from jsonb_array_elements(v_bill -> 'lines') l
        where btrim(coalesce(l ->> 'item', '')) = ''
            or jsonb_typeof(l -> 'quantity') is distinct from 'number'
            or jsonb_typeof(l -> 'inclusive_rate') is distinct from 'number'
            or jsonb_typeof(l -> 'amount') is distinct from 'number') then
        perform alm_private.invalid('bill line');
    end if;
    if exists (select 1 from jsonb_array_elements(v_bill -> 'lines') l
        where (l ->> 'quantity')::numeric not between 1 and 4294967295
            or (l ->> 'quantity')::numeric <> trunc((l ->> 'quantity')::numeric)
            or (l ->> 'inclusive_rate')::numeric < 0
            or (l ->> 'inclusive_rate')::numeric <> trunc((l ->> 'inclusive_rate')::numeric)
            or (l ->> 'amount')::numeric <> (l ->> 'quantity')::numeric * (l ->> 'inclusive_rate')::numeric) then
        perform alm_private.invalid('bill line amount');
    end if;
    select sum((l ->> 'amount')::numeric) into v_total from jsonb_array_elements(v_bill -> 'lines') l;
    if v_total > 9223372036854775807 or mod(v_total, 100) <> 0 then
        perform alm_private.invalid('GST amount must total whole rupees');
    end if;
    if exists (select 1 from public.gst_deleted where id = v_key) then
        raise exception 'invalid_state: deleted' using errcode = 'ALM08';
    end if;
    select * into v_row from public.gst_bills where id = v_key for update;
    if not found or v_row.number is distinct from (v_bill ->> 'number')::bigint then
        raise exception 'stale_review' using errcode = 'ALM03';
    end if;
    if v_row.cancelled or coalesce((v_bill ->> 'cancelled')::boolean, false) then
        raise exception 'invalid_state: cancelled' using errcode = 'ALM08';
    end if;
    v_previous := (p_terms ->> 'previous')::bigint;
    v_version := case when v_row.body is not null then coalesce((v_row.body ->> 'edit_version')::bigint, 0) end;
    if v_previous is distinct from v_version then
        raise exception 'stale_review' using errcode = 'ALM03';
    end if;
    update public.gst_bills set body = jsonb_set(v_bill, '{edit_version}', to_jsonb(coalesce(v_version, 0) + 1)),
        rev = alm_private.bump() where id = v_key;
    return alm_private.record(p_request_id, 'save_gst_bill', p_terms, jsonb_build_object('gst_number', v_row.number));
end;
$$;
