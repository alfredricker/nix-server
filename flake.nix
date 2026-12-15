{
  description = "Home server cluster: NixOS nodes hosting self-built applications";

  inputs.nixpkgs.url        = "github:NixOS/nixpkgs/nixos-unstable";
  inputs.nixos-hardware.url = "github:NixOS/nixos-hardware";
  inputs.disko.url          = "github:nix-community/disko";
  inputs.disko.inputs.nixpkgs.follows = "nixpkgs";
  inputs.agenix.url         = "github:ryantm/agenix";
  inputs.agenix.inputs.nixpkgs.follows = "nixpkgs";
  # Portfolio site (applications/portfolio). The repo is private, so fetch it over
  # SSH with your key; github: goes through the unauthenticated API.
  inputs.alfred-com.url     = "git+ssh://git@github.com/alfredricker/alfred-com";
  inputs.alfred-com.inputs.nixpkgs.follows = "nixpkgs";

  outputs = { self, nixpkgs, nixos-hardware, disko, agenix, alfred-com }:
    let
      lib = nixpkgs.lib;

      # ── Cluster topology ──────────────────────────────────────────────────
      #
      # servers: hosts/<name>.nix chooses which applications/ the node runs.
      #   media-node    Jellyfin, CinemaFred, portfolio music API (10.0.0.64)
      #   harness-node  Harness: Elasticsearch + app containers (was freds-node)
      #
      # kiosks: TV boxes running kiosk.nix (Plasma Bigscreen) and no applications.
      servers = {
        "media-node"   = { system = "x86_64-linux"; hardware = "nuc8"; };
        "harness-node" = { system = "x86_64-linux"; hardware = "nuc8"; };
      };

      kiosks = {
        "nuc3-node"  = { system = "x86_64-linux"; hardware = "nuc8"; };
        "hero1-node" = { system = "x86_64-linux"; hardware = "herobox"; };
      };

      # ── Hardware profiles ─────────────────────────────────────────────────
      hardwareProfiles = {
        # Intel NUC8 (i3/i7 BEH): Iris Plus 655, Gen 9.5 GT3e. nixos-hardware
        # defaults to Gen12+ runtimes; override for correct VAAPI paths.
        nuc8 = [
          nixos-hardware.nixosModules.intel-nuc-8i7beh
          {
            hardware.intelgpu.computeRuntime = "legacy";
            hardware.intelgpu.mediaRuntime   = "vpl-gpu-rt";
          }
        ];
        # Intel HeroBox (Jasper Lake): UHD Graphics 600, Gen 11 LP. Not a NUC8
        # family device; common-gpu-intel defines hardware.intelgpu.
        herobox = [
          nixos-hardware.nixosModules.common-gpu-intel
          { hardware.intelgpu.computeRuntime = "legacy"; }
        ];
      };

      # ── Node builder ──────────────────────────────────────────────────────
      mkNode = roleModules: hostname: node:
        lib.nixosSystem {
          system      = node.system;
          specialArgs = { inherit hostname; };
          modules = hardwareProfiles.${node.hardware} ++ [
            disko.nixosModules.disko
            ./disko.nix
            ./hardware/${hostname}.nix
            { networking.hostName = hostname; }
            agenix.nixosModules.default
            ./common.nix
          ] ++ roleModules;
        };

      mkServer = hostname: node: mkNode [
        ./applications
        ./hosts/${hostname}.nix
        { applications.portfolio.package = alfred-com.packages.${node.system}.default; }
      ] hostname node;

      mkKiosk = mkNode [ ./kiosk.nix ];

    in {
      nixosConfigurations =
        lib.mapAttrs mkServer servers //
        lib.mapAttrs mkKiosk kiosks;

      # `nix flake check` builds every server and runs the VM tests. Run it before
      # deploying. Kiosks are evaluated but not built.
      checks.x86_64-linux =
        lib.mapAttrs (name: _: self.nixosConfigurations.${name}.config.system.build.toplevel) servers // {
          portfolio = nixpkgs.legacyPackages.x86_64-linux.testers.runNixOSTest
            (import ./applications/portfolio/test.nix { portfolioPackage = alfred-com.packages.x86_64-linux.default; });
        };
    };
}
