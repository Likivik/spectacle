# Flowplan on the Tailnet — Implementation Plan

> **For Hermes:** implement task-by-task, in this jj workspace. Do not deploy without a fresh, explicit go-ahead naming poweredge.

**Goal:** Add a `server.flowplan` den aspect that runs Flowplan (AGPL, single container) on **poweredge**, reachable at `https://poweredge.oryx-galaxy.ts.net:8092`, with data, secrets and backups handled the same way Trilium is.

**Architecture:** One Podman container managed by `virtualisation.oci-containers` (the n8n precedent), bound to loopback, TLS terminated by `tailscale serve` (the Trilium/Forgejo precedent). State lives in `/var/lib/flowplan`, secrets come from sops, backups are a systemd timer writing to `/tank/backups/poweredge/flowplan`.

**Tech stack:** NixOS module (den aspect) → Podman → `ghcr.io/yannicschuller/flowplan@sha256:156e0e6d…` (beta channel) (Node + SQLite) → tailscale serve.

---

## Verified context (2026-12-08, evidence included)

- **Host:** poweredge runs Trilium on `127.0.0.1:8090` exposed as `https://…:8091`. `ssh` check shows `:8090` loopback, `:8091` on `tailscale0`, `:8099` on `0.0.0.0`; **`:8092` and `:3100` are free**.
- **Capacity:** `/` has 89 GB free at 58 % used. RAM is 7.9 GB total, 4.4 GB used, 3.5 GB available — **but the host already swaps 2.3 GB of 8 GB**, so the headroom is real yet thin. Flowplan is a single Node process (~300–600 MB RSS expected, measured only after deploy); the beta's optional LiveKit/Whisper call profiles stay disabled. Flowplan's own sizing doc says a single SQLite container carries ~20 concurrently active people on roughly one core — far beyond one user.
- **Image:** `ghcr.io/yannicschuller/flowplan` for `linux/amd64` and `linux/arm64`; tags `latest`, `beta`, and fixed versions.
- **Container contract (from upstream `compose.yaml` + `.env.example`):** listens on `3000`, data dir `/app/data` (`FLOWPLAN_DATA_DIR`), runs as uid 1000 by default with `PUID`/`PGID` overrides, **never as root**, health endpoint `GET /api/health` returning `{"status":"ok"}`.
- **Env contract:** `APP_URL` is required and must match the browser address exactly (used for cookies, passkeys, sign-in redirects). `FLOWPLAN_SETUP_TOKEN` (generate with `openssl rand -hex 24`) prevents a stranger from claiming the first account, which otherwise becomes the administrator.
- **Repo conventions:** aspects live at `modules/aspects/server/<name>/<name>.nix`, are auto-registered by `import-tree`, and are listed in a host's `includes`. Host `poweredge` already imports `quadlet-nix` but its services use `services.*` and `oci-containers`; there is no Flowplan or Nix package anywhere (nixpkgs search: zero hits).
- **Gates that apply:** `nix eval` over every host + `nix checks` in CI, and `nix run .#poweredge-smoke` locally, because this change touches `modules/` and a host file.

## What the beta actually contains (0.14.0, 233 commits since 0.13.4)

