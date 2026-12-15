{ pkgs, ... }:

# media-node (formerly main-node): hosts the media library and the apps built on it.
# The machine itself (the 14 TB data drive, static IP) is set up here; what it runs
# is the list of applications below, each defined in applications/<name>/.

{
  # ── Applications ──────────────────────────────────────────────────────────
  applications.jellyfin.enable   = true;
  applications.cinemafred.enable = true;

  # alfred-com's music API plays tracks from these albums.
  applications.portfolio = {
    enable    = true;
    musicDirs = map (album: "/data/music/lib/electronic/as_light_fell/${album}") [
      "against_horizon_radar"
      "spotted_moth"
      "at_night"
      "will_i_see_faces"
      "discretion_cement_feathered"
      "roam_through_blue_day"
      "then_i_saw_what_we_truly_were"
    ];
  };
  # /data is nofail, so nothing else orders services after it. Wait for it when
  # it's being mounted, or the album bind mounts would miss it.
  systemd.services.portfolio.after = [ "data.mount" ];

  # Retired, with data still on this host: dream-trader (the `dreamtrader`
  # database, /data/financial, /srv/dream-trader) and docmost (its database and
  # /data/docmost). See applications/dream-trader and applications/docmost.

  # ── Storage ───────────────────────────────────────────────────────────────
  fileSystems."/data" = {
    device  = "/dev/disk/by-id/ata-WDC_WD140EDGZ-11CMYA0_T1G4XKUN-part1";
    fsType  = "ext4";
    options = [ "defaults" "nofail" "noatime" ];
  };

  systemd.tmpfiles.rules = [
    "d /data                0755 root        root        -"
  ];

  # Increase readahead for the 14TB WD spinning drive from the default 128 KB
  # to 2 MB — improves sequential streaming throughput for Jellyfin and HLS.
  services.udev.extraRules = ''
    ACTION=="add|change", SUBSYSTEM=="block", KERNEL=="sd[a-z]", \
    ENV{ID_SERIAL}=="WDC_WD140EDGZ-11CMYA0_T1G4XKUN", \
    ATTR{queue/read_ahead_kb}="2048"
  '';

  # Prevent the WD drive from spinning down — the default APM setting causes
  # ~17s stall on first access after idle, which breaks Jellyfin and HLS reads.
  systemd.services.wd-drive-no-spindown = {
    description = "Disable spindown on /data WD drive";
    wantedBy    = [ "multi-user.target" ];
    after       = [ "local-fs.target" ];
    serviceConfig = {
      Type            = "oneshot";
      RemainAfterExit = true;
      ExecStart       = "${pkgs.hdparm}/bin/hdparm -B 255 -S 0 /dev/disk/by-id/ata-WDC_WD140EDGZ-11CMYA0_T1G4XKUN";
    };
  };

  # ── Packages ──────────────────────────────────────────────────────────────
  environment.systemPackages = with pkgs; [ git ripgrep dust ];

  # ── Network ───────────────────────────────────────────────────────────────
  # The static address 10.0.0.64 is set in hardware/media-node.nix.
  networking.nameservers = [ "1.1.1.1" "1.0.0.1" ];

  # Port 22 and Tailscale UDP are opened by common.nix; applications open their own.
}
