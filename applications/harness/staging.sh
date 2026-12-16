# harness-staging: what developers need to reach Harness staging (see staging.nix).
# ES_PORT, PG_PORT and SECRETS are set above this by Nix.
#
#   sudo harness-staging env      the block for build/staging/env/.env in the harness repo
#   sudo harness-staging status   container health, and the ports served on the tailnet

usage() {
  echo "usage: harness-staging env|status" >&2
  exit 2
}

[ "$(id -u)" = 0 ] || { echo "run with sudo: the staging passwords are root's" >&2; exit 1; }

value() { # file key
  sed -n "s/^$2=//p" "$SECRETS/$1"
}

host=$(tailscale status --json | jq -r '.Self.DNSName' | sed 's/\.$//')

case "${1:-}" in
  env)
    es_pw=$(value elasticsearch.env ELASTIC_PASSWORD)
    pg_pw=$(value postgres.env POSTGRES_PASSWORD)
    cat <<EOF
# ---- from \`harness-staging env\` ($(date -u +%F)) ----------------------------
ES_URL=http://$host:$ES_PORT
ELASTIC_USERNAME=elastic
ELASTIC_PASSWORD=$es_pw
DATABASE_URL=postgres://harness:$pg_pw@$host:$PG_PORT/harness
# -----------------------------------------------------------------------------
EOF
    ;;
  status)
    systemctl --no-pager --lines=0 status podman-harness-staging-elasticsearch podman-harness-staging-postgres harness-staging-serve || true
    echo
    es_pw=$(value elasticsearch.env ELASTIC_PASSWORD)
    curl -s -u "elastic:$es_pw" "http://127.0.0.1:$ES_PORT/_cat/indices/harness-*?v&s=index" || echo "Elasticsearch not answering on 127.0.0.1:$ES_PORT"
    echo
    tailscale serve status
    ;;
  *) usage ;;
esac
