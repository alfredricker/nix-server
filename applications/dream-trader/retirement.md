# Dream Trader retirement

> main-node was renamed media-node on 2026-12-15. This is a historical record, so it keeps the old name.

Dream Trader was deprecated on main-node on 2026-09-28. If the project resumes,
it will run on another server. The `dream-trader/` modules are still imported
by `main-node.nix`, but every unit they define is masked (`enable = false`), so
`switch` stopped them and nothing, including a dependency, can start them again.
The Nix code, database, market data, releases and secret are all retained for
migration. Nothing was deleted.

Deployed generation:

```
/nix/store/lc03c3aj4xhfi6fgn0bh76z5jp9md9g6-nixos-system-main-node-26.11.20260917.e554fab
```

Before the change, the repository evaluated to exactly the running generation
(`q6hmkrqk…`). The only differences were the eight masked units and their
scripts leaving the closure. No other package changed.

## What is off

| Unit | Was |
|---|---|
| `dream-trader.service` | consolidated paper runtime (scanner, broker, reconciliation, alerts) |
| `dream-trader-failure-alert.service` | `OnFailure` pager for the runtime |
| `dream-trader-pystats.service` | FastAPI stats engine on `127.0.0.1:8420` |
| `dream-trader-discord-bridge.service` | ntfy.sh → Discord alert mirror |
| `dream-trader-secrets.service` | split the age secret into `/run/dream-trader-secrets/*.env` |
| `dream-trader-db-passwords.service` | re-applied the four role passwords at boot |
| `dream-trader-db-backup.service` / `.timer` | nightly `pg_dump`, 14-day retention |

The role passwords are already stored in PostgreSQL, so masking the password
unit doesn't lock anything out. Since the timer is masked, the retention sweep
is off too, and the existing nightly dumps will stay until someone deletes them.
`/run/dream-trader-secrets/` (Alpaca keys, readable only by `dream-trader`)
will disappear on the next reboot.

Verified after deploy: all eight units are `masked` and inactive, no process
runs as `dream-trader`, nothing listens on 8420, `systemctl --failed` is empty,
and postgresql, cinemafred, jellyfin, portfolio, nginx and the tunnels are all
active.

## What is retained on main-node

Inventory as of 2026-09-28:

| Item | Location | Size | Notes |
|---|---|---|---|
| Database | PostgreSQL 16, database `dreamtrader` | 98 MB | Roles `dreamtrader`, `dt_runner`, `dt_worker`, `dt_dashboard`. `pg_hba` still allows password logins over loopback and Tailscale (`100.64.0.0/10`). |
| **Final dump** | `/data/backups/dream-trader/final-dreamtrader-2026-09-28.dump` | 5.3 MB | Taken after the services stopped. SHA-256 is in `SHA256SUMS` next to it (`d2570ba3…5475055`). Its name deliberately falls outside the `dreamtrader-*.dump` retention glob. `pg_restore --list` reads 25 table-data entries. |
| Older dumps | `/data/backups/dream-trader/dreamtrader-2026-09-{15..29}.dump`, `neon-final-2026-07-25.sql.gz` | 77 MB total | No longer rotated. |
| Market data | `/data/financial/` | "tens of GB" (not measured) | Month-partitioned OHLCV Parquet, ~12.9k symbol directories, hundreds of thousands of small files. It can be rebuilt from Alpaca with `cmd/backfill-bars`, at the cost of time and API budget. |
| Releases | `/srv/dream-trader/releases/` | 3.6 GB | 18 builds. `current` → `768eb64`, `previous` → `bb6a5e9`. |
| Research | `/srv/dream-trader/research/` | 51 MB | `backtest` binary, `costs.yaml`, three ablation configs. |
| pystats | `/srv/dream-trader/pystats/` | 23 MB | Source and `.venv`. |
| Caches | `/srv/dream-trader/.cache`, `.local` | 3.5 GB | uv and Go caches, regenerable. |
| Legacy dirs | `/srv/dream-trader/bin`, `/opt/dream-trader/{bin,pystats}` | ~0 | Left over from before `releases/` existed. |
| Secret | `secrets/dream-trader-runner-env.age` | | Still decrypted to `/run/agenix/dream-trader` (root, 0400) on activation because the module is imported. |
| User | `dream-trader` system user/group | | Owns everything above except the backups. |

External resources this flake doesn't manage are all still live: the Alpaca
paper account and API keys, the Discord webhook, the `dream-trader-*` ntfy.sh
topics and the DeepSeek key. The database has no `paper_positions` rows, but
check the Alpaca paper dashboard for open orders before revoking anything.

## Migration to a new host

