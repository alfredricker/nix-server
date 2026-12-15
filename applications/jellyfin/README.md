# Jellyfin

Jellyfin media server plus Syncthing as a send-only origin for the library. Runs on
media-node.

| | |
|---|---|
| Libraries | `/data/music`, `/data/movies`, `/data/tv` (`applications.jellyfin.libraryRoot`) |
| Tailnet | `http://media-node:8096` (Jellyfin), `http://media-node:8384` (Syncthing UI) |
| Public | `https://jellyfin.rickermedia.com` → tunnel `jellyfin` → `:8096` |
| Secrets | `cloudflare-tunnel-jellyfin.age` |
| State | `/var/lib/jellyfin` (library DB, users), `/var/lib/syncthing`, the libraries |

The NUC's iGPU handles transcoding over VAAPI (`jellyfin` is in `render`/`video`).
Turn hardware acceleration on in Dashboard → Playback.

## First-time setup

1. Create the tunnel (see `applications/tunnels.nix`):

   ```bash
   cloudflared tunnel create jellyfin
   cloudflared tunnel route dns jellyfin jellyfin.rickermedia.com
   cd secrets && agenix -e cloudflare-tunnel-jellyfin.age   # paste the credentials JSON
   ```

2. Deploy, open `http://media-node:8096`, and add the three libraries in the wizard.

## Adding media

```bash
rsync -av ~/Movies/ fred@media-node:/data/movies/
```

Or pair a Syncthing device in the UI and add it to the `media-*` folders. This host is
send-only, so it never accepts changes back.
