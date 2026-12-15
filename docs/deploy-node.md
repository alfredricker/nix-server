# Deploy a node

Applies to servers (`servers` in `flake.nix`, with a file in `hosts/`) and kiosks
(`kiosks`). Replace `<node>` with the hostname throughout.

```bash
nixos-rebuild switch --flake .#<node> --target-host fred@<node> --use-remote-sudo
```

---

### 1. Add it to the flake

```nix
# flake.nix
servers = {
  "<node>" = { system = "x86_64-linux"; hardware = "nuc8"; };
};
```

For a server, create `hosts/<node>.nix` and turn on its applications there:

```nix
{ ... }: {
  applications.<name>.enable = true;
}
```

Create `hardware/<node>.nix` from `hardware/template-nuc8i3beh.nix` and check the
wired interface name (`ip link` in the installer).

### 2. Install

Boot the machine from a NixOS minimal ISO, get its IP from the router, then:

```bash
nix run github:nix-community/nixos-anywhere -- --flake .#<node> root@<ip>
```

nixos-anywhere partitions the NVMe (`disko.nix`), installs and reboots. Remove the USB
and, if needed, set the BIOS to boot "Linux Boot Manager" first.

Before installing a node you can't reach over SSH afterwards, add a console password:

```nix
users.users.fred.hashedPassword = "...";   # mkpasswd -m sha-512
```

The install generates a new SSH host key. Secrets encrypted for the old key
won't decrypt until step 3 is done, so the services that need them fail on the
first boot.

### 3. Encrypt its secrets for the new host key

```bash
ssh-keygen -R <ip>
ssh-keyscan -t ed25519 <ip>          # third field is the key
```

Put the key in `secrets/secrets.nix`, point the node's secrets at it, then:

```bash
cd secrets && nix run github:ryantm/agenix -- -r
```

Each application's README lists its secrets and the Cloudflare Tunnels to create.

### 4. Deploy

```bash
nixos-rebuild switch --flake .#<node> --target-host fred@<ip> --use-remote-sudo
```

### 5. Join the tailnet

The `tailscale-login` unit runs `tailscale up`; approve the device once from the URL in
its log (`journalctl -u tailscale-login`), or run `sudo tailscale up --accept-routes`
and open the printed URL. After that, the node is `<node>` over MagicDNS.

---

## Renaming or repurposing a node

A rename changes `networking.hostName`, so on the next switch:

- Deploy to the old name or the IP, since MagicDNS still has the old name:
  `--target-host fred@<old-name>`.
- Tailscale picks up the new OS hostname unless the machine was renamed in the admin
  console; check there and rename it if needed.
- The SSH host key stays the same (no reinstall), so `secrets/secrets.nix` only needs
  its variable renamed.

Repurposing a kiosk as a server also removes NetworkManager. Make sure the machine
is on Ethernet (the hardware file configures DHCP on the wired interface), and prefer
`nixos-rebuild boot` followed by a reboot over `switch`, so the network handover
doesn't happen under your SSH session.
