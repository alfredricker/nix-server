# Harness staging: the team's shared Elasticsearch and Postgres for branch work. Developers
# run their branch's app and CLI on their own machine (build/staging in the harness repo,
# HARNESS_ENV=staging) against these, over the tailnet. Nothing here touches production's
# containers, data, network or secrets.
#
#   harness-staging-elasticsearch   127.0.0.1:<esPort>, served on the tailnet at the same port
#   harness-staging-postgres        127.0.0.1:<pgPort>, likewise
#
# Both bind loopback only; `tailscale serve` forwards their ports on the tailnet, so they
# are reachable from tailnet devices (and people harness-node is shared with) and nowhere
# else. Their passwords are generated on the node the first time; `sudo harness-staging env`
# prints the block a developer pastes into build/staging/env/.env.
{ config, lib, pkgs, ... }:

let
  cfg       = config.applications.harness.staging;
  podman    = "${config.virtualisation.podman.package}/bin/podman";
  tailscale = "${pkgs.tailscale}/bin/tailscale";
  stateDir  = "/var/lib/harness-staging";
  secretDir = "${stateDir}/secrets";
  units     = map (n: "podman-harness-staging-${n}.service") [ "elasticsearch" "postgres" ];

  stagingCli = pkgs.writeShellApplication {
    name          = "harness-staging";
    runtimeInputs = [ pkgs.curl pkgs.jq pkgs.tailscale pkgs.coreutils ];
    text = ''
      ES_PORT=${toString cfg.esPort}
      PG_PORT=${toString cfg.pgPort}
      SECRETS=${secretDir}
    '' + builtins.readFile ./staging.sh;
  };
in
{
  options.applications.harness.staging = {
    enable = lib.mkEnableOption "the shared Harness staging Elasticsearch and Postgres";

    esPort = lib.mkOption {
      type        = lib.types.port;
      default     = 9210;
      description = "Port of staging Elasticsearch, on loopback and on the tailnet.";
    };

    pgPort = lib.mkOption {
      type        = lib.types.port;
      default     = 5434;
      description = "Port of staging Postgres, on loopback and on the tailnet.";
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
        description = "JVM heap. Staging holds a few developers' agents, not production's load.";
      };
      memoryLimit = lib.mkOption {
        type    = lib.types.str;
        default = "1536m";
      };
    };
  };

  config = lib.mkIf (config.applications.harness.enable && cfg.enable) {
    systemd.tmpfiles.rules = [
      "d ${stateDir}                0755 root root -"
      "d ${stateDir}/elasticsearch  0770 1000 0    -"
      # The postgres image's entrypoint chowns this to its own user (999) on first start.
      "d ${stateDir}/postgres       0700 root root -"
    ];

    # One random password each, made once and kept with the data they protect: ES and
    # Postgres only take them on first initialization, so they must outlive a redeploy.
    systemd.services.harness-staging-secrets = {
      description = "Generate the Harness staging passwords (once)";
      before      = units;
      requiredBy  = units;
      serviceConfig = {
        Type            = "oneshot";
        RemainAfterExit = true;
      };
      script = ''
        set -euo pipefail
        umask 077
        ${pkgs.coreutils}/bin/install -d -m 0700 ${secretDir}
        pw() { ${pkgs.openssl}/bin/openssl rand -hex 24; }
        [ -s ${secretDir}/elasticsearch.env ] || printf 'ELASTIC_PASSWORD=%s\n' "$(pw)" > ${secretDir}/elasticsearch.env
        [ -s ${secretDir}/postgres.env ]      || printf 'POSTGRES_PASSWORD=%s\n' "$(pw)" > ${secretDir}/postgres.env
        ${pkgs.coreutils}/bin/chmod 0400 ${secretDir}/*.env
      '';
    };

    # Their own network, so staging can't reach production's containers by name.
    systemd.services.harness-staging-network = {
      description = "Podman network for Harness staging";
      before      = units;
      requiredBy  = units;
      serviceConfig = {
        Type            = "oneshot";
        RemainAfterExit = true;
      };
      script = "${podman} network exists harness-staging || ${podman} network create harness-staging";
    };

    virtualisation.oci-containers.containers = {
      harness-staging-elasticsearch = {
        image    = "docker.elastic.co/elasticsearch/elasticsearch:${config.applications.harness.elasticsearch.version}";
        networks = [ "harness-staging" ];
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
        networks = [ "harness-staging" ];
        ports    = [ "127.0.0.1:${toString cfg.pgPort}:5432" ];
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
    };

    # The tailnet side: tailscaled forwards each port to the loopback one. Serve config
    # lives in tailscaled's state, so stopping this unit (or disabling staging) turns the
    # forwards off again.
    systemd.services.harness-staging-serve = {
      description = "Serve Harness staging Elasticsearch and Postgres on the tailnet";
      after       = [ "tailscaled.service" "tailscale-login.service" ] ++ units;
      wants       = [ "tailscaled.service" ];
      wantedBy    = [ "multi-user.target" ];
      serviceConfig = {
        Type            = "oneshot";
        RemainAfterExit = true;
      };
      script = ''
        ${tailscale} serve --bg --yes --tcp ${toString cfg.esPort} tcp://127.0.0.1:${toString cfg.esPort}
        ${tailscale} serve --bg --yes --tcp ${toString cfg.pgPort} tcp://127.0.0.1:${toString cfg.pgPort}
      '';
      preStop = ''
        ${tailscale} serve --tcp ${toString cfg.esPort} off || true
        ${tailscale} serve --tcp ${toString cfg.pgPort} off || true
      '';
    };

    environment.systemPackages = [ stagingCli ];
  };
}
