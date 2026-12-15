# nix-server-cluster

A NixOS flake for my home servers. Each server runs a set of self-built
applications. Each application is a self-contained module in `applications/`, so
it can move from one node to another by moving a single enable line.

## Nodes

| Node | Hardware | Runs |
|---|---|---|
| `media-node` (10.0.0.64, formerly main-node) | NUC8, 14 TB data drive | Jellyfin, CinemaFred, portfolio music API |
| `harness-node` (formerly freds-node) | NUC8, 8 GB, 450 GB NVMe | Harness: Elasticsearch + app containers |
| `nuc3-node`, `hero1-node` | NUC8, HeroBox | kiosk (TV box), no applications |

Every node is on the tailnet (MagicDNS name = hostname). Public traffic only arrives
through Cloudflare Tunnels; no inbound ports are opened for it.

## Layout

```
flake.nix               topology: servers, kiosks, hardware profiles
common.nix              every node: SSH, fred, Tailscale, firewall base, boot
disko.nix               NVMe layout (ESP, swap, ext4 root)
kiosk.nix               the TV box role (Plasma Bigscreen, launchers, Flirc remote)
hardware/<node>.nix     per-machine hardware config
hosts/<node>.nix        per-server config: storage, network, which applications run
applications/
  default.nix           imports every application; see the comment there
  postgres.nix          the host's shared PostgreSQL 16
  tunnels.nix           cluster.tunnels.<name>: a Cloudflare Tunnel + its secret
  <app>/                the module (default.nix), its README, deploy scripts, tests
secrets/                agenix secrets, grouped by application in secrets.nix
docs/                   cluster-wide runbooks (deploy a node, operations, Tailscale)
```

## Applications

| Application | Where | Public | Notes |
|---|---|---|---|
| [jellyfin](applications/jellyfin) | media-node | jellyfin.rickermedia.com | + Syncthing send-only origin |
| [cinemafred](applications/cinemafred) | media-node | cinemafred.com | Next.js + local Postgres + Nginx-auth'd media |
| [portfolio](applications/portfolio) | media-node | music-origin.alfredricker.com/api/music | VM test in `checks` |
| [harness](applications/harness) | harness-node | harness.rotomodo.com (placeholder) | ES 9 + app + watchdog under Podman |
| [dream-trader](applications/dream-trader) | retired | none | data still on media-node |
| [docmost](applications/docmost) | retired | none | docs only; data still on media-node |

A server runs what its `hosts/<node>.nix` enables:

```nix
applications.cinemafred.enable = true;
applications.harness = { enable = true; domain = "harness.example.com"; };
```

### Moving an application

1. Move its `applications.<name>` block to the other `hosts/<node>.nix`.
2. In `secrets/secrets.nix`, change the host of its secrets, then `cd secrets && agenix -r`.
3. Copy its state (its README says where it lives), deploy the new node, then the old one.

Tunnels move with the application, because the app module declares them. While both
nodes run the same tunnel, Cloudflare load-balances between them, so finish the
switch quickly.

### Adding an application

Create `applications/<name>/default.nix` with an `applications.<name>.enable` option and
everything inside `lib.mkIf cfg.enable`, add it to `applications/default.nix`, and
give it a README covering first-time setup, secrets and where its state lives.
Reach for `cluster.tunnels` for public routes and `services.postgresql` +
`cluster.postgres.hba` for a database.

## Common commands

```bash
nix flake check                                   # build every server + VM tests
nixos-rebuild switch --flake .#media-node --target-host fred@media-node --use-remote-sudo
applications/harness/deploy.sh                    # ship new harness images
```

More in [docs/update.md](docs/update.md) and [docs/deploy-node.md](docs/deploy-node.md).
