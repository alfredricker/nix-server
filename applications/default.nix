# Every application the cluster can host. Each one is a module with an
# `applications.<name>.enable` switch, and every server imports all of them, so a
# host runs exactly the applications its file in hosts/ turns on.
#
# Moving an application to another node:
#   1. Move its `applications.<name>` block from one hosts/<node>.nix to the other.
#   2. In secrets/secrets.nix, switch its secrets to the new node's host key and
#      run `agenix -r` from secrets/.
#   3. Copy its state (the paths its README lists) and deploy both nodes.
#
# Shared pieces that aren't applications themselves:
#   postgres.nix   one PostgreSQL 16 per host; apps add their databases and pg_hba lines
#   tunnels.nix    `cluster.tunnels.<name>`: a Cloudflare Tunnel with its agenix secret
{
  imports = [
    ./postgres.nix
    ./tunnels.nix

    ./cinemafred
    ./dream-trader
    ./harness
    ./jellyfin
    ./portfolio
  ];
}
