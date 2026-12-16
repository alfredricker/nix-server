# harness-staging: Harness staging from the node (see staging.nix).
# ES_PORT, SECRETS, ENV_DIR, PODMAN and SYNC_IMAGE are set above this by Nix.
#
#   sudo harness-staging status            container health and staging's indices
#   sudo harness-staging diff              what production and staging have that the other lacks
#   sudo harness-staging pull [--overwrite]
#                                          production -> staging: the rotomodo.com accounts,
#                                          their agents and data (never deletes)
#   sudo harness-staging push [--overwrite] [--yes]
#                                          staging -> production (asks first)
#
# diff/pull/push run `harness-client staging ...` (crates/sync in the harness repo) from the
# production app image, on both podman networks, with both sides' credentials; see
# `harness-staging diff --help` for the options (--domain, --overwrite, --yes).

usage() {
  echo "usage: harness-staging status | diff | pull [--overwrite] | push [--overwrite] [--yes]" >&2
  exit 2
}

[ "$(id -u)" = 0 ] || { echo "run with sudo: the passwords it needs are root's" >&2; exit 1; }

value() { # file key
  sed -n "s/^$2=//p" "$1"
}

case "${1:-}" in
  status)
    systemctl --no-pager --lines=0 status podman-harness-staging-elasticsearch podman-harness-staging-postgres podman-harness-staging-app || true
    echo
    es_pw=$(value "$SECRETS/elasticsearch.env" ELASTIC_PASSWORD)
    curl -s -u "elastic:$es_pw" "http://127.0.0.1:$ES_PORT/_cat/indices/harness-*?v&s=index" \
      || echo "Elasticsearch not answering on 127.0.0.1:$ES_PORT"
    ;;
  diff | pull | push)
    # Both sides' credentials, for this run only (podman takes --env-file values literally).
    env_file=$(mktemp -p "$ENV_DIR" sync.XXXXXX)
    trap 'rm -f "$env_file"' EXIT
    (
      set -a
      # shellcheck disable=SC1091
      . /run/secrets/harness-env
      set +a
      printf 'HARNESS_SYNC_PROD_DATABASE_URL=%s\n' "$DATABASE_URL"
      printf 'HARNESS_SYNC_PROD_ES_URL=http://harness-elasticsearch:9200\n'
      printf 'HARNESS_SYNC_PROD_ES_PASSWORD=%s\n' "$ELASTIC_PASSWORD"
    ) > "$env_file"
    {
      printf 'HARNESS_SYNC_STAGING_DATABASE_URL=postgres://harness:%s@harness-staging-postgres:5432/harness\n' \
        "$(value "$SECRETS/postgres.env" POSTGRES_PASSWORD)"
      printf 'HARNESS_SYNC_STAGING_ES_URL=http://harness-staging-elasticsearch:9200\n'
      printf 'HARNESS_SYNC_STAGING_ES_PASSWORD=%s\n' "$(value "$SECRETS/elasticsearch.env" ELASTIC_PASSWORD)"
    } >> "$env_file"
    tty=()
    [ -t 0 ] && tty=(-t)
    "$PODMAN" run --rm -i "${tty[@]}" --network harness --network harness-staging \
      --env-file "$env_file" "$SYNC_IMAGE" staging "$@"
    ;;
  *) usage ;;
esac
