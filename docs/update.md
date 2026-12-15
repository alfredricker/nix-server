# Day-to-Day Operations

Assumes you're on a machine with Tailscale running and authenticated, so all node
hostnames resolve via MagicDNS.

---

## SSH into a node

```bash
ssh fred@media-node
ssh fred@harness-node
```

---

## Deploy a config change

```bash
nixos-rebuild switch --flake .#media-node   --target-host fred@media-node   --use-remote-sudo
nixos-rebuild switch --flake .#harness-node --target-host fred@harness-node --use-remote-sudo
```

The node activates the new config immediately; reboot only if `nixos-rebuild` says the
kernel changed. Check everything builds first with `nix flake check`.

### From macOS

Build on the node itself, since a Mac can't build Linux systems:

```bash
nix run nixpkgs#nixos-rebuild -- switch --flake .#<node> \
  --target-host fred@<node> --build-host fred@<node> --use-remote-sudo
```

---

## Update NixOS packages (bump flake inputs)

```bash
nix flake update          # updates flake.lock to latest nixpkgs + all inputs
nix flake check
git add flake.lock && git commit -m "flake update $(date +%Y-%m-%d)"
```

Then redeploy each node as above.

---

## Rsync media to media-node

Files land in `/data/` on media-node. Jellyfin picks them up automatically.

```bash
rsync -av ~/Music/  fred@media-node:/data/music/
rsync -av ~/Movies/ fred@media-node:/data/movies/
rsync -av ~/TV/     fred@media-node:/data/tv/
```

`-av` copies new and changed files only. It does **not** delete files on the remote
if you delete them locally. Add `-n` for a dry run.

---

## Check service status

```bash
ssh fred@media-node   systemctl status jellyfin cinemafred portfolio
ssh fred@media-node   systemctl status 'cloudflared-tunnel-*'
ssh fred@harness-node systemctl status 'podman-harness-*'
ssh fred@harness-node journalctl -u podman-harness-app -f
```
