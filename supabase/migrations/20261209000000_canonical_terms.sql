-- Local development schema, continued: a date or draft ID in command terms takes only the form
-- a device reads back. `text_date` took any PostgreSQL date input (`infinity`, `epoch`, `today`
-- in the server's time zone, BC and five-digit years, `05/04/2025` in the server's DateStyle)
-- and `valid_draft_id` any 1-64 bytes of [A-Za-z0-9_:-], while a device decodes every pulled
-- row with `BillDate::from_str` (`YYYY-MM-DD`, years 0001-9999) and `DraftId::parse`, and one
-- row it cannot read fails the whole pull. Both now accept exactly what the core reads and
-- refuse anything else as invalid terms (ALM05) before a row is written; a Manager's Cash Book
-- close reads its date the same way. Rows already stored are not revalidated.

create or replace function alm_private.text_date(p_value jsonb)
returns date
language plpgsql
immutable
set search_path = ''
as $$
declare
    v_text text;
begin
    if p_value is null or pg_catalog.jsonb_typeof(p_value) = 'null' then
        return null;
    end if;
    if pg_catalog.jsonb_typeof(p_value) = 'string' then
        v_text := p_value #>> '{}';
    end if;
    if v_text is null or v_text collate pg_catalog."C" operator(pg_catalog.!~) '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
        raise exception 'invalid_terms: date' using errcode = 'ALM05';
    end if;
    -- make_date refuses year 0 and any day the month does not have.
    return pg_catalog.make_date(pg_catalog.substr(v_text, 1, 4)::integer,
        pg_catalog.substr(v_text, 6, 2)::integer, pg_catalog.substr(v_text, 9, 2)::integer);
exception when datetime_field_overflow then
    raise exception 'invalid_terms: date' using errcode = 'ALM05';
end;
$$;

-- `DraftId::parse`: a decimal u64 without leading zeros, or `<account>:<device>-<u64>` with
-- exactly one `:`, a non-empty device and an origin of at most 43 bytes.
create or replace function alm_private.valid_draft_id(p_draft text)
returns boolean
language sql
immutable
set search_path = ''
as $$
    select coalesce(pg_catalog.octet_length(p_draft) <= 64
        and (m[1] is null or pg_catalog.octet_length(m[1]) <= 43)
        and (pg_catalog.length(m[2]) < 20
            or m[2] collate pg_catalog."C" operator(pg_catalog.<=) '18446744073709551615'), false)
    from pg_catalog.regexp_match(p_draft collate pg_catalog."C",
        '^(?:([A-Za-z0-9_-]*:[A-Za-z0-9_-]+)-)?(0|[1-9][0-9]{0,19})$') m;
$$;

do $migration$
declare
    v_source text := pg_catalog.pg_get_functiondef(
        'alm_private.manager_limits(text,text,jsonb)'::regprocedure);
    v_old text := $old$        begin
            v_day := (p_terms ->> 'date')::date;
        exception when others then
            v_day := null;
        end;$old$;
    v_new text := $new$        v_day := alm_private.text_date(p_terms -> 'date');$new$;
begin
    if (length(v_source) - length(replace(v_source, v_old, ''))) / length(v_old) <> 1 then
        raise exception 'canonical terms: manager_limits does not match';
    end if;
    execute replace(v_source, v_old, v_new);
end;
$migration$;

revoke all on function alm_private.text_date(jsonb) from public, anon, authenticated;
revoke all on function alm_private.valid_draft_id(text) from public, anon, authenticated;
revoke all on function alm_private.manager_limits(text, text, jsonb) from public, anon, authenticated;
