# Harness staging: a second, smaller copy of the stack for unstable work, at
# https://<staging.domain> through the same `harness` tunnel. It shares nothing with
# production but the model, search and mail keys (sharedSettings): its own containers,
# podman network, data, passwords and image (rotomodo/harness-app:staging, shipped by
# `./deploy.sh --staging` in the harness repo, from any branch).
#
#   harness-staging-elasticsearch   127.0.0.1:<esPort>   (loopback: admins only)
#   harness-staging-postgres        no port (sudo podman exec -it harness-staging-postgres psql -U harness)
#   harness-staging-app             127.0.0.1:<port>     (the tunnel's target)
#
# Sign-up is limited to signupDomains. Developers reach staging data only as signed-in users:
# the website, or a desktop app or CLI signed in to it (its /es proxy). `sudo harness-staging
# diff|pull|push` carries the team's accounts, agents and data between it and production.
{ config, lib, pkgs, ... }:

let
  parent    = config.applications.harness;
  cfg       = parent.staging;
  podman    = "${config.virtualisation.podman.package}/bin/podman";
  network   = "harness-staging";
  stateDir  = "/var/lib/harness-staging";
  secretDir = "${stateDir}/secrets";
  envDir    = "/run/harness-staging";
  units     = map (n: "podman-harness-staging-${n}.service") [ "elasticsearch" "postgres" "app" ];

  # Fixed here so nothing in a secret can loosen them; as production's, but for staging.
  appLocked = {
    ALLOW_FILE_SYSTEM_ACCESS = "0";
    HARNESS_REQUIRE_ACCOUNTS = "1";
    HARNESS_DEV              = "0";
    IP                       = "0.0.0.0";
    PORT                     = "8080";
    ES_URL                   = "http://harness-staging-elasticsearch:9200";
    HARNESS_LEDGER           = "/tmp/harness/usage_ledger.json";
    HARNESS_PUBLIC_URL       = "https://${cfg.domain}";
    HARNESS_SIGNUP_DOMAINS   = lib.concatStringsSep "," cfg.signupDomains;
  };

  stagingCli = pkgs.writeShellApplication {
    name          = "harness-staging";
    runtimeInputs = [ pkgs.curl pkgs.coreutils pkgs.gnused ];
    text = ''
      ES_PORT=${toString cfg.esPort}
      SECRETS=${secretDir}
      ENV_DIR=${envDir}
      PODMAN=${podman}
      # The sync runs from production's image: the build production is on.
      SYNC_IMAGE=${parent.appImage}
    '' + builtins.readFile ./staging.sh;
  };
