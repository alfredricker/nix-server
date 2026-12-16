# Harness (github.com/rotomodo/harness): the production stack from the harness repo's
# build/prod/docker-compose.yml, run as Podman containers under systemd.
#
#   harness-elasticsearch   official ES image, data in /var/lib/harness/elasticsearch
#   harness-app             rotomodo/harness-app (Dioxus fullstack server), loopback :port
#   harness-watchdog        rotomodo/harness-watchdog (ES health + R2 snapshot freshness)
#
# Postgres is external (PlanetScale), so it isn't here. The app and watchdog images are
# built and loaded by ./deploy.sh in the harness repo; see README.md.
#
# Public: https://<domain> through the `harness` tunnel. Elasticsearch stays on loopback.
{ config, lib, pkgs, ... }:

let
  cfg     = config.applications.harness;
  podman  = "${config.virtualisation.podman.package}/bin/podman";
  network = "harness";
  envDir  = "/run/harness";

  # Compose's hard-locked overrides, so a value in the secret can never enable local
  # file/shell tools or fall back to unauthenticated single-user mode.
  appLocked = {
    ALLOW_FILE_SYSTEM_ACCESS = "0";
    HARNESS_REQUIRE_ACCOUNTS = "1";
    HARNESS_DEV              = "0";
    IP                       = "0.0.0.0";
    PORT                     = "8080";
    ES_URL                   = "http://harness-elasticsearch:9200";
    HARNESS_LEDGER           = "/tmp/harness/usage_ledger.json";
    HARNESS_PUBLIC_URL       = "https://${cfg.domain}";
  };

  # Mints a developer's Elasticsearch API key for their namespace; see dev-key.sh.
  devKey = pkgs.writeShellApplication {
    name          = "harness-dev-key";
    runtimeInputs = [ pkgs.curl pkgs.jq ];
    text          = builtins.readFile ./dev-key.sh;
  };

  containerUnits = map (name: "podman-harness-${name}.service") [ "elasticsearch" "app" "watchdog" ];
