# Harness

The production stack from `~/Projects/rotomodo/harness/build/prod/docker-compose.yml`,
run by NixOS as Podman containers on harness-node. Postgres is external (PlanetScale).

| Container (systemd unit) | Image | Notes |
|---|---|---|
| `harness-elasticsearch` (`podman-harness-elasticsearch`) | `docker.elastic.co/elasticsearch/elasticsearch:9.6.0` | 1g heap, 3g limit, `127.0.0.1:9200`; unit is ready only once healthy |
| `harness-app` (`podman-harness-app`) | `rotomodo/harness-app:latest` | `127.0.0.1:8080`, read-only, uid 65532, no caps, 1g |
| `harness-watchdog` (`podman-harness-watchdog`) | `rotomodo/harness-watchdog:latest` | ES health + R2 snapshot freshness, 64m |

| | |
|---|---|
| Public | `https://<domain>` → tunnel `harness` → `127.0.0.1:8080`. Set `domain` in `hosts/harness-node.nix`. |
| Not public | Elasticsearch (loopback only; use an SSH tunnel: `ssh -L 9200:localhost:9200 fred@harness-node`) |
| Secrets | `harness-env.age`, `cloudflare-tunnel-harness.age` |
| State | `/var/lib/harness/elasticsearch` (indices + cluster state). Everything else is in Postgres or R2. |

## Why Elasticsearch runs in a container

nixpkgs only packages Elasticsearch 7.17, and harness targets 9.6. The official image,
pinned in `default.nix` and run as a systemd unit, costs nothing measurable on Linux.
An upgrade only means changing the tag. The host takes care of the parts that matter
for ES: `vm.max_map_count`, memlock and the memory limit.

## First-time setup

### 1. Tunnel

```bash
cloudflared tunnel create harness
cloudflared tunnel route dns harness <domain>
cd secrets && nix run github:ryantm/agenix -- -e cloudflare-tunnel-harness.age
# paste ~/.cloudflared/<tunnel-id>.json
```

### 2. The env secret

```bash
cd secrets && nix run github:ryantm/agenix -- -e harness-env.age
```

It is sourced as shell, so quote values containing spaces or `$` (single quotes for a
literal `$`). Start from `build/prod/env/.env.example` in the harness repo. **Note:** the
server reads `DATABASE_URL`, not `HARNESS_DATABASE_URL`.

| Variable | Required | Goes to |
|---|---|---|
| `DATABASE_URL` | yes | app |
| `ELASTIC_PASSWORD` | yes | all three (ES bootstraps the `elastic` user with it) |
| `SMTP_*`, `OPENROUTER_API_KEY`, `LIQUID_API_KEY`, `EXA_API_KEY`, other app settings | as needed | app |
| `DATABASE_MAX_CONNECTIONS` (10), `ELASTIC_USERNAME` (elastic) | no | app (+ watchdog) |
| `R2_ACCESS_KEY_ID`, `R2_SECRET_ACCESS_KEY` | for snapshots | ES keystore only |
| `ES_SETTING_*` (e.g. `ES_SETTING_S3_CLIENT_DEFAULT_ENDPOINT`) | for snapshots | ES node settings |
| `WATCHDOG_HEARTBEAT_URL`, `ES_SNAPSHOT_*`, `ES_SLM_*`, `WATCHDOG_*` | no | watchdog |

`harness-secrets.service` splits the file so that each container only gets its own
part. These are fixed in Nix, and a value in the secret can't override them:
`ALLOW_FILE_SYSTEM_ACCESS=0`, `HARNESS_REQUIRE_ACCOUNTS=1`, `HARNESS_DEV=0`, `IP`, `PORT`,
`ES_URL`, `HARNESS_LEDGER`, `HARNESS_PUBLIC_URL` (from `domain`).

After changing the secret, redeploy and then:

```bash
sudo systemctl restart harness-secrets 'podman-harness-*'
```

### 3. Deploy the system

harness-node is the former freds-node (a kiosk), so this switch also removes
NetworkManager and the Plasma session. It is on Ethernet (DHCP on `eno1`). Use `boot`
and reboot so the network handover doesn't happen under your SSH session:

```bash
nixos-rebuild boot --flake .#harness-node --target-host fred@freds-node --use-remote-sudo
ssh fred@freds-node sudo reboot
```

Afterwards it is `harness-node` on the tailnet (check the Tailscale admin console if the
name didn't follow). Elasticsearch starts; the app and watchdog fail until step 4,
because their images aren't on the node yet.

### 4. Ship the images

```bash
applications/harness/deploy.sh             # builds in ~/Projects/rotomodo/harness, loads over ssh
```

### 5. Snapshots to R2 (once)

With `R2_ACCESS_KEY_ID`/`R2_SECRET_ACCESS_KEY` and
`ES_SETTING_S3_CLIENT_DEFAULT_ENDPOINT=<account_id>.r2.cloudflarestorage.com` in the
secret, `harness-es-keystore.service` loads the credentials into the ES keystore after
every start. The container is recreated on each start, so keys added by hand with
`elasticsearch-keystore` would be lost. Then register the repository and policy
once; both persist in the data directory:

```bash
ssh -L 9200:localhost:9200 fred@harness-node
curl -u elastic:$ELASTIC_PASSWORD -X PUT localhost:9200/_snapshot/r2 -H 'content-type: application/json' \
  -d '{"type":"s3","settings":{"bucket":"<bucket>","path_style_access":true}}'
curl -u elastic:$ELASTIC_PASSWORD -X PUT localhost:9200/_slm/policy/daily-r2 -H 'content-type: application/json' \
  -d '{"schedule":"0 30 3 * * ?","name":"<daily-{now/d}>","repository":"r2","retention":{"expire_after":"14d"}}'
```

## Day to day

```bash
applications/harness/deploy.sh                          # new app/watchdog images
journalctl -u podman-harness-app -f                      # logs (all containers log to journald)
systemctl status 'podman-harness-*' harness-es-keystore
sudo podman ps
```

Bump Elasticsearch by changing `applications.harness.elasticsearch.version` and
redeploying the system. Heap and memory limit are options there too.