in
{
  options.applications.harness.staging = {
    enable = lib.mkEnableOption "Harness staging (its own app, Elasticsearch and Postgres)";

    domain = lib.mkOption {
      type        = lib.types.str;
      default     = "staging.${parent.domain}";
      defaultText = lib.literalExpression ''"staging.''${applications.harness.domain}"'';
      description = "Public hostname, routed to the staging app by the `harness` tunnel.";
    };

    signupDomains = lib.mkOption {
      type        = lib.types.listOf lib.types.str;
      default     = [ parent.domain ];
      defaultText = lib.literalExpression "[ applications.harness.domain ]";
      description = "Only emails at these domains may make an account on staging.";
    };

    sharedSettings = lib.mkOption {
      type        = lib.types.listOf lib.types.str;
      default     = [
        "OPENROUTER_API_KEY" "LIQUID_API_KEY" "EXA_API_KEY"
        "SMTP_HOST" "SMTP_PORT" "SMTP_FROM" "SMTP_TLS" "SMTP_USERNAME" "SMTP_PASSWORD"
      ];
      description = ''
        Variables of production's harness-env secret that staging's app gets too. Only
        these: production's database, Elasticsearch and anything else never reach staging.
      '';
    };

    port   = lib.mkOption { type = lib.types.port; default = 8081; description = "Loopback port of the staging app."; };
    esPort = lib.mkOption { type = lib.types.port; default = 9210; description = "Loopback port of staging Elasticsearch."; };

    appImage = lib.mkOption {
      type    = lib.types.str;
      default = "docker.io/rotomodo/harness-app:staging";
    };

    postgresVersion = lib.mkOption {
      type        = lib.types.str;
      default     = "17";
      description = "Tag of docker.io/library/postgres. Keep in step with build/dev in the harness repo.";
    };

    elasticsearch = {
      heap = lib.mkOption {
        type        = lib.types.str;
        default     = "512m";
        description = "JVM heap. Staging holds the team's agents, not production's load.";
      };
      memoryLimit = lib.mkOption {
        type    = lib.types.str;
        default = "1536m";
      };
    };
  };

  config = lib.mkIf (parent.enable && cfg.enable) {
    systemd.tmpfiles.rules = [
      "d ${stateDir}                0755 root root -"
      "d ${stateDir}/elasticsearch  0770 1000 0    -"
      # The postgres image's user (999) must get into the mount itself to make PGDATA in it.
      "d ${stateDir}/postgres       0700 999  999  -"
    ];

    # Staging's own passwords are made once and kept with the data they protect (ES and
    # Postgres only take them when first initialized). The app's env file is rebuilt on
    # every start from them and the shared settings of production's secret.
    systemd.services.harness-staging-secrets = {
      description = "Harness staging passwords and app env";
      before      = units;
      requiredBy  = units;
      serviceConfig = {
        Type            = "oneshot";
        RemainAfterExit = true;
      };
      script = ''
        set -euo pipefail
        umask 077
        ${pkgs.coreutils}/bin/install -d -m 0700 ${secretDir} ${envDir}
        pw() { ${pkgs.openssl}/bin/openssl rand -hex 24; }
        [ -s ${secretDir}/elasticsearch.env ] || printf 'ELASTIC_PASSWORD=%s\n' "$(pw)" > ${secretDir}/elasticsearch.env
        [ -s ${secretDir}/postgres.env ]      || printf 'POSTGRES_PASSWORD=%s\n' "$(pw)" > ${secretDir}/postgres.env

        # In a subshell, so production's other values never reach this script's environment.
        shared=$(
          set -a
          . /run/secrets/harness-env
          set +a
          for n in ${lib.concatStringsSep " " cfg.sharedSettings}; do
            [ -n "''${!n:-}" ] && printf '%s=%s\n' "$n" "''${!n}"
          done
          true
        )
        . ${secretDir}/elasticsearch.env
        . ${secretDir}/postgres.env
        # podman's --env-file takes values literally, so this file is unquoted.
        {
          printf '%s\n' "$shared"
          printf 'ELASTIC_USERNAME=elastic\nELASTIC_PASSWORD=%s\n' "$ELASTIC_PASSWORD"
          printf 'DATABASE_URL=postgres://harness:%s@harness-staging-postgres:5432/harness\n' "$POSTGRES_PASSWORD"
        } > ${envDir}/app.env
        ${pkgs.coreutils}/bin/chmod 0400 ${secretDir}/*.env ${envDir}/app.env
      '';
    };

    # Its own network: staging can't reach production's containers by name.
    systemd.services.harness-staging-network = {
      description = "Podman network for Harness staging";
      before      = units;
      requiredBy  = units;
      serviceConfig = {
        Type            = "oneshot";
        RemainAfterExit = true;
      };
      script = "${podman} network exists ${network} || ${podman} network create ${network}";
    };

    virtualisation.oci-containers.containers = {
      harness-staging-elasticsearch = {
        image    = "docker.elastic.co/elasticsearch/elasticsearch:${parent.elasticsearch.version}";
        networks = [ network ];
        ports    = [ "127.0.0.1:${toString cfg.esPort}:9200" ];
        volumes  = [ "${stateDir}/elasticsearch:/usr/share/elasticsearch/data" ];
        environment = {
          "discovery.type"         = "single-node";
          ES_JAVA_OPTS             = "-Xms${cfg.elasticsearch.heap} -Xmx${cfg.elasticsearch.heap}";
          "bootstrap.memory_lock"  = "true";
          "xpack.security.enabled" = "true";
          "xpack.ml.enabled"       = "false";
        };
        environmentFiles = [ "${secretDir}/elasticsearch.env" ];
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

      harness-staging-postgres = {
        image    = "docker.io/library/postgres:${cfg.postgresVersion}";
        networks = [ network ];
        volumes  = [ "${stateDir}/postgres:/var/lib/postgresql/data" ];
        environment = {
          POSTGRES_USER = "harness";
          POSTGRES_DB   = "harness";
          PGDATA        = "/var/lib/postgresql/data/pgdata";
        };
        environmentFiles = [ "${secretDir}/postgres.env" ];
        podman.sdnotify = "healthy";
        extraOptions = [
          "--memory=512m"
          "--health-cmd=pg_isready -U harness -d harness"
          "--health-interval=5s"
          "--health-timeout=5s"
          "--health-retries=12"
          "--health-start-period=10s"
        ];
      };

      harness-staging-app = {
        image     = cfg.appImage;
        pull      = "never";  # loaded by deploy.sh --staging
        dependsOn = [ "harness-staging-elasticsearch" "harness-staging-postgres" ];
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
          "--memory=768m"
        ];
      };
    };

    cluster.tunnels.harness.ingress.${cfg.domain} = "http://127.0.0.1:${toString cfg.port}";

    environment.systemPackages = [ stagingCli ];
  };
}