in
{
  options.applications.harness = {
    enable = lib.mkEnableOption "the Harness production stack";

    domain = lib.mkOption {
      type        = lib.types.str;
      example     = "harness.example.com";
      description = "Public hostname, routed to the app by the `harness` Cloudflare Tunnel.";
    };

    port = lib.mkOption {
      type        = lib.types.port;
      default     = 8080;
      description = "Loopback port the app is published on (the tunnel's target).";
    };

    devTunnelKeys = lib.mkOption {
      type        = lib.types.listOf lib.types.str;
      default     = [ ];
      description = ''
        SSH public keys that may open a tunnel to Elasticsearch as harness-tunnel, and do
        nothing else (no shell, no other forward). Developers also need an API key for their
        namespace: sudo harness-dev-key <namespace>.
      '';
    };

    appImage = lib.mkOption {
      type    = lib.types.str;
      default = "docker.io/rotomodo/harness-app:latest";
    };

    watchdogImage = lib.mkOption {
      type    = lib.types.str;
      default = "docker.io/rotomodo/harness-watchdog:latest";
    };

    elasticsearch = {
      version = lib.mkOption {
        type        = lib.types.str;
        default     = "9.6.0";
        description = "Tag of docker.elastic.co/elasticsearch/elasticsearch. Keep in step with the harness repo.";
      };
      heap = lib.mkOption {
        type        = lib.types.str;
        default     = "1g";
        description = "JVM heap (-Xms/-Xmx). Leave the rest of memoryLimit for the page cache.";
      };
      memoryLimit = lib.mkOption {
        type        = lib.types.str;
        default     = "3g";
        description = "Container memory limit. 1280m was OOM-killed under highlighting load.";
      };
    };

    # Snapshots to R2. The bucket and keys come from the harness-r2 secret. The
    # watchdog checks ES_SNAPSHOT_REPO / ES_SLM_POLICY, which default to r2 / daily-r2.
    snapshots = {
      repository = lib.mkOption { type = lib.types.str; default = "r2"; };
      policy     = lib.mkOption { type = lib.types.str; default = "daily-r2"; };
      schedule   = lib.mkOption {
        type        = lib.types.str;
        default     = "0 30 3 * * ?";
        description = "SLM cron (UTC).";
      };
      retention  = lib.mkOption {
        type        = lib.types.str;
        default     = "14d";
        description = "Snapshots older than this are deleted, keeping at least the last 3.";
      };
    };
  };

  config = lib.mkIf cfg.enable {
    virtualisation.podman.enable          = true;
    virtualisation.oci-containers.backend = "podman";

    # Elasticsearch's production minimum for mmapfs.
    boot.kernel.sysctl."vm.max_map_count" = 262144;

    # The ES image runs as uid 1000 / gid 0. On NixOS uid 1000 is fred, who therefore
    # owns the data directory on the host.
    systemd.tmpfiles.rules = [
      "d /var/lib/harness                0755 root root -"
      "d /var/lib/harness/elasticsearch  0770 1000 0    -"
    ];

    # ── Secrets ─────────────────────────────────────────────────────────────
    # harness-env: the app's env file (see README.md for its variables).
    # harness-r2: the R2 snapshot credentials, kept apart so they can never reach the
    # app; only Elasticsearch's keystore gets them.
    # harness-secrets splits them so each container only receives what it needs.
    age.secrets."harness-env" = {
      file  = ../../secrets/harness-env.age;
      path  = "/run/secrets/harness-env";
      owner = "root";
      mode  = "0400";
    };
    age.secrets."harness-r2" = {
      file  = ../../secrets/harness-r2.age;
      path  = "/run/secrets/harness-r2";
      owner = "root";
      mode  = "0400";
    };

    systemd.services.harness-secrets = {
      description = "Split the Harness env secret per container";
      before      = containerUnits ++ [ "harness-es-keystore.service" ];
      requiredBy  = containerUnits;
      serviceConfig = {
        Type            = "oneshot";
        RemainAfterExit = true;
      };
      script = ''
        set -euo pipefail
        src=/run/secrets/harness-env
        set -a
        . "$src"
        set +a
        : "''${DATABASE_URL:?harness-env must set DATABASE_URL}"
        : "''${ELASTIC_PASSWORD:?harness-env must set ELASTIC_PASSWORD}"

        # Defaults from the compose file; the secret may override them.
        export DATABASE_MAX_CONNECTIONS="''${DATABASE_MAX_CONNECTIONS:-10}"
        export ELASTIC_USERNAME="''${ELASTIC_USERNAME:-elastic}"

        names=$( { ${pkgs.gnugrep}/bin/grep -oE '^[A-Za-z_][A-Za-z0-9_]*=' "$src" | ${pkgs.coreutils}/bin/tr -d =
                   echo DATABASE_MAX_CONNECTIONS; echo ELASTIC_USERNAME; } | ${pkgs.coreutils}/bin/sort -u)
        # podman's --env-file takes values literally, so those files are unquoted;
        # keystore.env is sourced by harness-es-keystore, so it is shell-quoted.
        emit() { # format file regex [exclude-regex]
          : > "$2"
          for n in $names; do
            [[ $n =~ $3 ]] || continue
            [[ -n "''${4:-}" && $n =~ $4 ]] && continue
            printf "$1" "$n" "''${!n}" >> "$2"
          done
        }

        ${pkgs.coreutils}/bin/install -d -m 0700 ${envDir}
        emit '%s=%s\n' ${envDir}/app.env           '.' '^(R2_|ES_SETTING_|WATCHDOG_)|^(${lib.concatStringsSep "|" (lib.attrNames appLocked)})$'
        emit '%s=%s\n' ${envDir}/elasticsearch.env '^(ELASTIC_PASSWORD|ES_SETTING_.*)$'
        emit '%s=%s\n' ${envDir}/watchdog.env      '^(ELASTIC_USERNAME|ELASTIC_PASSWORD|ES_SNAPSHOT_.*|ES_SLM_.*|WATCHDOG_.*)$'

        # R2 (R2_ENDPOINT, R2_BUCKET, R2_ACCESS_KEY_ID, R2_SECRET_ACCESS_KEY). The
        # endpoint is a node setting, read only at startup; the rest is for the keystore.
        unset R2_ENDPOINT R2_BUCKET R2_ACCESS_KEY_ID R2_SECRET_ACCESS_KEY
        set -a
        . /run/secrets/harness-r2
        set +a
        if [ -n "''${R2_ENDPOINT:-}" ]; then
          printf 'ES_SETTING_S3_CLIENT_DEFAULT_ENDPOINT=%s\n' "$R2_ENDPOINT" >> ${envDir}/elasticsearch.env
        fi
        names="ELASTIC_PASSWORD R2_BUCKET R2_ACCESS_KEY_ID R2_SECRET_ACCESS_KEY"
        emit '%s=%q\n' ${envDir}/keystore.env      '.'
        ${pkgs.coreutils}/bin/chmod 0400 ${envDir}/*.env
      '';
    };

    # ── Network ─────────────────────────────────────────────────────────────
    # A private bridge, like compose's harness-internal: the containers reach each
    # other by name and still have outbound access (watchdog heartbeat, AI APIs).
    systemd.services.harness-network = {
      description = "Podman network for Harness";
      before      = containerUnits;
      requiredBy  = containerUnits;
      serviceConfig = {
        Type            = "oneshot";
        RemainAfterExit = true;
      };
      script = "${podman} network exists ${network} || ${podman} network create ${network}";
    };

    # ── Containers ──────────────────────────────────────────────────────────
    virtualisation.oci-containers.containers = {
      harness-elasticsearch = {
        image    = "docker.elastic.co/elasticsearch/elasticsearch:${cfg.elasticsearch.version}";
        networks = [ network ];
        # Loopback only; never expose raw HTTP :9200.
        ports    = [ "127.0.0.1:9200:9200" ];
        volumes  = [ "/var/lib/harness/elasticsearch:/usr/share/elasticsearch/data" ];
        environment = {
          "discovery.type"         = "single-node";
          ES_JAVA_OPTS             = "-Xms${cfg.elasticsearch.heap} -Xmx${cfg.elasticsearch.heap}";
          "bootstrap.memory_lock"  = "true";
          "xpack.security.enabled" = "true";
          "xpack.ml.enabled"       = "false";
        };
        environmentFiles = [ "${envDir}/elasticsearch.env" ];
        # The unit only counts as started once the healthcheck passes, so the app's
        # dependsOn waits for a usable cluster (compose's condition: service_healthy).
        podman.sdnotify = "healthy";
        extraOptions = [
          "--ulimit=memlock=-1:-1"
          "--ulimit=nofile=65536:65536"
          "--memory=${cfg.elasticsearch.memoryLimit}"
          "--health-cmd=curl -sf -u \"elastic:$ELASTIC_PASSWORD\" 'http://localhost:9200/_cluster/health?wait_for_status=yellow&timeout=5s' >/dev/null"
          "--health-interval=10s"
          "--health-timeout=10s"
          "--health-retries=5"
          "--health-start-period=60s"
        ];
      };

      harness-app = {
        image     = cfg.appImage;
        pull      = "never";  # loaded by deploy.sh
        dependsOn = [ "harness-elasticsearch" ];
        networks  = [ network ];
        ports     = [ "127.0.0.1:${toString cfg.port}:8080" ];
        user      = "65532:65532";
        environment = appLocked;
        environmentFiles = [ "${envDir}/app.env" ];
        capabilities.ALL = false;
        extraOptions = [
          "--tmpfs=/tmp:rw,noexec,nosuid,nodev,size=64m"
          "--read-only"
          "--security-opt=no-new-privileges"
          "--pids-limit=256"
          "--memory=1g"
        ];
      };

      harness-watchdog = {
        image     = cfg.watchdogImage;
        pull      = "never";  # loaded by deploy.sh
        dependsOn = [ "harness-elasticsearch" ];
        networks  = [ network ];
        user      = "65532:65532";
        # The script's own defaults cover ES_SNAPSHOT_REPO, ES_SLM_POLICY and the intervals.
        environment.ES_URL = "http://harness-elasticsearch:9200";
        environmentFiles   = [ "${envDir}/watchdog.env" ];
        capabilities.ALL = false;
        extraOptions = [
          "--tmpfs=/tmp:rw,noexec,nosuid,nodev,size=16m"
          "--read-only"
          "--security-opt=no-new-privileges"
          "--pids-limit=64"
          "--memory=64m"
        ];
      };
    };

    # ── Snapshots to R2 ─────────────────────────────────────────────────────
    # The keystore lives in the container's writable layer, and oci-containers
    # recreates the container on every start, so keystore entries added by hand
    # vanish on the next restart. This puts the R2 credentials back after each start,
    # reloads them (S3 client credentials are reloadable secure settings), and
    # registers the `r2` repository and `daily-r2` SLM policy. Those two persist in
    # the cluster state anyway; re-registering them each start keeps them as declared
    # here. Verified against R2 with ES 9.6: the endpoint is the only client setting
    # it needs (no region, no path-style access).
    systemd.services.harness-es-keystore = {
      description = "Load R2 snapshot credentials into Elasticsearch and register the snapshot policy";
      after       = [ "podman-harness-elasticsearch.service" ];
      requires    = [ "podman-harness-elasticsearch.service" ];
      partOf      = [ "podman-harness-elasticsearch.service" ];
      wantedBy    = [ "podman-harness-elasticsearch.service" ];
      serviceConfig = {
        Type            = "oneshot";
        RemainAfterExit = true;
      };
      script = ''
        set -euo pipefail
        set -a
        . ${envDir}/keystore.env
        set +a
        if [ -z "''${R2_ACCESS_KEY_ID:-}" ] || [ -z "''${R2_SECRET_ACCESS_KEY:-}" ] || [ -z "''${R2_BUCKET:-}" ]; then
          echo "harness-r2 lacks R2_ACCESS_KEY_ID, R2_SECRET_ACCESS_KEY or R2_BUCKET; snapshots to R2 are not configured"
          exit 0
        fi
        printf '%s' "$R2_ACCESS_KEY_ID" | \
          ${podman} exec -i harness-elasticsearch bin/elasticsearch-keystore add -f -x s3.client.default.access_key
        printf '%s' "$R2_SECRET_ACCESS_KEY" | \
          ${podman} exec -i harness-elasticsearch bin/elasticsearch-keystore add -f -x s3.client.default.secret_key

        es() { # method path [json]; prints Elasticsearch's error if it refuses
          local out
          out=$(${pkgs.curl}/bin/curl -sS --fail-with-body -u "elastic:$ELASTIC_PASSWORD" -X "$1" \
            "http://127.0.0.1:9200$2" -H 'content-type: application/json' ''${3:+-d "$3"}) \
            || { echo "$1 $2 failed: $out" >&2; return 1; }
        }
        es POST /_nodes/reload_secure_settings
        # verify=true: fails here, visibly, if the bucket or keys are wrong.
        es PUT '/_snapshot/${cfg.snapshots.repository}?verify=true' \
          "{\"type\":\"s3\",\"settings\":{\"bucket\":\"$R2_BUCKET\",\"base_path\":\"elasticsearch\"}}"
        # Global state too, so a restore brings back the security index (API keys).
        es PUT '/_slm/policy/${cfg.snapshots.policy}' '${builtins.toJSON {
          schedule   = cfg.snapshots.schedule;
          name       = "<daily-{now/d}>";
          repository = cfg.snapshots.repository;
          config.include_global_state = true;
          retention  = { expire_after = cfg.snapshots.retention; min_count = 3; max_count = 30; };
        }}'
        echo "R2 credentials loaded; repository ${cfg.snapshots.repository} -> $R2_BUCKET/elasticsearch, policy ${cfg.snapshots.policy}"
      '';
    };

    # ── Developer access to Elasticsearch ───────────────────────────────────
    # ssh -N -L 9201:127.0.0.1:9200 harness-tunnel@harness-node (build/dev's prod-tunnel
    # service). The key options and the Match block both pin it to that one forward, so a
    # developer's key never gets a shell here, and ES still wants their own API key.
    users.groups.harness-tunnel = { };
    users.users.harness-tunnel = {
      isSystemUser = true;
      group        = "harness-tunnel";
      openssh.authorizedKeys.keys =
        map (k: ''restrict,port-forwarding,permitopen="127.0.0.1:9200" ${k}'') cfg.devTunnelKeys;
    };
    services.openssh.extraConfig = ''
      Match User harness-tunnel
        AllowTcpForwarding local
        PermitOpen 127.0.0.1:9200
        AllowAgentForwarding no
        AllowStreamLocalForwarding no
        X11Forwarding no
        PermitTTY no
        ForceCommand ${pkgs.coreutils}/bin/false
    '';
    environment.systemPackages = [ devKey ];

    # ── Tunnel ──────────────────────────────────────────────────────────────
    cluster.tunnels.harness.ingress.${cfg.domain} = "http://127.0.0.1:${toString cfg.port}";
  };
}
