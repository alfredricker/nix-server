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
| Not public | Elasticsearch (loopback only; admins: `ssh -L 9200:localhost:9200 fred@harness-node`) |
| Secrets | `harness-env.age`, `harness-r2.age`, `cloudflare-tunnel-harness.age` |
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
| `ES_SETTING_*` | no | ES node settings |
| `WATCHDOG_HEARTBEAT_URL`, `ES_SNAPSHOT_*`, `ES_SLM_*`, `WATCHDOG_*` | no | watchdog |

The R2 credentials are not in this file but in `harness-r2.age` (step 5), so the app can
never receive them. `harness-secrets.service` splits the two files so that each container
only gets its own part. These are fixed in Nix, and a value in the secret can't override them:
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

From the harness repo (the deploy script lives there, next to the Dockerfiles):

```bash
cd ~/Projects/rotomodo/harness && ./deploy.sh   # builds for amd64, loads over ssh, restarts
```

### 5. Snapshots to R2

`harness-r2.age` holds `R2_ENDPOINT`, `R2_BUCKET`, `R2_ACCESS_KEY_ID` and
`R2_SECRET_ACCESS_KEY` (format: `build/prod/env/r2.env.example` in the harness repo; the
keys need Object Read & Write on that bucket only). To change it:

```bash
cd secrets && nix run github:ryantm/agenix -- -e harness-r2.age
```

Nothing else to do by hand. The endpoint becomes ES's `s3.client.default.endpoint`
(no region or path-style setting is needed with R2). After every ES start,
`harness-es-keystore.service` loads the keys into the keystore (the container is
recreated on each start, so keys added by hand with `elasticsearch-keystore` would be
lost), reloads them, and registers repository `r2` (`<bucket>/elasticsearch`, verified,
so a wrong bucket or key fails the unit) and SLM policy `daily-r2` (03:30 UTC, kept 14 days,
at least 3, global state included so a restore brings back API keys). Schedule and
retention are `applications.harness.snapshots.*` options. The watchdog warns once the
newest snapshot is over 26 hours old.

Restore (into an empty cluster, e.g. a fresh node; over the SSH tunnel):

```bash
curl -u elastic:$ELASTIC_PASSWORD 'localhost:9200/_snapshot/r2/_all?order=desc&size=5'
curl -u elastic:$ELASTIC_PASSWORD -X POST 'localhost:9200/_snapshot/r2/<snapshot>/_restore' \
  -H 'content-type: application/json' -d '{"include_global_state":true,"feature_states":["security"]}'
```

## Day to day

```bash
(cd ~/Projects/rotomodo/harness && ./deploy.sh)          # new app/watchdog images
journalctl -u podman-harness-app -f                      # logs (all containers log to journald)
systemctl status 'podman-harness-*' harness-es-keystore
sudo podman ps
```

Bump Elasticsearch by changing `applications.harness.elasticsearch.version` and
redeploying the system. Heap and memory limit are options there too.

## Staging

`staging.nix` (`applications.harness.staging.enable`) runs a second, smaller stack for
unstable work at `https://staging.<domain>`, through the same `harness` tunnel. It shares
nothing with production except the model, search and mail keys
(`staging.sharedSettings`, copied out of `harness-env` by name; production's database and
Elasticsearch settings never reach it):

| Container (systemd unit) | Loopback port | State |
|---|---|---|
| `harness-staging-app` | 8081 (the tunnel's target) | image `rotomodo/harness-app:staging`, from `./deploy.sh --staging` (any branch) |
| `harness-staging-elasticsearch` | 9210 | `/var/lib/harness-staging/elasticsearch` (512m heap, 1.5g limit) |
| `harness-staging-postgres` | none (`podman exec … psql`) | `/var/lib/harness-staging/postgres` |

Only emails at `staging.signupDomains` (default: the main domain) can make an account.
Developers reach staging only as signed-in users: the website, the desktop app signed in to
it, or the CLI (`HARNESS_ENV=staging harness login`). Its own passwords are generated on
first start in `/var/lib/harness-staging/secrets/` and never leave the node. A deploy that
changes a mapping is safe: the app upgrades every account's indices when it starts.

First time: route the hostname to the tunnel, deploy this, then ship the image:

```bash
cloudflared tunnel route dns harness staging.<domain>
cd ~/Projects/rotomodo/harness && ./deploy.sh --staging
```

```bash
sudo harness-staging status              # containers and indices
sudo harness-staging diff                # what each side has that the other lacks
sudo harness-staging pull                # production -> staging
sudo harness-staging push                # staging -> production (shows the plan, asks first)
```

`pull` and `push` carry the `@rotomodo.com` accounts (`--domain` for others), their
personal agents, their organizations and those organizations' agents, with the
Elasticsearch data of each. They never delete; by default they only add what the other side
lacks, and `--overwrite` also replaces agents and documents that differ. An organization
with members outside the domain keeps its shared data where it is. Both sides must be on
the same migrations and index schemas (deploy the same build), or nothing is written. It
runs from production's image, so it needs a production deploy that includes `crates/sync`.

To wipe staging: stop the `podman-harness-staging-*` units, delete `/var/lib/harness-staging`,
redeploy (or restart the units).
