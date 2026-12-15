{ config, pkgs, lib, ... }:

# TV kiosk: KDE Plasma Bigscreen (Wayland via SDDM) with app launchers for Jellyfin,
# CinemaFred, YouTube and Twitch, driven by a Flirc-programmed remote.
#
# Every machine under `kiosks` in flake.nix gets this instead of applications. To
# turn a NUC into a TV box, add it there and follow docs/deploy-kiosk.md.

let
  jellyfinTVApp = pkgs.symlinkJoin {
    name  = "jellyfin-tv-launcher";
    paths = [
      (pkgs.makeDesktopItem {
        name        = "jellyfin-tv";
        desktopName = "Jellyfin";
        exec        = "${pkgs.chromium}/bin/chromium --app=http://localhost:3001 --start-fullscreen --disable-infobars --noerrdialogs --disable-session-crashed-bubble --ozone-platform=wayland";
        icon        = "jellyfin-tv";
        categories  = [ "AudioVideo" "Video" ];
      })
      (pkgs.runCommand "jellyfin-tv-icon" {} ''
        mkdir -p $out/share/icons/hicolor/scalable/apps
        cp ${./assets/jellyfin-tv.svg} $out/share/icons/hicolor/scalable/apps/jellyfin-tv.svg
      '')
    ];
  };

  cinemaFredApp = pkgs.symlinkJoin {
    name  = "cinemafred-launcher";
    paths = [
      (pkgs.makeDesktopItem {
        name        = "cinemafred";
        desktopName = "CinemaFred";
        exec        = "${pkgs.chromium}/bin/chromium --app=https://cinemafred.com/tv --disable-infobars --noerrdialogs --disable-session-crashed-bubble --ozone-platform=wayland";
        icon        = "cinemafred";
        categories  = [ "AudioVideo" "Video" ];
      })
      (pkgs.runCommand "cinemafred-icon" {} ''
        mkdir -p $out/share/icons/hicolor/scalable/apps
        cp ${./assets/cinemafred.svg} $out/share/icons/hicolor/scalable/apps/cinemafred.svg
      '')
    ];
  };

  # Brave in app-mode with a SmartTV user-agent so YouTube serves the Leanback
  # d-pad UI rather than detecting a desktop browser and redirecting.
  # Brave Shields handles ad blocking with no extension management required.
  #
  # --user-data-dir is load-bearing, not hygiene: Chromium is single-instance
  # per profile, so if another Brave app (Twitch) is already running, a second
  # `brave --app=...` just hands the URL to the live process ("Opening in
  # existing browser session") and DISCARDS every other flag — including
  # --user-agent. YouTube then sees a desktop Brave and serves the normal site.
  # A private profile per app keeps each launch its own process, with its own
  # user-agent and its own logins.
  youtubeTVLauncher = pkgs.writeShellApplication {
    name         = "youtube-tv";
    runtimeInputs = [ pkgs.brave ];
    text = ''
      exec brave \
        --user-data-dir="$HOME/.local/share/brave-youtube-tv" \
        --app=https://www.youtube.com/tv \
        --start-fullscreen \
        --disable-infobars \
        --noerrdialogs \
        --disable-session-crashed-bubble \
        --ozone-platform=wayland \
        --user-agent="Mozilla/5.0 (SMART-TV; Linux; Tizen 6.0) AppleWebKit/538.1 (KHTML, like Gecko) Version/6.0 TV Safari/538.1"
    '';
  };

  youtubeTVApp =
    let
      icon = pkgs.runCommand "youtube-tv-icon" {} ''
        mkdir -p $out/share/icons/hicolor/scalable/apps
        cp ${./assets/youtube-tv.svg} $out/share/icons/hicolor/scalable/apps/youtube-tv.svg
      '';
    in
    pkgs.symlinkJoin {
      name  = "youtube-tv-app";
      paths = [
        icon
        (pkgs.makeDesktopItem {
          name        = "youtube-tv";
          desktopName = "YouTube";
          exec        = "${youtubeTVLauncher}/bin/youtube-tv";
          icon        = "youtube-tv";
          categories  = [ "AudioVideo" "Video" ];
        })
      ];
    };

  # Twitch has no leanback/TV web endpoint (its TV apps are native), so this is
  # the regular desktop site in app mode. --enable-spatial-navigation turns on
  # Blink's SpatialNavigationController, which makes the arrow keys move focus
  # to the nearest link/button in that direction instead of scrolling — the
  # closest thing to d-pad navigation without a TV-specific site. Enter
  # activates, F fullscreens the player.
  twitchTVLauncher = pkgs.writeShellApplication {
    name          = "twitch-tv";
    runtimeInputs = [ pkgs.brave ];
    text = ''
      exec brave \
        --user-data-dir="$HOME/.local/share/brave-twitch-tv" \
        --app=https://www.twitch.tv/ \
        --start-fullscreen \
        --enable-spatial-navigation \
        --disable-infobars \
        --noerrdialogs \
        --disable-session-crashed-bubble \
        --ozone-platform=wayland
    '';
  };

  twitchTVApp =
    let
      icon = pkgs.runCommand "twitch-tv-icon" {} ''
        mkdir -p $out/share/icons/hicolor/scalable/apps
        cp ${./assets/twitch-tv.svg} $out/share/icons/hicolor/scalable/apps/twitch-tv.svg
      '';
    in
    pkgs.symlinkJoin {
      name  = "twitch-tv-app";
      paths = [
        icon
        (pkgs.makeDesktopItem {
          name        = "twitch-tv";
          desktopName = "Twitch";
          exec        = "${twitchTVLauncher}/bin/twitch-tv";
          icon        = "twitch-tv";
          categories  = [ "AudioVideo" "Video" ];
        })
      ];
    };

  # KWin script: close all normal windows when Show Desktop fires (Home key).
  # Without this, pressing Home hides apps but leaves them running; clicking
  # the app in the Bigscreen launcher then opens a second window instead of
  # focusing the existing one.
  closeOnShowDesktop =
    let
      metadata = builtins.toJSON {
        # KWin 6 refuses to load a script whose metadata lacks this top-level
        # key — it logs "KPackageStructure ... does not match requested format
        # \"KWin/Script\"" and silently skips the plugin.
        KPackageStructure = "KWin/Script";
        KPlugin = {
          Description      = "Close apps when Show Desktop is triggered";
          Id               = "close-on-show-desktop";
          Name             = "Close on Show Desktop";
          Version          = "1.0";
          EnabledByDefault = true;
        };
      };
      mainJs = ''
        workspace.showingDesktopChanged.connect(function(showing) {
            if (!showing) return;
            workspace.windowList().forEach(function(w) {
                if (!w.desktopWindow && !w.dock && !w.toolbar && !w.splash) {
                    w.closeWindow();
                }
            });
        });
      '';
    in
      pkgs.runCommand "kwin-script-close-on-show-desktop" {} ''
        dir=$out/share/kwin/scripts/close-on-show-desktop
        mkdir -p "$dir/contents/code"
        cp ${pkgs.writeText "metadata.json" metadata} "$dir/metadata.json"
        cp ${pkgs.writeText "main.js" mainJs} "$dir/contents/code/main.js"
      '';
