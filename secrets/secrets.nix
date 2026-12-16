# agenix rules: which keys can decrypt each secret. Run agenix from this directory.
#
# Secrets are grouped by application. When an application moves to another node,
# change the host in its group and re-encrypt: `agenix -r`.
let
  # Host keys: ssh-keyscan -t ed25519 <host>, third field only.
  # A reinstall (nixos-anywhere) generates a new host key; update it here and run `agenix -r`.
  media-node   = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJ0rRSmoyEn8ed8LKuN+ZSXlcDm1ND+KeCPDnLlNFsPD";
  # The former freds-node. Same machine and key, as long as it isn't reinstalled.
  harness-node = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEF08su0Yh9/eJyc+aVlEqGSipVIK20xAbxfxH4P00KO";
  # Kiosk (no secrets).
  nuc3-node    = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIN05lofs5Q0X+JobbGG6UMdyEy7pBo5ECcxfTTaoaOFc";

  # Your personal key — lets you edit and re-encrypt secrets from your machine.
  fred = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIME9Bmh6fg68kew2hciqg+gKIqhw0/vBB76i7UQlkAIE";
  # macbook
  fred-macbook = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJarM8wfoqEHWlhumkh6a5LrVgm2LjMSyEfhgTrWKw8h";

  on = host: [ fred host ];
in
{
  # jellyfin
  "cloudflare-tunnel-jellyfin.age".publicKeys          = on media-node;

  # cinemafred
  "cloudflare-tunnel-cinemafred-origin.age".publicKeys = on media-node;
  "cloudflare-tunnel-cinemafred-app.age".publicKeys    = on media-node;
  "postgres-cinemafred-password.age".publicKeys        = on media-node;

  # portfolio
  "cloudflare-tunnel-portfolio.age".publicKeys         = on media-node;

  # harness (see applications/harness/README.md for both)
  "harness-env.age".publicKeys                         = on harness-node;
  "harness-r2.age".publicKeys                          = on harness-node;
  "cloudflare-tunnel-harness.age".publicKeys           = on harness-node;

  # dream-trader (retired)
  "dream-trader-runner-env.age".publicKeys             = on media-node;

  # docmost (retired; cloudflare-tunnel-docmost.age was deleted)
  "postgres-docmost-password.age".publicKeys           = on media-node;
  "docmost-env.age".publicKeys                         = on media-node;
}
