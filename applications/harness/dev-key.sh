# harness-dev-key: a developer's Elasticsearch API key, reaching every index of their
# namespace (harness-<kind>-<namespace>, and the .upgrade copies schema upgrades make)
# and nothing else: no other namespace, no cluster state, no minting keys.
#
#   sudo harness-dev-key <namespace> [expiration]   mint one (default 180d); prints it
#   sudo harness-dev-key --revoke <namespace>       invalidate that namespace's keys
#   sudo harness-dev-key --list                     the dev keys still active

keystore_env=${HARNESS_KEYSTORE_ENV:-/run/harness/keystore.env}
es_url=${ES_URL:-http://127.0.0.1:9200}

usage() {
  echo "usage: harness-dev-key <namespace> [expiration] | --revoke <namespace> | --list" >&2
  exit 2
}

[ -r "$keystore_env" ] || { echo "can't read $keystore_env: run it with sudo" >&2; exit 1; }
set -a
# shellcheck source=/dev/null
. "$keystore_env"
set +a

es() { # method path [json]
  local args=(-sS --fail-with-body -u "elastic:$ELASTIC_PASSWORD" -X "$1" "$es_url$2" -H 'content-type: application/json')
  [ $# -ge 3 ] && args+=(-d "$3")
  curl "${args[@]}"
}

valid() {
  if ! [[ $1 =~ ^[a-z0-9][a-z0-9_-]*$ ]]; then
    echo "a namespace is lowercase letters, digits, - and _" >&2; exit 2
  fi
  if [[ $1 == u-* || $1 == sim-* ]]; then
    echo "u-* namespaces belong to accounts and sim-* to scenarios; pick another" >&2; exit 2
  fi
}

case "${1:-}" in
  --list)
    es GET '/_security/api_key?name=dev-*&active_only=true' \
      | jq -r '.api_keys[] | "\(.name)\texpires \(.expiration / 1000 | todate)"'
    ;;
  --revoke)
    [ $# -eq 2 ] || usage
    valid "$2"
    es DELETE /_security/api_key "$(jq -nc --arg n "dev-$2" '{name: $n}')" \
      | jq -r '"invalidated \(.invalidated_api_keys | length) key(s)"' >&2
    ;;
  "" | -*)
    usage
    ;;
  *)
    ns=$1
    valid "$ns"
    body=$(jq -nc --arg ns "$ns" --arg exp "${2:-180d}" '{
      name: "dev-\($ns)",
      expiration: $exp,
      role_descriptors: { dev: {
        cluster: ["cluster:monitor/health", "cluster:monitor/main", "cluster:monitor/task/get"],
        indices: [{
          names: [("ctx", "rules", "tools", "skills", "obj", "objhist", "art") as $p
                  | "harness-\($p)-\($ns)", "harness-\($p)-\($ns).upgrade"],
          privileges: ["all"]
        }]
      } }
    }')
    es POST /_security/api_key "$body" | jq -r .encoded
    echo "dev-$ns: put this in build/dev/env/.env.local as ES_API_KEY, with HARNESS_OWNER=$ns" >&2
    ;;
esac
