{ config, pkgs, ... }:

# harness-node (formerly freds-node, a TV kiosk): runs the Harness production stack.
# NUC8 with 8 GB of RAM and a 450 GB NVMe; Elasticsearch data lives on the NVMe
# under /var/lib/harness.

{
  # ── Applications ──────────────────────────────────────────────────────────
  applications.harness = {
    enable = true;
    # Placeholder: set this to the real public hostname before routing the tunnel.
    domain = "rotomodo.com";
    # Who may tunnel to Elasticsearch from build/dev (see applications/harness/README.md).
    devTunnelKeys = config.users.users.fred.openssh.authorizedKeys.keys ++ [
      # "ssh-ed25519 AAAA... name@example.com"
    ];
  };

  # ── Packages ──────────────────────────────────────────────────────────────
  environment.systemPackages = with pkgs; [ git ripgrep dust ];
}
