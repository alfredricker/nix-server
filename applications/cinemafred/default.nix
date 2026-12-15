# CinemaFred: the Next.js app (standalone build in /srv/cinemafred, port 3000),
# its PostgreSQL database, and the private media it serves through Nginx.
#
#   cinemafred.com → tunnel `cinemafred-app` → Nginx :8081 (auth_request on /media/)
#                                             → Next.js :3000
#
# Deploying the app itself: see README.md. edge-worker/ is the old geographic
# CDN router from the media-node era; it was never deployed.
{ config, lib, pkgs, ... }:

let
  cfg     = config.applications.cinemafred;
  dataDir = cfg.dataDir;
in
{
  options.applications.cinemafred = {
    enable = lib.mkEnableOption "CinemaFred";

    dataDir = lib.mkOption {
      type        = lib.types.str;
      default     = "/data/cinemafred";
      description = "HLS, images and subtitles. Served by Nginx, written by the app and the desktop uploader.";
    };
  };

  config = lib.mkIf cfg.enable {
    # ── Users and directories ───────────────────────────────────────────────
    users.users.cinemafred = {
      isSystemUser = true;
      group        = "cinemafred";
      home         = "/srv/cinemafred";
    };
    users.groups.cinemafred = {};

    # The desktop uploader connects over SSH as fred and writes posters/HLS into
    # directories owned by the cinemafred service account.
    users.users.fred.extraGroups = [ "nginx" "cinemafred" ];

    systemd.tmpfiles.rules = [
      "d ${dataDir}            0775 nginx       nginx       -"
      "d ${dataDir}/images     0775 cinemafred  cinemafred  -"
      "d ${dataDir}/subtitles  0775 cinemafred  cinemafred  -"
      "d /run/cinemafred      0750 cinemafred  cinemafred  -"
      "d /srv/cinemafred      0750 cinemafred  cinemafred  -"
    ];

    # nodejs + openssl are needed at deploy time for `npx prisma generate` /
    # `prisma migrate deploy` against the cinemafred database.
    environment.systemPackages = with pkgs; [ nodejs openssl ];

    # ── PostgreSQL ──────────────────────────────────────────────────────────
    services.postgresql = {
      enable          = true;
      ensureDatabases = [ "cinemafred" ];
      ensureUsers     = [{ name = "cinemafred"; ensureDBOwnership = true; }];
    };
    cluster.postgres.hba = ''
      local   cinemafred  cinemafred                    peer
      host    cinemafred  cinemafred  127.0.0.1/32      scram-sha-256
      host    cinemafred  cinemafred  100.64.0.0/10     scram-sha-256
    '';

    # The role password comes from agenix and is applied each boot, so it never
    # lands in the world-readable Nix store. postgres must be able to read it.
    age.secrets."postgres-cinemafred-password" = {
      file  = ../../secrets/postgres-cinemafred-password.age;
      path  = "/run/secrets/postgres-cinemafred-password";
      owner = "postgres";
      group = "cinemafred";
      mode  = "0640";
    };

    systemd.services.cinemafred-db-password = {
      description = "Apply cinemafred PostgreSQL role password";
      after       = [ "postgresql.service" "postgresql-setup.service" ];
      requires    = [ "postgresql.service" ];
      wantedBy    = [ "multi-user.target" ];
      serviceConfig = {
        Type            = "oneshot";
        RemainAfterExit = true;
        User            = "postgres";
      };
      script = ''
        ${config.services.postgresql.package}/bin/psql \
          -c "ALTER ROLE cinemafred WITH PASSWORD '$(cat /run/secrets/postgres-cinemafred-password)'"
      '';
    };

    # ── App ─────────────────────────────────────────────────────────────────
    systemd.services.cinemafred = {
      description = "CinemaFred web app";
      wantedBy    = [ "multi-user.target" ];
      after       = [ "network.target" "postgresql.service" ];
      requires    = [ "postgresql.service" ];
      environment = {
        NODE_ENV                    = "production";
        PORT                        = "3000";
        PRISMA_QUERY_ENGINE_LIBRARY = "/srv/cinemafred/node_modules/.prisma/client/libquery_engine-debian-openssl-3.0.x.so.node";
      };
      serviceConfig = {
        Type             = "simple";
        User             = "cinemafred";
        Group            = "cinemafred";
        WorkingDirectory = "/srv/cinemafred";
        StateDirectory   = "cinemafred";
        StateDirectoryMode = "0700";
        ExecStart        = pkgs.writeShellScript "cinemafred-start" ''
          export DATABASE_URL="postgresql://cinemafred:$(cat /run/secrets/postgres-cinemafred-password)@127.0.0.1/cinemafred"
          # Persistent secret outside the Nix store. First rollout intentionally
          # invalidates legacy tokens signed with the old fallback secret.
          # umask 077 applies only inside the subshell. Posters and subtitles the
          # app writes must stay readable by Nginx.
          (
            umask 077
            if [ ! -s /var/lib/cinemafred/jwt-secret ]; then
              ${pkgs.openssl}/bin/openssl rand -hex 32 > /var/lib/cinemafred/jwt-secret
            fi
          )
          umask 022
          export JWT_SECRET="$(cat /var/lib/cinemafred/jwt-secret)"
          export LD_LIBRARY_PATH="${pkgs.openssl.out}/lib"
          exec ${pkgs.nodejs}/bin/node server.js
        '';
        Restart          = "on-failure";
        RestartSec       = "5s";
      };
    };

    # ── Nginx ───────────────────────────────────────────────────────────────
    # Raw storage is only reachable by local app handlers (posters/SRT conversion).
    # The public app tunnel goes through the authenticated front end on :8081.
    # Neither port is in allowedTCPPorts: loopback and Tailscale only.
    services.nginx = {
      enable = true;
      virtualHosts."cinemafred-origin" = {
        listen = [{ addr = "127.0.0.1"; port = 8080; ssl = false; }];
        root = dataDir;
        locations."/".extraConfig = ''
          disable_symlinks on;
          autoindex off;
          add_header Cache-Control "private, no-store" always;
        '';
      };
      virtualHosts."cinemafred-app" = {
        listen = [{ addr = "127.0.0.1"; port = 8081; ssl = false; }];
        serverName = "cinemafred.com www.cinemafred.com";
        locations."= /_playback_auth".extraConfig = ''
          internal;
          proxy_pass http://127.0.0.1:3000/api/auth/playback;
          proxy_pass_request_body off;
          proxy_set_header Content-Length "";
          proxy_set_header Cookie $http_cookie;
          proxy_set_header Host $host;
          proxy_cache off;
        '';
        locations."^~ /media/".extraConfig = ''
          auth_request /_playback_auth;
          alias ${dataDir}/;
          disable_symlinks on;
          autoindex off;
          limit_except GET HEAD { deny all; }
          expires off;
          add_header Cache-Control "private, no-store" always;
          add_header X-Content-Type-Options nosniff always;
          types {
            application/vnd.apple.mpegurl m3u8;
            video/mp2t ts;
            video/mp4 mp4 m4s;
            text/vtt vtt;
            text/plain srt;
          }
        '';
        locations."/" = {
          proxyPass = "http://127.0.0.1:3000";
          proxyWebsockets = true;
          extraConfig = ''
            proxy_set_header Host $host;
            proxy_set_header X-Forwarded-Proto https;
            proxy_cache off;
          '';
        };
      };
    };

    # ── Cloudflare Tunnels ──────────────────────────────────────────────────
    cluster.tunnels."cinemafred-app".ingress = {
      "cinemafred.com"     = "http://127.0.0.1:8081";
      "www.cinemafred.com" = "http://127.0.0.1:8081";
    };
    # The legacy public media origin, disabled: it answers 404 for everything.
    # main-node.rickermedia.com is a Cloudflare DNS name, not this host's name.
    cluster.tunnels."cinemafred-origin".ingress."main-node.rickermedia.com" = "http_status:404";
  };
}
