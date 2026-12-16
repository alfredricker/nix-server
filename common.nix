# Received via flake.nix specialArgs:
#   hostname  – this node's hostname
{ config, pkgs, lib, hostname, ... }:

# Applies to every node in the cluster, servers and kiosks alike.
# What a server runs is in hosts/<node>.nix and applications/; kiosks get kiosk.nix.

{
  # ── GPU (Intel UHD / Iris Plus on every node) ──────────────────────────────
  hardware.graphics = {
    enable        = true;
    extraPackages = with pkgs; [ intel-media-driver ];
  };

  # ── Tailscale client ──────────────────────────────────────────────────────
  services.tailscale.enable = true;
  networking.firewall.trustedInterfaces = [ "tailscale0" ];

  systemd.services.tailscale-login = {
    description = "Connect Tailscale client to Tailscale control plane";
    after    = [ "tailscaled.service" "network-online.target" ];
    requires = [ "tailscaled.service" ];
    wants    = [ "network-online.target" ];
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      Type            = "oneshot";
      RemainAfterExit = true;
    };
    script = ''
      ${pkgs.tailscale}/bin/tailscale up --accept-routes --accept-dns
    '';
  };

  # ── Boot ──────────────────────────────────────────────────────────────────
  # The ESP is only 512M (disko.nix). Keep the newest 10 generations in the boot
  # menu so old kernels and initrds can't fill it up.
  boot.loader.systemd-boot.configurationLimit = 10;

  # ── Nix ───────────────────────────────────────────────────────────────────
  nix.settings.trusted-users = [ "root" "fred" ];

  # ── SSH ───────────────────────────────────────────────────────────────────
  services.openssh = {
    enable = true;
    settings.PasswordAuthentication = false;
    settings.PermitRootLogin        = "prohibit-password";
  };

  # ── Users ─────────────────────────────────────────────────────────────────
  users.users.fred = {
    isNormalUser = true;
    extraGroups  = [ "wheel" ];
    openssh.authorizedKeys.keys = [
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIME9Bmh6fg68kew2hciqg+gKIqhw0/vBB76i7UQlkAIE alfred.ricker7@gmail.com" # nix desktop
      "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJarM8wfoqEHWlhumkh6a5LrVgm2LjMSyEfhgTrWKw8h alfred.ricker7@gmail.com" # macbook
    ];
  };

  security.sudo.wheelNeedsPassword = false;

  # ── Firewall (base) ───────────────────────────────────────────────────────
  networking.firewall = {
    enable          = true;
    allowedTCPPorts = [ 22 ];
    allowedUDPPorts = [ config.services.tailscale.port ];
  };
}
