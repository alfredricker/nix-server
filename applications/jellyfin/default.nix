# Jellyfin media server, plus Syncthing as a send-only origin for the library.
#
# Libraries live under `libraryRoot` (music, movies, tv). Add them in the web UI at
# http://<host>:8096 after first boot:
#   Movies → <libraryRoot>/movies    TV → <libraryRoot>/tv    Music → <libraryRoot>/music
#
# Public: jellyfin.rickermedia.com through the `jellyfin` tunnel. Tailnet: http://<host>:8096.
{ config, lib, ... }:

let
  cfg  = config.applications.jellyfin;
  root = cfg.libraryRoot;
in
{
  options.applications.jellyfin = {
    enable = lib.mkEnableOption "Jellyfin and the Syncthing library origin";

    libraryRoot = lib.mkOption {
      type        = lib.types.str;
      default     = "/data";
      description = "Directory holding the music, movies and tv libraries.";
    };
  };

  config = lib.mkIf cfg.enable {
    systemd.tmpfiles.rules = [
      "d ${root}/music          0770 jellyfin    jellyfin    -"
      "d ${root}/movies         0770 jellyfin    jellyfin    -"
      "d ${root}/tv             0770 jellyfin    jellyfin    -"
      "d /var/lib/syncthing   0700 syncthing   syncthing   -"
    ];

    # ── Jellyfin ────────────────────────────────────────────────────────────
    services.jellyfin = {
      enable       = true;
      openFirewall = true;  # 8096/8920
    };
    # render/video: VAAPI hardware transcoding on the iGPU.
    users.users.jellyfin.extraGroups = [ "render" "video" ];
    # fred adds media over SSH/rsync into the 0770 library folders.
    users.users.fred.extraGroups     = [ "jellyfin" ];

    cluster.tunnels.jellyfin.ingress."jellyfin.rickermedia.com" = "http://127.0.0.1:8096";

    # ── Syncthing (send-only library origin) ────────────────────────────────
    #
    # Shares music/movies/tv so other machines can pull copies. This host never
    # accepts remote changes (sendonly).
    #
    # Pair a device in the web UI at http://<host>:8384: add its device ID and
    # include it in each folder's device list.
    services.syncthing = {
      enable    = true;
      user      = "syncthing";
      dataDir   = "/var/lib/syncthing";
      configDir = "/var/lib/syncthing";
      settings.folders = {
        "media-music"  = { path = "${root}/music";  type = "sendonly"; devices = []; };
        "media-movies" = { path = "${root}/movies"; type = "sendonly"; devices = []; };
        "media-tv"     = { path = "${root}/tv";     type = "sendonly"; devices = []; };
      };
    };

    # The media dirs are 0770 jellyfin:jellyfin, so syncthing needs the group to
    # scan them and to write its .stfolder markers.
    users.users.syncthing.extraGroups = [ "jellyfin" ];

    # Upstream declares syncthing-init with only `Requisite=syncthing.service`,
    # which does not pull syncthing.service into the same start transaction. On a
    # switch that restarts both, syncthing-init can be activated while syncthing
    # is still starting; Requisite then fails instantly and takes the whole
    # activation down with it (exit 4). Requires= puts them in one transaction so
    # the existing After= ordering actually applies.
    systemd.services.syncthing-init.requires = [ "syncthing.service" ];

    # Syncthing sync protocol and local discovery.
    networking.firewall.allowedTCPPorts = [ 22000 ];
    networking.firewall.allowedUDPPorts = [ 22000 21027 ];
  };
}
