# Dream Trader's Postgres: role passwords and nightly backups.
#
# The database (`dreamtrader`), its four roles and their pg_hba rules are
# declared here; the host's PostgreSQL itself is applications/postgres.nix.
#
# Moved off Neon 2026-07-25: the Neon project hit its compute-time quota and
# took the whole system down. Every process that talks to this database already
# ran on main-node, so hosting it locally is a loopback connection instead of a
# cross-continent round trip, with no quota ceiling.
#
# Role topology (grants live in the dream-trader repo, deploy/pg_roles.sql):
#   dreamtrader   owner + migrator (cmd/migrate, and the desktop Wails app over
#                 Tailscale — ent's Schema.Create needs DDL rights)
#   dt_runner     order intents, paper positions, signal events, heartbeats
#   dt_worker     research/eval writes + the job queue
#   dt_dashboard  job enqueue, sign-offs, control flags; also the watchdog
{ config, lib, pkgs, ... }:

{
  config = lib.mkIf config.applications.dream-trader.enable {
    services.postgresql = {
      enable          = true;
      ensureDatabases = [ "dreamtrader" ];
      # The owner has to be named for the database — ensureDBOwnership only grants
      # ownership of the same-named DB. The other three are deliberately
      # dt_-prefixed: roles are cluster-wide, and "runner"/"dashboard" are too
      # generic to squat on a Postgres shared with other applications.
      #
      # Passwords are NOT set here (they'd land in the world-readable Nix store) —
      # dream-trader-db-passwords below ALTERs them in from an agenix secret at
      # boot. Grants come from the dream-trader repo's deploy/pg_roles.sql,
      # applied after each migration.
      ensureUsers = [
        { name = "dreamtrader"; ensureDBOwnership = true; }
        { name = "dt_runner"; }
        { name = "dt_worker"; }
        { name = "dt_dashboard"; }
      ];
    };

    # The runner/worker/watchdog units are local to this host and connect over
    # loopback; the 100.64.0.0/10 line is what lets the desktop Wails app reach the
    # database over Tailscale. Scoped to the one database, and `all` there means
    # only the four dt roles above (plus postgres, which already matches the peer
    # line first). No `local`/peer entry: the service user is `dream-trader`
    # (hyphen), which can never peer-match a `dreamtrader` role, and admin access
    # goes through `sudo -u postgres`.
    cluster.postgres.hba = ''
      host    dreamtrader all         127.0.0.1/32      scram-sha-256
      host    dreamtrader all         100.64.0.0/10     scram-sha-256
    '';

    # One secret for all four role passwords rather than four files: a single
    # service applies them, and they must be rotated together anyway.
    #
    # ⚠ These passwords are duplicated inside the DSNs in dream-trader-{runner,
    # worker,watchdog}-env.age. Change one, change the other, or the service
    # fails to authenticate on next start.
    # Set role passwords from the secret each boot — same pattern as
    # cinemafred-db-password in applications/cinemafred.
    systemd.services.dream-trader-db-passwords = {
      description = "Apply dream-trader PostgreSQL role passwords";
      after       = [ "postgresql.service" "postgresql-setup.service" "dream-trader-secrets.service" ];
      requires    = [ "postgresql.service" "dream-trader-secrets.service" ];
      wantedBy    = [ "multi-user.target" ];
      serviceConfig = {
        Type            = "oneshot";
        RemainAfterExit = true;
        User            = "postgres";
      };
      script = ''
        set -eu
        . /run/dream-trader-secrets/database.env
        psql() { ${config.services.postgresql.package}/bin/psql -v ON_ERROR_STOP=1 "$@"; }
        psql -c "ALTER ROLE dreamtrader  WITH PASSWORD '$DT_OWNER_PW'"
        psql -c "ALTER ROLE dt_runner    WITH PASSWORD '$DT_RUNNER_PW'"
        psql -c "ALTER ROLE dt_worker    WITH PASSWORD '$DT_WORKER_PW'"
        psql -c "ALTER ROLE dt_dashboard WITH PASSWORD '$DT_DASHBOARD_PW'"
      '';
    };

    # Nightly backup. Neon gave us managed backups and PITR for free; local
    # Postgres gives neither, so this is the only thing standing between a bad
    # migration and losing every backtest run. Dumps land on /data (the 14TB WD),
    # a different physical disk from the Postgres data directory on the NVMe.
    systemd.tmpfiles.rules = [
      "d /data/backups                0755 root      root      -"
      "d /data/backups/dream-trader   0700 postgres  postgres  -"
    ];

    systemd.services.dream-trader-db-backup = {
      description = "Nightly pg_dump of the dreamtrader database";
      after       = [ "postgresql.service" ];
      requires    = [ "postgresql.service" ];
      serviceConfig = {
        Type = "oneshot";
        User = "postgres";
      };
      script = ''
        set -euo pipefail
        dir=/data/backups/dream-trader
        out="$dir/dreamtrader-$(${pkgs.coreutils}/bin/date +%F).dump"
        # -Fc (custom format) so pg_restore can do selective/parallel restores;
        # it is already compressed, so no separate gzip step.
        ${config.services.postgresql.package}/bin/pg_dump -Fc dreamtrader -f "$out.tmp"
        # Rename only on success — a truncated dump must never look like a good one.
        ${pkgs.coreutils}/bin/mv "$out.tmp" "$out"
        ${pkgs.findutils}/bin/find "$dir" -name 'dreamtrader-*.dump' -mtime +14 -delete
        ${pkgs.findutils}/bin/find "$dir" -name '*.dump.tmp' -mtime +1 -delete
      '';
    };

    systemd.timers.dream-trader-db-backup = {
      description = "Nightly dreamtrader database backup";
      wantedBy    = [ "timers.target" ];
      timerConfig = {
        OnCalendar = "*-*-* 03:15:00";
        # Catch up after downtime rather than silently skipping a night.
        Persistent     = true;
        RandomizedDelaySec = "5m";
      };
    };
  };
}