in
{
  # ── Remote control ────────────────────────────────────────────────────────
  # flirc package is unfree-licensed.
  nixpkgs.config.allowUnfree = true;

  # Flirc USB IR dongle — used to program the universal remote for TV control.
  hardware.flirc.enable = true;

  # Prevent USB autosuspend from resetting the dongle into a bad state,
  # which otherwise looks like the remote randomly losing its programming.
  services.udev.extraRules = ''
    ACTION=="add", SUBSYSTEM=="usb", ATTR{idVendor}=="20a0", TEST=="power/control", ATTR{power/control}="on"
  '';

  # ── Jellyfin TV client ────────────────────────────────────────────────────
  #
  # Runs locally on each desktop node so login sessions are per-node and
  # accounts added on one node don't appear on others.
  # Connects to media-node's Jellyfin server over Tailscale.
  users.users.jellyfin-tv = {
    isSystemUser = true;
    group        = "jellyfin-tv";
    home         = "/srv/jellyfin-tv";
  };
  users.groups.jellyfin-tv = {};

  systemd.tmpfiles.rules = [
    "d /srv/jellyfin-tv 0750 jellyfin-tv jellyfin-tv -"
  ];

  systemd.services.jellyfin-tv = {
    description = "Jellyfin TV web client";
    wantedBy    = [ "multi-user.target" ];
    after       = [ "network.target" "tailscale-login.service" ];
    environment = {
      NODE_ENV            = "production";
      PORT                = "3001";
      JELLYFIN_URL        = "http://media-node:8096";
      PUBLIC_JELLYFIN_URL = "http://media-node:8096";
      DATA_DIR            = "/srv/jellyfin-tv";
    };
    serviceConfig = {
      Type             = "simple";
      User             = "jellyfin-tv";
      Group            = "jellyfin-tv";
      WorkingDirectory = "/srv/jellyfin-tv";
      ExecStart        = "${pkgs.nodejs}/bin/node dist/server.js";
      Restart          = "on-failure";
      RestartSec       = "5s";
    };
  };

  # ── WiFi ──────────────────────────────────────────────────────────────────
  # NetworkManager owns addressing; iwd is only the wifi backend. plasma-nm
  # then provides the network UI inside plasma-settings, which is d-pad
  # navigable and hooks the virtual keyboard properly — so there is no custom
  # TUI to maintain.
  #
  # networking.wireless.iwd.enable is NOT set here: the networkmanager module
  # turns it on itself when wifi.backend = "iwd".
  #
  # iwd must not do its own network configuration in this mode. The module
  # does not manage that setting, so the previous
  # General.EnableNetworkConfiguration = true would leave iwd running DHCP
  # against the same interface NM is configuring. Leaving it unset (iwd's
  # default of false) hands addressing and DNS entirely to NM.
  #
  # Saved PSKs live in /var/lib/iwd and are untouched by this change — the
  # iwd backend keeps using them, so known networks survive the migration.
  services.resolved.enable = true;

  networking.networkmanager = {
    enable = true;
    wifi.backend = "iwd";
  };

  # ── Session ───────────────────────────────────────────────────────────────
  services.desktopManager.plasma6.enable = true;

  services.displayManager.sddm = {
    enable = true;
    wayland.enable = true;
    # Explicit autologin block — don't rely on NixOS deriving Session from
    # defaultSession, which can silently produce an empty or wrong value.
    settings.Autologin = {
      User    = "media";
      Session = "plasma-bigscreen-wayland";
      Relogin = true;
    };
  };
  services.displayManager = {
    defaultSession = "plasma-bigscreen-wayland";
    autoLogin = { enable = true; user = "media"; };
  };

  # Make SDDM aware of the bigscreen Wayland session file.
  services.displayManager.sessionPackages = [ pkgs.kdePackages.plasma-bigscreen ];

  users.users.media = {
    isNormalUser = true;
    description  = "Kiosk media user";
    # networkmanager group: lets the kiosk user add/modify connections from
    # plasma-nm without a polkit password prompt (there is no password to type
    # on a TV). Replaces the old iwd D-Bus policy override.
    extraGroups  = [ "video" "input" "audio" "netdev" "networkmanager" ];
    hashedPassword = "";
    openssh.authorizedKeys.keys = config.users.users.fred.openssh.authorizedKeys.keys;
  };

  # ── Font scaling ──────────────────────────────────────────────────────────
  # 144 DPI = 1.5× standard — readable from couch distance at 1080p.
  environment.etc."xdg/kcmfonts".text = ''
    [General]
    forceFontDPI=144
  '';

  environment.etc."xdg/kscreenlockerrc".text = ''
    [Daemon]
    Autolock=false
    LockOnResume=false
  '';

  # ── Kiosk: disable irrelevant KDE subsystems ──────────────────────────────
  environment.etc."xdg/kwalletrc".text = ''
    [Wallet]
    Enabled=false
    First Use=false
  '';

  environment.etc."xdg/baloofilerc".text = ''
    [Basic Settings]
    Indexing-Enabled=false
  '';

  # Suppress autostart entries that are irrelevant or noisy on a kiosk.
  environment.etc."xdg/autostart/org.kde.discover.notifier.desktop".text = ''
    [Desktop Entry]
    Hidden=true
  '';
  environment.etc."xdg/autostart/geoclue-demo-agent.desktop".text = ''
    [Desktop Entry]
    Hidden=true
  '';
  environment.etc."xdg/autostart/org.kde.kwalletmanager.desktop".text = ''
    [Desktop Entry]
    Hidden=true
  '';
  environment.etc."xdg/autostart/org.kde.ark.desktop".text = ''
    [Desktop Entry]
    Hidden=true
  '';
  environment.etc."xdg/autostart/org.kde.klipper.desktop".text = ''
    [Desktop Entry]
    Hidden=true
  '';
  environment.etc."xdg/autostart/org.kde.ksecretd.desktop".text = ''
    [Desktop Entry]
    Hidden=true
  '';

  # No [Wayland] InputMethod: the remote has a physical keyboard, so the
  # on-screen keyboard is gone (see mediaDropInputMethod below).
  environment.etc."xdg/kwinrc".text = ''
    [Plugins]
    close-on-show-desktopEnabled=true
  '';

  # Powerdevil: blank screen after 10 min, never suspend, never lock.
  # Written to user config because powerdevil ignores /etc/xdg for profiles.
  # Activation scripts run as root, so any directory they `mkdir -p` ends up
  # root-owned unless explicitly chowned — which locks the media user out of
  # its own ~/.config and ~/.local trees. Each script below chowns every
  # parent dir it touches, not just the file it writes.
  system.activationScripts.mediaPowerProfile = ''
    if [ -d /home/media ]; then
      mkdir -p /home/media/.config
      chown media:users /home/media/.config
      cfg=/home/media/.config/powermanagementprofilesrc
      cat > "$cfg" <<'POWEOF'
[AC][DPMSControl]
idleTime=600

[AC][LockBeforeSleep]
lockEnabled=false

[AC][SuspendSession]
idleTime=600000
suspendType=0
POWEOF
      chown media:users "$cfg"
    fi
  '';

  # Hide unwanted apps from the Bigscreen launcher.
  # Keep list: CinemaFred, Feishin, Jellyfin, YouTube TV,
  #            Mobile Settings (org.kde.mobile.plasmasettings), WiFi launcher.
  #
  # Two mechanisms in tandem:
  #   1. NoDisplay=true in ~/.local/share/applications/<id>.desktop
  #      → KApplicationTrader filter checks service->noDisplay(); confirmed
  #        present in compiled org.kde.bigscreen.homescreen.so.
  #   2. ~/.config/applications-blacklistrc with the blacklist key
  #      → ApplicationListModel::queryApplications() reads this directly;
  #        written to $XDG_CONFIG_HOME so it's found before any system path
  #        or plasma-bigscreen-envmanager-written files in ~/.config/plasma-bigscreen/.
  #
  # App IDs verified against nix store at plasma-desktop 6.6.4,
  # plasma-bigscreen 6.6.90, kdeconnect-kde 26.04.0, systemsettings 6.6.4,
  # dolphin/ark/gwenview/kate/khelpcenter/kinfocenter/okular/spectacle/konsole
  # 26.04.0, discover/plasma-systemmonitor 6.6.4, kmenuedit 6.6.4,
  # drkonqi 6.6.4, kwalletmanager 26.04.0, chromium-unwrapped.
  system.activationScripts.mediaHideApps = let
    hideList = [
      "brave-browser"
      "chromium-browser"
      "kdesystemsettings"
      "nixos-manual"
      "org.kde.ark"
      "org.kde.discover"
      "org.kde.dolphin"
      "org.kde.drkonqi.coredump.gui"
      "org.kde.gwenview"
      "org.kde.kate"
      "org.kde.kdeconnect.app"
      "org.kde.kdeconnect.nonplasma"
      "org.kde.kdeconnect.sms"
      "org.kde.khelpcenter"
      "org.kde.kinfocenter"
      "org.kde.kmenuedit"
      "org.kde.konsole"
      "org.kde.kwalletmanager"
      "org.kde.kwrite"
      "org.kde.okular"
      "org.kde.plasma.bigscreen.uvcviewer"
      "org.kde.plasma.emojier"
      "org.kde.plasma-systemmonitor"
      "org.kde.spectacle"
      "plasma-bigscreen-swap-session"
      "systemsettings"
    ];
    blacklistValue = lib.concatStringsSep "," hideList;
  in ''
    apps_dir=/home/media/.local/share/applications
    cfg_dir=/home/media/.config
    if [ -d /home/media ]; then
      # Chown every parent dir we create — `mkdir -p` would otherwise leave
      # .local and .local/share root-owned.
      for d in /home/media/.config /home/media/.local /home/media/.local/share "$apps_dir"; do
        mkdir -p "$d"
        chown media:users "$d"
      done

      # 1. NoDisplay=true XDG overrides — hit service->noDisplay() in KSycoca
      for app in ${lib.escapeShellArgs hideList}; do
        printf '[Desktop Entry]\nType=Application\nNoDisplay=true\n' \
          > "$apps_dir/$app.desktop"
      done

      # 2. User-level blacklist — read directly by ApplicationListModel
      printf '[Applications]\nblacklist=%s\n' '${blacklistValue}' \
        > "$cfg_dir/applications-blacklistrc"

      chown -R media:users "$apps_dir"
      chown media:users "$cfg_dir/applications-blacklistrc"
    fi
  '';

  # The on-screen keyboard is disabled now that the remote has a physical
  # keyboard. /etc/xdg/kwinrc is shadowed by ~/.config/kwinrc once Plasma has
  # written it, so dropping the system-level setting is not enough on nodes
  # that were already deployed — strip the line from the user file too.
  system.activationScripts.mediaDropInputMethod = ''
    cfg=/home/media/.config/kwinrc
    if [ -f "$cfg" ]; then
      ${pkgs.gnused}/bin/sed -i '/^InputMethod=/d' "$cfg"
    fi
  '';

  # kglobalaccel ignores /etc/xdg/kglobalshortcutsrc once the user's
  # ~/.config/kglobalshortcutsrc exists.  Write the Home→Show Desktop
  # binding directly so it survives across rebuilds.
  system.activationScripts.mediaKdeShortcuts = ''
    if [ -d /home/media ]; then
      mkdir -p /home/media/.config
      chown media:users /home/media/.config
      cfg=/home/media/.config/kglobalshortcutsrc
      if ! grep -q "^Show Desktop=Home" "$cfg" 2>/dev/null; then
        printf '\n[kwin]\nShow Desktop=Home\t,Meta+D,Show Desktop\n' >> "$cfg"
      fi
      chown media:users "$cfg"
    fi
  '';

  # ── Browser policies (kill kiosk-unfriendly popups) ───────────────────────
  # Chromium reads /etc/chromium/policies/managed/*.json; Brave reads
  # /etc/brave/policies/managed/*.json. These suppress save-password,
  # autofill, translate, sign-in, default-browser, and sync prompts that
  # otherwise pop over CinemaFred/Jellyfin (chromium --app) and YouTube TV
  # (brave --app).
  programs.chromium = {
    enable = true;
    extraOpts = {
      PasswordManagerEnabled       = false;
      AutofillAddressEnabled       = false;
      AutofillCreditCardEnabled    = false;
      TranslateEnabled             = false;
      DefaultBrowserSettingEnabled = false;
      BrowserSignin                = 0;
      SyncDisabled                 = true;
      MetricsReportingEnabled      = false;
      SearchSuggestEnabled         = false;
      PromotionalTabsEnabled       = false;
      BrowserAddPersonEnabled      = false;
      BackgroundModeEnabled        = false;
      BookmarkBarEnabled           = false;
    };
  };

  environment.etc."brave/policies/managed/kiosk.json".text = builtins.toJSON {
    PasswordManagerEnabled       = false;
    AutofillAddressEnabled       = false;
    AutofillCreditCardEnabled    = false;
    TranslateEnabled             = false;
    DefaultBrowserSettingEnabled = false;
    BrowserSignin                = 0;
    SyncDisabled                 = true;
    MetricsReportingEnabled      = false;
    SearchSuggestEnabled         = false;
    PromotionalTabsEnabled       = false;
    BrowserAddPersonEnabled      = false;
    BackgroundModeEnabled        = false;
    BookmarkBarEnabled           = false;
    # Brave-specific noise suppressors
    BraveRewardsDisabled         = true;
    BraveWalletDisabled          = true;
    BraveVPNDisabled             = true;
    BraveAIChatEnabled           = false;
  };

  # ── Audio ─────────────────────────────────────────────────────────────────
  security.rtkit.enable = true;
  services.pipewire = {
    enable        = true;
    alsa.enable   = true;
    pulse.enable  = true;
  };

  # ── Fonts ─────────────────────────────────────────────────────────────────
  fonts.packages = with pkgs; [ noto-fonts ];

  # ── Packages ──────────────────────────────────────────────────────────────
  environment.systemPackages = with pkgs; [
    kdePackages.plasma-bigscreen   # Plasma TV shell
    feishin                        # Jellyfin/Navidrome music client
    brave                          # YouTube TV (Brave Shields ad blocking)
    kdePackages.plasma-settings    # settings app designed for bigscreen
    chromium                       # CinemaFred /tv endpoint
    kdePackages.plasma-nm           # network UI in plasma-settings + HomeHeader indicator
    kdePackages.kdeconnect-kde      # provides org.kde.kdeconnect QML module (HomeHeader indicator)
    pipewire                        # libpipewire-0.3.so for plasmashell audio widget dlopen
    kdePackages.konsole            # kept for on-TV troubleshooting (hidden from launcher)
    playerctl                      # MPRIS play/pause
    wireplumber                    # wpctl for volume control
    jellyfinTVApp
    cinemaFredApp
    youtubeTVApp
    twitchTVApp
    closeOnShowDesktop
  ];
}