- **Chat** (#951): channels, direct messages, threads, uploads, presence and status, pins, read receipts, send-later, reminders, encrypted channel names — gated behind a feature switch that stays off until a workspace enables it.
- **Calls** (#952): call screen, WebRTC mesh transport, TURN/coturn Compose profile; admins get a recommendation when connections fail without TURN.
- **Meetings** (#953): scheduled meetings with invitations, minutes, series, polls and guest links; exposed through MCP and OpenAPI.
- **Schema churn:** version 172+ in one landing. This is the reason the digest is pinned: a half-migrated database is the one failure mode that costs real data.
- **Plan stance:** enable nothing beyond documents/databases/tasks on first deploy. Chat, calls and meetings stay switched off until the instance has run a week without a migration complaint. LiveKit and Whisper containers are never started (poweredge swaps 2.3 GB already).

## Verification performed (2026-12-08, before the plan was accepted)

The aspect was written, temporarily included on poweredge in this workspace, and evaluated for real:

- `nix eval … systemd.services` filtered for `flowplan` → **`["podman-flowplan","tailscale-serve-flowplan"]`**, proving the aspect registers and both units materialise.
- `nix eval … containers.flowplan.image` → the pinned digest string, unchanged.
- `nix eval … sops.secrets."flowplan/setup-token".key` → `flowplan/setup-token`; `sops.templates."flowplan.env".path` → `/run/secrets/rendered/flowplan.env`.
- `nix eval … systemd.tmpfiles.rules` filtered → both `/var/lib/flowplan` rules present with `1000 1000`.
- `nix build .#nixosConfigurations.poweredge.config.system.build.toplevel --dry-run` → **instantiates cleanly** (10 paths to fetch, no errors).
- Two defects were found and fixed by that run: the missing `sopsFile` (evaluation error, because `defaultSopsFile` is forced to null) and a `flowplan` system user whose uid would not match the image's 1000.
- The include line and the aspect file were then reverted, so the workspace holds only this plan. The eval-proven file is reproduced verbatim in Task 1.

## Decisions (all open questions closed)

| Question | Decision | Why |
|---|---|---|
| Which host | **poweredge** | User asked for "like Trilium"; Trilium lives there; RAM/disk verified. |
| Native derivation vs container | **Container** | No Nix packaging exists; the app is a Next.js build with a weekly release cadence, so a derivation would be a permanent maintenance tax. |
| Container mechanism | **`virtualisation.oci-containers` (Podman)** | n8n precedent on this fleet; quadlet adds moving parts for no benefit here. |
| Rootless or root | **Rootless per-service user is rejected; use the module default** | Flowplan's image handles its own uid via `PUID`/`PGID`, so the subuid/linger checklist buys nothing. Revisit only if the container must write to a root-owned path. |
| Exposure | **`tailscale serve --https=8092` → `127.0.0.1:3100`** | Matches Trilium's pattern; no firewall opening, real TLS cert, tailnet-only. |
| Image | **`beta` channel, pinned by digest** (`sha256:156e0e6dc4b6a27ef2f24f87f4e8887c23ecfc726fc1ab1649c5d5d4b19ff277`, 2026-12-08) | User chose beta. Pinning by digest makes a moving tag reproducible; `podman auto-update` is not enabled, so the digest only changes when this file changes. |
| Port on host | **3100** (container 3000) | 3000 is a common collision; 3100 verified free. |
| Secrets | **sops: `flowplan/setup-token`** rendered into a runtime env file | Never in the Nix store; the fleet rule is runtime copy, not activation. |
| Backups | **Timer: `sqlite3 .backup` + tar of `/var/lib/flowplan` → `/tank/backups/poweredge/flowplan`, 14-day retention** | No restic/kopia in this fleet; Litestream+S3 would need an S3 target we do not have. |
| Mobile app | **Out of scope for deploy, in scope for verification** | The app connects by URL; it must be tested after the service is up. |

## Files likely to change

- **Create** `modules/aspects/server/flowplan/flowplan.nix`
- **Modify** `modules/hosts/poweredge/poweredge.nix` (one line in `includes`)
- **Modify** `secrets/poweredge/secrets.yaml` via `sops --set` (encrypted blob; no plaintext ever printed)
- **Create** `.hermes/plans/2026-12-08_064500-flowplan-aspect-poweredge.md` (this file)

---

## Task 1 — Create the aspect (this exact file passed evaluation)

**Objective:** one aspect file that runs the container, renders the secret, owns the data path and publishes the tailnet route.

**File:** `modules/aspects/server/flowplan/flowplan.nix` (new)

```nix
{ den, inputs, lib, pkgs, ... }:

{
  den.aspects.server.flowplan = {
    nixos = { config, lib, pkgs, ... }: {
      virtualisation.podman.enable = lib.mkDefault true;

      # Flowplan's image runs as uid/gid 1000 by default (PUID/PGID below keep
      # it there), so the bind-mount target must be owned by 1000:1000 — a
      # named system user would get an unpredictable uid and the container
      # could not write /app/data.
      systemd.tmpfiles.rules = [
        "d /var/lib/flowplan 0750 1000 1000 - -"
        "d /var/lib/flowplan/data 0750 1000 1000 - -"
      ];

      sops.secrets."flowplan/setup-token" = {
        sopsFile = ../../../../secrets/poweredge/secrets.yaml;
        owner = "root";
        mode = "0400";
        restartUnits = [ "podman-flowplan.service" ];
      };

      sops.templates."flowplan.env" = {
        owner = "root";
        mode = "0400";
        content = ''
          APP_URL=https://poweredge.oryx-galaxy.ts.net:8092
          FLOWPLAN_SETUP_TOKEN=${config.sops.placeholder."flowplan/setup-token"}
        '';
      };

      virtualisation.oci-containers.containers.flowplan = {
        image = "ghcr.io/yannicschuller/flowplan@sha256:156e0e6dc4b6a27ef2f24f87f4e8887c23ecfc726fc1ab1649c5d5d4b19ff277";
        autoStart = true;
        environmentFiles = [ config.sops.templates."flowplan.env".path ];
        environment = {
          FLOWPLAN_DATA_DIR = "/app/data";
          FLOWPLAN_INSTALL_METHOD = "docker-compose";
          PUID = "1000";
          PGID = "1000";
        };
        volumes = [ "/var/lib/flowplan/data:/app/data:Z" ];
        ports = [ "127.0.0.1:3100:3000" ];
        extraOptions = [ "--pull=missing" ];
      };

      systemd.services."tailscale-serve-flowplan" = {
        description = "Expose Flowplan on the tailnet over HTTPS (tailscale serve)";
        after = [ "tailscaled.service" "tailscaled-autoconnect.service" "multi-user.target" ];
        wants = [ "tailscaled.service" ];
        wantedBy = [ "multi-user.target" ];
        path = with pkgs; [ tailscale coreutils config.system.path ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        script = ''
          tailscale-wait-running
          tailscale serve --bg --https=8092 http://127.0.0.1:3100
        '';
      };
    };
  };
}
```

**Two corrections that came out of the verification run — do not "simplify" them back:**
- `sopsFile` on the secret is **mandatory**: `aspects/server/sops/sops.nix` sets `sops.defaultSopsFile = lib.mkForce null`, so a secret without it fails evaluation outright.
- the data directory is owned by **1000:1000**, not by a named system user: the image runs as uid 1000, and a named user's uid is unpredictable. This is the n8n lesson.

## Task 2 — Put the setup token in sops

**Objective:** the first-account token exists only at runtime, never in the Nix store.

**Step 1** — on the host that holds the poweredge sops identity (never echo the value):

```bash
sops --set '["flowplan"]["setup-token"] "'"$(openssl rand -hex 24)"'"' secrets/poweredge/secrets.yaml
```

The YAML key is nested (`flowplan: setup-token:`), which is what the declaration `sops.secrets."flowplan/setup-token"` resolves to — the same slash convention `nextcloud/ocr-webhook-secret` already uses on this host.

**Step 2** — verify after deploy, without printing it:

```bash
sudo test -s /run/secrets/flowplan/setup-token && echo present
```

## Task 3 — Include the aspect on poweredge

**File:** `modules/hosts/poweredge/poweredge.nix`, inside `includes`, next to `den.aspects.server.trilium`:

```nix
      den.aspects.server.flowplan
```

**Verify (the "did my edit land" check):**

```bash
nix eval --json .#nixosConfigurations.poweredge.config.systemd.services \
  --apply 's: builtins.filter (n: builtins.match ".*flowplan.*" n != null) (builtins.attrNames s)'
```

Expect `["podman-flowplan","tailscale-serve-flowplan"]`. An empty list means the include line was swallowed — this is the exact check that caught the missing-aspect error during verification.

## Task 4 — Backups

**Objective:** a restorable copy of the SQLite database plus attachments, nightly.

```nix
      systemd.services.flowplan-backup = {
        description = "Snapshot Flowplan data to /tank/backups";
        serviceConfig.Type = "oneshot";
        path = with pkgs; [ sqlite coreutils gzip findutils ];
        script = ''
          set -eu
          dst=/tank/backups/poweredge/flowplan
          mkdir -p "$dst"
          stamp=$(date +%F-%H%M)
          sqlite3 /var/lib/flowplan/data/*.db ".backup '$dst/db-$stamp.sqlite'" || \
            echo "no sqlite file found, skipping db snapshot" >&2
          tar -C /var/lib/flowplan -czf "$dst/data-$stamp.tar.gz" data
          find "$dst" -type f -mtime +14 -delete
        '';
      };

      systemd.timers.flowplan-backup = {
        wantedBy = [ "timers.target" ];
        timerConfig = { OnCalendar = "*-*-* 03:20:00"; Persistent = true; };
      };
```

**Risk to state in the file:** the DB filename is not fixed across Flowplan versions — the glob covers it, and a missing file logs instead of failing the timer.

**Verify:** run `systemctl start flowplan-backup` manually once, then `ls -la /tank/backups/poweredge/flowplan`.

## Task 5 — Evaluate and build-check

```bash
jj git fetch && jj rebase -d main
nix build .#nixosConfigurations.poweredge.config.system.build.toplevel --dry-run
```

Expected: evaluation succeeds and the plan lists a Flowplan image fetch plus the new units. **If the assertion about `/run/secrets/nextcloud/*` fires, you are not on poweredge** — that assertion is host-bound (documented in AGENTS.md), not a fault in this change.

## Task 6 — VM smoke gate (mandatory)

```bash
nix run .#poweredge-smoke
```

Expected: `POWEREDGE_SMOKE_VERDICT: PASS`. This catches crash-looping units on a clean boot, which CI cannot. Known blind spot: the smoke removes container-backed units, so `podman-flowplan` itself is **not** exercised — that is why Task 8 verifies the container by hand.

## Task 7 — PR

```bash
jj describe -m "feat(flowplan): run Flowplan on poweredge behind tailscale serve"
jj bookmark set feat/flowplan-aspect -r @
jj git push --bookmark feat/flowplan-aspect
gh pr create --repo Likivik/spectacle --base main --head feat/flowplan-aspect \
  --title "$(jj log -r @ --no-graph -T 'description.first_line()')" \
  --body "$(jj log -r @ --no-graph -T description)"
```

Before pushing: `jj diff --stat --from main --to @` must list only the aspect, the host include line, the sops file and the plan.

## Task 8 — Deploy to poweredge (runbook)

**Deploy target: poweredge.** Build host and target host are the same machine (`--build-host likivik@poweredge --target-host likivik@poweredge`); no central builder exists on this fleet.

**Preconditions, all true before you type a command:**
- the PR is merged and `main` carries it (`jj git fetch`, then confirm the change is an ancestor of `main` — remember a squash makes `main` a new commit, so check the diff, not ancestry alone);
- you are inside this workspace, not `/Git/hermes/spectacle`;
- the user has said yes to *this* deploy, by name;
- `df -h /` on poweredge is below 75 % (it was 58 % on 2026-12-08; above the line, collect garbage first).

**Time-box before starting: 30 minutes** (dry-build 3, smoke 10, switch 8, verification 9). Report elapsed against it at the end — time-blindness needs an external clock.

```bash
hostname -s                          # must be serenity
WS=$(jj workspace root)
sudo systemd-run --collect --unit=nixos-rebuild-poweredge \
  --working-directory="$WS" \
  bash -lc "exec nixos-rebuild switch --flake path:$WS#poweredge \
    --build-host likivik@poweredge --target-host likivik@poweredge --elevate=sudo"
```

Then, in order — every line is a real check, not a formality:

1. `systemctl is-active podman-flowplan tailscale-serve-flowplan` → both `active`.
2. `curl -sS https://poweredge.oryx-galaxy.ts.net:8092/api/health` → `200` with `"status":"ok"`.
3. `sudo podman logs --tail 30 flowplan` → no permission errors on `/app/data`.
4. In a browser on the tailnet: open `https://…:8092/register?setup=<token>` and create the admin account.
5. Create a database with a **formula column** and a **relation**, proving the feature that justified the whole survey.
6. Create a task with a due date; confirm it appears in My tasks.
7. Install the Android app, point it at the address, and open the same workspace.
8. `sudo reboot` on poweredge (announce it first — it takes Nextcloud down for ~2 min), then re-run steps 1–3 to prove boot persistence.
9. `sudo systemctl start flowplan-backup` and confirm files in `/tank/backups/poweredge/flowplan`.

**Abort criteria — stop and report instead of pushing through:**
- `--dry-run` pulls an unexpected source build, or the image digest resolves to a different value than pinned;
- the smoke prints anything but `POWEREDGE_SMOKE_VERDICT: PASS`;
- the switch fails on the `/run/secrets/nextcloud/*` assertion (you are not on a host holding those files — run it from poweredge);
- `podman-flowplan` starts but logs a permission error on `/app/data` (means `PUID`/`PGID` no longer match the image's user).

**First hour after deploy — watch, do not celebrate:**
```bash
ssh likivik@poweredge 'free -m | head -3; ps -o rss=,comm= -C flowplan 2>/dev/null; sudo podman stats --no-stream flowplan'
```
Expected: Flowplan RSS under ~600 MB, and swap growth no worse than the pre-deploy 2.3 GB baseline. If swap climbs past ~4 GB, stop the container and report — the host is out of room, not the app misconfigured.

**Done means** steps 1–9 pass, the first-hour numbers are within baseline, and the account you created is the one you intended.

## Risks and tradeoffs

- **Beta channel chosen by the user** — 0.14.0 work in progress (LiveKit calls, Whisper). Instability is accepted; the digest pin means an upstream break never arrives unannounced, and a rollback is a one-line digest change.
- **Weekly upstream releases** — the beta moves faster than weekly (four releases in four days for 0.13.x). A digest pin means manual bumps; bump as its own PR, run the smoke each time, and keep the previous digest written in the PR body so rollback is copy-paste.
- **Young project** (created 2026-10-02, one maintainer, 47 open issues). Data risk is low (SQLite + attachments, backed up nightly), but a breaking schema change on upgrade is plausible: **verify restore from backup at least once** before trusting the instance with the Trilium migration.
- **`tailscale serve` race** — mitigated by the shared wait helper; if 8092 returns 502 after a reboot, restart `tailscale-serve-flowplan` to confirm it is the race and not the container.
- **Container-blind smoke** — the VM gate does not exercise `podman-*` units, so boot-time container failure surfaces only in Task 8 step 8. That is a known, accepted gap on this fleet.
- **Flowplan needs no Postgres/Redis** — resist adding them; the sizing doc says one SQLite container is the supported shape for one user.
- **Port collisions later** — 8092 is `tailscale serve` (tailnet-facing) and 3100 is loopback; the pair is unique on this host today, verify again if another service is added.

## Maintenance after the first deploy

- **Bumping the beta:** resolve the new digest, change one line in the aspect, PR, smoke, deploy. Record the old digest in the PR body. No `podman auto-update`, by design — a container that upgrades itself is a container that can migrate the schema while you sleep.
- **Soak rule:** one week of normal use before enabling chat, calls or meetings. Any migration warning in the logs resets the clock.
- **Backups are only real once restored:** before migrating anything from Trilium, restore one snapshot into a throwaway container and open it.
- **Known gaps to revisit:** no CalDAV for tasks (events only), no duplicate detection at capture, no natural-language entry. Those are fork work, not deployment work.

## Rollback

Revert the include line (or `jj abandon` the change), rebuild poweredge; the container, units and serve entry disappear. `/var/lib/flowplan` and backups persist and can be deleted by hand after confirming nothing else needs them.
