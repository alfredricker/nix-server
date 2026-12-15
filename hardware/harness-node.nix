# Hardware configuration for harness-node, formerly freds-node (Intel NUC8i3BEH)
{ config, lib, pkgs, modulesPath, ... }:
{
  imports = [ (modulesPath + "/installer/scan/not-detected.nix") ];

  # ── Boot ──────────────────────────────────────────────────────────────────
  boot.loader.systemd-boot.enable      = true;
  boot.loader.efi.canTouchEfiVariables = true;

  # NVMe + SATA kernel modules
  boot.initrd.availableKernelModules = [
    "nvme" "xhci_pci" "ahci" "usb_storage" "sd_mod" "rtsx_pci_sdmmc"
  ];
  boot.kernelModules = [ "kvm-intel" ];

  # ── Network ───────────────────────────────────────────────────────────────
  # Wired: Intel I219V GbE. The interface name (eno1 / enp0s31f6 / etc.)
  # is assigned by the kernel — verify with `ip link` from the installer.
  networking.interfaces.eno1.useDHCP = lib.mkDefault true;

  # Wireless is unused: as a kiosk this box ran NetworkManager; as a server it is
  # wired only, with dhcpcd on eno1.

  # ── Firmware ──────────────────────────────────────────────────────────────
  # Includes iwlwifi firmware for the AC 9560 and any Intel ME blobs.
  hardware.enableRedistributableFirmware = true;

  # ── Platform ──────────────────────────────────────────────────────────────
  nixpkgs.hostPlatform = lib.mkDefault "x86_64-linux";
}
