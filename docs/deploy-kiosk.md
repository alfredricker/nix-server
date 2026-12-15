# Deploy a kiosk (TV box)

A kiosk runs `kiosk.nix`: Plasma Bigscreen with Jellyfin, CinemaFred, YouTube and
Twitch launchers, autologin as `media`, and a Flirc-programmed remote. It hosts no
applications and needs no secrets. Jellyfin streams from media-node over Tailscale.

1. Add the machine to `kiosks` in `flake.nix`:

   ```nix
   kiosks = {
     "den-node" = { system = "x86_64-linux"; hardware = "nuc8"; };   # or "herobox"
   };
   ```

2. Create `hardware/den-node.nix` from `hardware/template-nuc8i3beh.nix`.
3. Install, deploy and join the tailnet as in [deploy-node.md](deploy-node.md),
   skipping the secrets step.
4. On the TV: pair the remote with the Flirc dongle, and sign in to Jellyfin in the
   Jellyfin TV app (accounts are per node).

The kiosk's Wi-Fi is managed by NetworkManager (iwd backend), so you can join a
network from the Bigscreen settings with the remote.