1. **Database.** If anything has written to `dreamtrader` since 2026-09-28
   (for example the desktop Wails app over Tailscale), take a fresh dump.
   Otherwise, copy the final dump and verify its checksum:

   ```bash
   scp root@main-node:/data/backups/dream-trader/{final-dreamtrader-2026-09-28.dump,SHA256SUMS} .
   sha256sum -c SHA256SUMS --ignore-missing
   ```

   On the new host, create the `dreamtrader` database and the same four roles
   first (the `ensureDatabases`/`ensureUsers` block and `pg_hba` lines in
   `main-node.nix`). Then restore and re-apply grants:

   ```bash
   sudo -u postgres pg_restore -d dreamtrader final-dreamtrader-2026-09-28.dump
   # then deploy/pg_roles.sql from the dream-trader repo
   ```

   Because the role names are unchanged, the dump's ownership and ACLs restore
   as they are. Compare `count(*)` on the main tables against main-node before
   switching anything over.

2. **Market data.** Pull `/data/financial` from the new host, over Tailscale:

   ```bash
   rsync -a --info=progress2 root@main-node:/data/financial/ /data/financial/
   ```

   The tree has hundreds of thousands of small files on a spinning disk, so
   expect this to take a while. If the new host needs only recent history,
   backfilling from Alpaca instead is also an option.

3. **Research and code.** Copy `/srv/dream-trader/research/`. Don't copy the
   releases or pystats. Rebuild both from the dream-trader repo with
   `scripts/deploy.sh --migrate` (see [deploy-dream-trader.md](README.md)),
   and recreate the pystats venv on the new host. Skip `.cache`.

4. **Secret.** Add the new host's key to `dream-trader-runner-env.age` in
   `secrets/secrets.nix` and rekey (`agenix -r`), or move the plaintext into
   the new host's secret store. Update `DATABASE_URL` if the database host
   changes.

5. **Nix.** The `dream-trader/` modules port as they are. Also bring:
   - the database/role declarations and the two `pg_hba` lines from `main-node.nix`
   - `uv` in `environment.systemPackages`
   - the `/data` layout the modules assume

   The memory budget in `dream-trader/default.nix` was sized for main-node's
   7.8 GiB shared with other services, so re-derive it for the new box. Keep
   `ENGINE_MAX_BAR_MEMORY_MB` in step with the worker's `MemoryMax`.

6. Run the acceptance checks in [deploy-dream-trader.md](README.md)
   on the new host, then point the desktop Wails app's DSN at it.

## Cleanup on main-node

Do this once the migration is verified, or once you decide to abandon the
project. Keep an off-host copy of the final dump either way. Change the config
first, then delete the data.

1. **Config.** Make all of these changes in one commit:
   - `main-node.nix`: remove `imports = [ ./dream-trader ];` and the eight
     `enable = false` lines, then delete `dream-trader/`. This also removes the
     `dream-trader` user and `programs.nix-ld`, which nothing else in this repo
     uses.
   - `main-node.nix`: remove the three `/opt/dream-trader*` tmpfiles rules,
     and `uv` from `environment.systemPackages` with its comment.
   - `main-node.nix`: remove `"dreamtrader"` from `ensureDatabases`, remove the
     four dream-trader `ensureUsers` entries with their comment, and remove the
     two `host dreamtrader …` `pg_hba` lines with their comment. The `ensure*`
     options never drop anything, so the database and roles are dropped by hand
     in step 3. **Changing `pg_hba` changes the PostgreSQL unit, so this
     deploy restarts the shared PostgreSQL** and CinemaFred will blip briefly.
     That's why it wasn't done during deprecation.
   - `secrets/secrets.nix`: remove the `dream-trader-runner-env.age` entry and
     delete the file. Keep the plaintext somewhere safe if it's still needed.
   - Mark [deploy-dream-trader.md](README.md) as historical.

2. **Deploy**, then verify postgresql, cinemafred and portfolio are active and
   `systemctl --failed` is empty.

3. **Data.** This is irreversible. Run it on main-node:

   ```bash
   sudo -u postgres dropdb dreamtrader
   sudo -u postgres psql -c 'DROP ROLE dt_runner' -c 'DROP ROLE dt_worker' \
                         -c 'DROP ROLE dt_dashboard' -c 'DROP ROLE dreamtrader'
   rm -rf /srv/dream-trader /opt/dream-trader /run/dream-trader-secrets
   rm -rf /data/financial                 # slow: many small files on the WD
   rm -rf /data/backups/dream-trader      # only after the off-host dump copy is verified
   ```

   If a `DROP ROLE` fails because the role still owns objects or holds grants
   in another database, run `DROP OWNED BY <role>` in that database first.
   The `dream-trader` UID stays reserved in `/var/lib/nixos/uid-map`, which is
   harmless.

4. **External.** If the project isn't moving, revoke the Alpaca paper API keys,
   delete the Discord webhook and revoke the DeepSeek key.

## Re-enabling on main-node

Delete the eight `enable = false` lines in `main-node.nix` and switch. The
secrets and password units re-run and the runtime starts from
`releases/current`. The nightly backup will then prune `dreamtrader-*.dump`
files older than 14 days, but it won't touch the `final-` dump.
