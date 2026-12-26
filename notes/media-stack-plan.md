# Media stack plan — serenity (TorrServe + qBittorrent + DLNA)

Status: PLAN, awaiting explicit go. Ad-hoc containers (torrserve/qbittorrent/files) and manual minidlnad are removed 2026-12-26. Data preserved: `/Storage/qbittorrent/{config,downloads}`, `/Storage/torrserve/ts`, `/Storage/minidlna`, binary at `/Storage/torrserve/bin/TorrServer-gst-linux-amd64` (MatriX.153 gst build).

## Aspect structure

`den.aspects.server.torrserver` already exists (`modules/aspects/server/torrserver/torrserver.nix`, native flake nixosModule) but is NOT imported into serenity. Plan:

1. Extend `torrserver.nix` aspect (or add sibling `den.aspects.server.media`) with:
   - `den.aspects.torrserver` imported into `modules/hosts/serenity/serenity.nix`.
   - qbittorrent (oci-container, linuxserver image).
   - minidlna (native `services.minidlna`).
   - firewall rules.

## Services & suggested settings

### TorrServe (native nixosModule)
- `services.torrserver.enable = true; maxCacheSize = "1GB"; enableDLNA = true; torrentsDir = "/Storage/Torrents";`
- Verify the nixosModule wraps the **gst** binary (MatriX gst build needed for Lampa HLS). If the flake module ships the non-gst build → switch to gst binary (local fetchurl + systemd service, binary preserved in `/Storage/torrserve/bin/`) or fallback: oci-container from committed image `torrserve-gst:1` (proven working today).
- Runtime settings (live, via /gst/settings + settings.json): `TorrentDisconnectTimeout=3600` (default 30s = torrent vanishes from Lampa), `CacheSize 512M-1G`, `ConnectionsLimit 100-150`, `PreloadCache 75-100`, gst: `Subtitles=false` (pipeline crashed with subs), all `Transcode*=false`, `HDRToSDR=false` (no hdrtonemap in gst 1.22; HEVC goes remux-only HLS fMP4 — confirmed working, master.m3u8 200).
- DLNA built-in (port 9080 + SSDP 1900) can replace minidlna if the module exposes it properly; minidlna below is the alternative serving the finished downloads.

### qBittorrent (oci-container, linuxserver/qbittorrent)
- Ports: WebUI **8085** (8080/8081/8082 busy on serenity), torrenting 6881 tcp+udp.
- `-e PUID=976 -e PGID=968 -e TZ=Europe/Moscow -e WEBUI_PORT=8085 -e TORRENTING_PORT=6881`
- volumes: `/Storage/qbittorrent/config:/config`, `/Storage/qbittorrent/downloads:/downloads` (18 GB already there).
- Set a persistent WebUI password, put into spectacle sops secrets (never in chat).

### DLNA (native minidlna)
- `services.minidlna.enable = true; friendlyName = "Serenity DLNA"; mediaDirs = [ "/Storage/qbittorrent/downloads" ];`
- Confirmed working on TV today.

### Firewall
- `networking.firewall.allowedTCPPorts = [ 8090 8085 8200 6881 ]; allowedUDPPorts = [ 6881 1900 ];` (enp2s0-scoped if policy allows).

## Risks
- gst module needs `gst-launch-1.0` + `gst-discoverer-1.0` in PATH of the service (plugins base/good/bad/ugly/libav + base-apps) — on NixOS set `GST_PLUGIN_SYSTEM_PATH_1_0`.
- Port 8082 busy (pylon) → qB on 8085.
- Lampa+HLS on TV is unproven end-to-end; DLNA is the guaranteed path.
- If PUID changes → `chown -R` step for `/Storage/qbittorrent`.

## Verification checklist
`/echo` → MatriX.153 · WebUI 8085 with persistent password · torrents 100% · TV sees DLNA server · Lampa plays via HLS.

## Deploy
Standard spectacle flow: pre-deploy checks → nix checks → VM smoke gate → deploy with explicit user go-ahead only.
