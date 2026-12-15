#!/usr/bin/env bash
# Build the Harness app and watchdog images from the harness repo, load them into
# Podman on the node, and restart the containers that use them.
#
#   applications/harness/deploy.sh [ssh-target]
#
#   ssh-target   default fred@harness-node (any host you can ssh to with sudo)
#   HARNESS_REPO default ~/Projects/rotomodo/harness
#   CONTAINER    default docker (podman works too)
#
# Elasticsearch is not touched: its image is pinned in default.nix and only changes
# on a nixos-rebuild.
set -euo pipefail

target="${1:-fred@harness-node}"
repo="${HARNESS_REPO:-$HOME/Projects/rotomodo/harness}"
cli="${CONTAINER:-docker}"
images=(rotomodo/harness-app:latest rotomodo/harness-watchdog:latest)

cd "$repo"
echo "==> Building images in $repo"
"$cli" build -f build/prod/Dockerfile          -t "${images[0]}" .
"$cli" build -f build/prod/Dockerfile.watchdog -t "${images[1]}" .

echo "==> Loading into podman on $target"
"$cli" save "${images[@]}" | gzip -1 | ssh "$target" 'gunzip | sudo podman load'

echo "==> Restarting containers"
ssh "$target" 'sudo systemctl restart podman-harness-app.service podman-harness-watchdog.service \
  && sudo podman image prune -f >/dev/null \
  && systemctl --no-pager --lines=0 status podman-harness-app.service podman-harness-watchdog.service'
