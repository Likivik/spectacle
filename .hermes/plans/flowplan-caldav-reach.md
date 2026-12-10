# Flowplan → Nextcloud CalDAV: make the container reach the host

## Problem (verified)
The Flowplan container resolves `poweredge.oryx-galaxy.ts.net` to `100.85.97.20`
but every connection times out, and it cannot reach the host gateway
`10.88.0.1` either. The CalDAV flags are correct and the host pin is exact; the
container simply has no path to the host. Any server address therefore fails
with a generic error.

## Options considered

1. **Firewall hole + host gateway address.** Allow the podman bridge to reach
   host port 80, then point Flowplan at `http://host.containers.internal`.
   Costs: a permanent firewall opening from the container network to the host,
   plus a Nextcloud `trusted_domains` entry for that name, plus accepting plain
   http for a credential-bearing connection.
2. **Host networking.** Run the container with `--network=host` so it shares the
   host's network namespace. It can then reach the real hostname over https,
   which Nextcloud already trusts. No firewall change, no trusted-domain change,
   no plain-http credentials. Costs: the published port goes away and the
   Tailscale serve target moves from 3100 to 3000.

Option 2 is chosen: one behaviour change instead of three weakening ones.

## Change

`modules/aspects/server/flowplan/flowplan.nix`:

- drop `ports = [ "127.0.0.1:3100:3000" ];`
- add `--network=host` to `extraOptions`
- point the `tailscale-serve-flowplan` unit at `http://127.0.0.1:3000`
- keep `FLOWPLAN_CALDAV_ALLOWED_HOSTS` / `ALLOW_PRIVATE` / `SYNC` as they are;
  they are already correct and verified in the running container

## Verification (before claiming success)

1. Inside the container: HTTPS GET of `/status.php` on the real hostname returns
   200 — the exact call that times out today.
2. `podman exec … printenv` still shows the three CalDAV settings.
3. Flowplan answers on 8092 through Tailscale serve.
4. The Connect dialog in the app succeeds and `calendar_connections` in the
   SQLite database is no longer 0.

## Risks

- **Port 3000 collision on the host.** Checked: nothing listens there today.
- **Unit restart during deploy** — Flowplan is briefly unreachable; no data loss,
  SQLite is untouched.
- **Losing the port mapping is not reversible by a config diff alone** if some
  other client connects to 3100 directly; nothing does — only Tailscale serve.

## Deploy gate

Change is Flowplan-only, so the Nextcloud smoke gate does not apply. Requires:
`nix build … --dry-run`, PR, merge, then
`nixos-rebuild switch --flake .#poweredge` with both build and target on
poweredge. Estimate: 10–20 minutes including the build.
