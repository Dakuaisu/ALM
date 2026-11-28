#!/usr/bin/env bash
set +x
set -euo pipefail

cd "$(dirname "$0")/.."
set -a
. ../.env >/dev/null 2>&1
set +a

base=${SUPABASE_URL:-}
public_key=${SUPABASE_PUBLISHABLE_KEY:-}
service_key=${SUPABASE_SECRET_KEY:-}
if [[ ! $base =~ ^https://[a-zA-Z0-9.-]+/?$ ]] ||
   [[ ! $public_key =~ ^[a-zA-Z0-9._-]+$ ]] ||
   [[ ! $service_key =~ ^[a-zA-Z0-9._-]+$ ]]; then
    printf 'configuration: 000\n'
    exit 1
fi
base=${base%/}

versions=()
previous=
for file in ../supabase/migrations/*.sql; do
    name=${file##*/}
    if [[ ! $name =~ ^([0-9]{14})_[a-zA-Z0-9_]+\.sql$ ]]; then
        printf 'migration versions: 000\n'
        exit 1
    fi
    version=${BASH_REMATCH[1]}
    if [[ $previous == "$version" ]]; then
        printf 'migration versions: 000\n'
        exit 1
    fi
    versions+=("$version")
    previous=$version
done
printf 'local migrations: %s\n' "${#versions[@]}"
payload=$(jq -cn --args '{p_versions: $ARGS.positional}' "${versions[@]}")
response=$(mktemp "${TMPDIR:-/tmp}/alm-hosted-check.XXXXXXXX")
trap 'rm -f "$response"' EXIT

request() {
    local path=$1 key=$2 method=$3 status escaped
    escaped=${payload//\\/\\\\}
    escaped=${escaped//\"/\\\"}
    status=$(
        {
            printf 'url = "%s%s"\nheader = "apikey: %s"\n' "$base" "$path" "$key"
            if [[ $method == POST ]]; then
                printf 'request = "POST"\nheader = "Content-Type: application/json"\ndata = "%s"\n' "$escaped"
            fi
        } | curl -q --silent --max-time 20 --proto '=https' --max-redirs 0 --noproxy '*' \
            --config - --output "$response" --write-out '%{http_code}' 2>/dev/null
    ) || status=000
    printf '%s' "$status"
}

health=$(request /auth/v1/health "$public_key" GET)
printf 'auth: %s\n' "$health"
rest=$(request /rest/v1/ "$service_key" GET)
printf 'REST: %s\n' "$rest"
rpc=$(request /rest/v1/rpc/hosted_migration_count "$service_key" POST)
printf 'migration RPC: %s\n' "$rpc"

matched=unavailable
if [[ $rpc == 200 ]]; then
    matched=$(jq -er 'if type == "number" and . >= 0 and floor == . then . else error("invalid") end' "$response" 2>/dev/null) || matched=unavailable
fi
printf 'matched migrations: %s\n' "$matched"
[[ $health == 200 && $rest == 200 && $rpc == 200 && $matched == "${#versions[@]}" ]]
