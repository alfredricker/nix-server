# Cloudflare Tunnels, declared by the application that owns them:
#
#   cluster.tunnels.harness.ingress."harness.example.com" = "http://127.0.0.1:8080";
#
# For each tunnel <name> this adds:
#   - the agenix secret secrets/cloudflare-tunnel-<name>.age, decrypted to
#     /run/secrets/cloudflare-tunnel-<name>.json
#   - services.cloudflared.tunnels.<name>, answering 404 for anything not in ingress
#   - the DynamicUser override below
#
# Create a tunnel (once, from your machine):
#   cloudflared tunnel create <name>
#   cloudflared tunnel route dns <name> <hostname>
#   # encrypt ~/.cloudflared/<tunnel-id>.json as secrets/cloudflare-tunnel-<name>.age
#   # (add it to secrets/secrets.nix first, then: cd secrets && agenix -e cloudflare-tunnel-<name>.age)
{ config, lib, ... }:

let
  tunnels = config.cluster.tunnels;
  credentials = name: "/run/secrets/cloudflare-tunnel-${name}.json";
in
{
  options.cluster.tunnels = lib.mkOption {
    default     = { };
    description = "Cloudflare Tunnels on this host, keyed by tunnel name.";
    type = lib.types.attrsOf (lib.types.submodule {
      options.ingress = lib.mkOption {
        # Passed through as is; the cloudflared module checks the values.
        type        = lib.types.attrsOf lib.types.anything;
        description = "services.cloudflared.tunnels.<name>.ingress for this tunnel.";
      };
    });
  };

  config = lib.mkIf (tunnels != { }) {
    age.secrets = lib.mapAttrs' (name: _: lib.nameValuePair "cloudflare-tunnel-${name}" {
      file = ../secrets + "/cloudflare-tunnel-${name}.age";
      path = credentials name;
    }) tunnels;

    services.cloudflared = {
      enable  = true;
      tunnels = lib.mapAttrs (name: tunnel: {
        credentialsFile = credentials name;
        default         = "http_status:404";
        inherit (tunnel) ingress;
      }) tunnels;
    };

    # The cloudflared module runs each tunnel with DynamicUser=true, which stops
    # LoadCredential from following agenix's symlinks. Run them as root instead.
    systemd.services = lib.mapAttrs' (name: _: lib.nameValuePair "cloudflared-tunnel-${name}" {
      serviceConfig.DynamicUser = lib.mkForce false;
    }) tunnels;
  };
}
