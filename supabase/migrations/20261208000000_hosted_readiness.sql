-- The Supabase ledger records applied migration versions, not schema equivalence. Limit the
-- result to repository versions supplied by the administrative readiness check.
create function public.hosted_migration_count(p_versions text[])
returns bigint
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
    result bigint;
begin
    if pg_catalog.to_regclass('supabase_migrations.schema_migrations') is null then
        return null;
    end if;
    execute 'select count(distinct version) from supabase_migrations.schema_migrations '
        'where version = any($1)' into result using p_versions;
    return result;
end;
$$;

revoke all on function public.hosted_migration_count(text[]) from public, anon, authenticated;
grant execute on function public.hosted_migration_count(text[]) to service_role;
