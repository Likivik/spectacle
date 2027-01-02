# Agent Instructions — Spectacle Repository

## Always research latest best practices first

Before designing, implementing, or choosing a library/architecture/approach
for ANY task (bots, infra, nix, scripts), search the web for up-to-date best
practices, official docs, and current literature FIRST. Do not rely on
memory of how things were done before — frameworks (aiogram etc.) and
standards change fast. Treat "I remember it" as a trigger to verify.
Cite/document what you found when it shapes a decision.

## Session isolation (read this first)

**One agent session = one jj workspace. Never edit the shared checkout.**

The shared checkout `/Git/hermes/spectacle` belongs to `likivik`. Working in it
means your session snapshots another session's in-flight files into its working
copy — that is how a schema + permission change was once silently dropped by a
merge, and how a commit that looked like "another session stole my work" got
created. `jj new` does **not** isolate you: it only starts a new change inside
whatever checkout you are in.

```bash
cd /Git/hermes/spectacle                  # only to create or forget workspaces
jj workspace add --name spectacle-<sessionid> -r main \
   /Git/hermes/.workspaces/spectacle/spectacle-<sessionid>
cd /Git/hermes/.workspaces/spectacle/spectacle-<sessionid>
jj workspace update-stale                  # after any gap
```

All work — editing, testing, deploying — happens inside that workspace, and the
deploy command must point at it:
`--flake path:/Git/hermes/.workspaces/spectacle/<name>#<host>`.

Before publishing anything, prove your change contains only what you touched:
`jj diff --stat --from main --to @` must list only your files.

Note the squash-merge consequence: after a squash, `main` is a **new** commit, so
it is never an ancestor of an existing branch and `jj log -r 'main & ::@'` is
legitimately empty. The diff is the gate, not ancestry.

If the diff lists files you never touched, your change sits on a stale trunk:
`jj rebase -s <oldest commit of yours> -d main`, then check the diff again.
Expect duplicate-change conflicts when main already carries a squashed copy of
work you had; resolve by keeping main's side. Full detail: skill
`jj-agent-workspaces`.

## VM smoke — run it locally, it is not a CI check

`.github/workflows/ci.yml` runs two required checks: `nix build --dry-run` over
every `nixosConfiguration`, and `nix checks` — one aggregate over the CI-safe
flake checks (see "Adding a test" below). The VM smoke is deliberately absent: a
hosted runner cannot cold-build the serenity
closure within a job timeout (the build job was killed at 90 minutes with `nix`
still running), while serenity itself builds the same VM in 5-10 minutes because
it already has the store.

One exception in that loop: `poweredge`. Its `services.ocrflow` (the ocrflow
flake) asserts at *evaluation* time that `/run/secrets/nextcloud/
ocr-webhook-secret` and `ocr-webdav-password` exist — they do on poweredge, which
is also poweredge's build host (`--build-host likivik@poweredge`), and never do on
a runner. CI therefore evaluates that one host with the two options pointed at a
file that exists, which changes nothing about the derivation (the value's only
consumer is systemd's `LoadCredential`). Consequence for you: `nix build
.#nixosConfigurations.poweredge.config.system.build.toplevel --dry-run` only
passes on a machine that holds those two files, i.e. on poweredge. Run it there,
or accept that the assertion — not your change — is what fails.

So the smoke is a step you run, and running it before you push is the point:

    nix run .#serenity-smoke

It boots the whole serenity host in QEMU and prints `SERENITY_SMOKE_PASS` or
`SERENITY_SMOKE_FAIL`. Run it:

- before pushing a change that touches `modules/`, `pkgs/` or `flake.nix` —
  CI only proves those configs *evaluate*, not that they *build*;
- before any deploy that touches serenity (see the deploy flow).

Honest consequence: CI can no longer catch a build failure — a bad hash, a
failing build step. Nothing automated covers that any more; the smoke does, and
only when you actually run it.

### poweredge

    nix run .#poweredge-smoke

Boots the whole poweredge host in QEMU and prints `POWEREDGE_SMOKE_VERDICT: PASS`
or `FAIL`, exiting non-zero on anything but PASS. Run it before any deploy that
touches poweredge, and before merging a change to `modules/aspects/server/nextcloud`,
`modules/aspects/server/workflow-ocr`, the ocrflow flake input, or `modules/hosts/poweredge`.

It is the only build-level gate poweredge has: CI evaluates the config and builds
nothing, so a unit that crash-loops on a clean boot (a missing Python module, `occ`
refusing to run as root, a missing DAV username) passes every check there. The
first three runs of this smoke found exactly that class of defect.

Two things it deliberately does not cover: container-backed units (removed in the
guest, so their definitions are untested) and real TPM unsealing (the guest uses a
build-time age identity and dummy secret values; the delivery path is real, the
values are not).

## Reaching main (PR flow)

`main` is the only long-lived branch; `dev` is gone. Direct pushes to `main` are
blocked by a repository ruleset with **no bypass actors** — that includes admins,
so nobody pushes to `main`, ever.

```bash
# 1. branch from current main, never from a stale trunk
jj git fetch
jj new main                  # or: jj workspace add --name <n> -r main <path>
# 2. edit, then write a real message
jj describe -m "what changed and why"
# 3. push a feature bookmark — never --all: it sweeps other sessions' bookmarks
jj bookmark set feat/<topic> -r @
jj git push --bookmark feat/<topic>
# 4. open the PR. NOT --fill: it computes the title/body by running git, and a jj
#    workspace is not a git repository. Pass both explicitly from the change.
gh pr create --repo Likivik/spectacle --base main --head feat/<topic> \
  --title "$(jj log -r @ --no-graph -T 'description.first_line()')" \
  --body "$(jj log -r @ --no-graph -T description)"
```

What the ruleset enforces before a PR can merge:

- **Both required checks pass**: `nix eval (all hosts)` — which covers *every*
  host, not just deploy targets — and `nix checks`. (A third, `python tests
  (nc-ocr-flow)`, went away with the OCR cutover: the worker and the app live in
  github:Likivik/ocrflow and are tested there.)
- **The branch is up to date with `main`** (`strict_required_status_checks_policy`).
  GitHub will not merge a PR whose base has moved on. Because a squash merge
  makes `main` a brand-new commit, every open PR goes `BEHIND` the moment
  something else lands — rebase and let the checks re-run:
  `jj git fetch && jj rebase -d main && jj git push --bookmark feat/<topic>`.
- **No approvals required.** The checks are the gate; a human review is not.
- **Squash merge only** (`allowed_merge_methods: [squash]`), so `main` stays
  linear and one PR is one commit — one `git revert` undoes one task.
- No force-push, no deletion of `main`, no merge commits on `main`. Feature
  branches are deleted automatically on merge (`delete_branch_on_merge`).

If a required check cannot run at all (broken workflow, missing context), the PR
becomes unmergeable. Fix the workflow, not the ruleset.

### Dependent changes: stacked PRs

Squash-only plus `strict` checks makes a hand-rebased chain of dependent PRs
painful: a squash gives `main` a brand-new commit, so every PR above the one that
just landed goes `BEHIND`. GitHub stacked pull requests (GA 2026-10-06) are the
purpose-built answer — each PR in a stack is evaluated against the stack's base
(`main`), so the ruleset, required checks and CODEOWNERS apply unchanged, and the
stack merges bottom-up.

`gh stack link` is the jj-friendly entry point: it needs no local stack tracking
and takes branch names in stack order (bottom to top).

```bash
# one task = one commit = one PR; push each branch first (never --all)
jj bookmark set feat/<a> -r <rev-a> && jj git push --bookmark feat/<a>
gh stack link feat/<a> feat/<b> feat/<c>
gh stack merge <stack-number> --yes --squash
```

Two traps, both hit in practice:

- **`gh stack link` needs a git repository**, and a jj *workspace* is not one
  (only the shared checkout has `.git`, and you must not work there). Run it from
  a throwaway clone: `git clone --no-checkout --filter=blob:none <url>`, then
  `git fetch origin <branch>:<branch>` for each branch. The whole `gh stack`
  extension is the same shape — `gh stack view` fails with the identical "not a
  git repository" error — and so is `gh pr create --fill`. Any `gh` subcommand
  that shells out to git fails here, which is why the flow above passes
  `--title`/`--body` explicitly and why the gh-stack sequence runs from the clone.
- **It titles PRs from branch names** (`fix/hermes sops templates`) and leaves the
  body empty. Reset both from the commit message:
  `gh pr edit <n> --title "$(head -1 msg)" --body-file msg`.

Merging a stack needs the **asynchronous merge API** — the legacy PR merge
endpoints cannot merge one, so `gh pr merge` does not work on a stacked PR. Use
`gh stack merge`.

## Adding a test

A suite belongs in `modules/defaults/checks.nix` as a flake check. To make it run
in CI, add it to `checks.ci` — the aggregate of checks a hosted runner can
actually finish:

```nix
checks.ci = pkgs.linkFarm "ci-checks" [
  { name = "hermes-tests"; path = config.checks.hermes-tests; }
];
```

`nix checks` builds that one attr, so a new suite needs no workflow edit and no
ruleset edit: the required check name never changes. Watch the naming trap — a
file that is not `test_*.py` is not collected by pytest at all, so a guard can
exist, be committed, and never once run.

Do **not** point CI at `nix build .#checks`: that set includes `serenity-smoke-vm`
and the `*-boot` VM tests, none of which can finish on a hosted runner. Membership
is an explicit list for exactly that reason.

A green PR is **not** permission to deploy — and an unmerged branch is **not** a
deploy source. See the deploy flow below.

## Repo Location

- **Serenity**: `/Git/hermes/spectacle` — **the host the Hermes agent runs on**
  (per-session workspaces live in `/Git/hermes/.workspaces/spectacle/`). Builds,
  tests, VM smoke gates and deploys happen here.
- **Erebus**: `/Storage/Git/spectacle` — edit-only scratch (jj repo). Its Hermes gateway is
  masked and it has no space: **never build here**, heavy Nix work belongs on Serenity.
- **Traversal**: `/Storage/Git/spectacle` — plain git checkout, pulled **by hand**.

## VCS: Jujutsu (jj)

This repo uses **jj** (Jujutsu) on top of git. jj is the primary VCS.

### Key rules for agents:

1. **Use jj, not git** for all operations:
   - `jj new` — start a new change (equivalent of git checkout -b)
   - `jj describe -m "message"` — set commit message
   - `jj log` — view history
   - `jj bookmark set feat/<topic> -r @` — name the change you will push as a PR
   - `jj git push --bookmark <name>` — push ONE bookmark. Never `--all`: it sweeps other sessions' bookmarks into the remote.
   - `jj squash` — combine changes
   - `jj edit <id>` — switch to an existing change
   - `jj abandon <id>` — discard a change
   - `jj diff` — view working changes

2. **Never create git worktrees, and never work in the shared checkout.** Parallel work is isolated per session by a jj *workspace* (see "Session isolation" above); `jj new` only starts another change inside the workspace you are already in.

3. **Deploy flow — pre-deploy checks always before building/pushing:**

   ⚠ **Deploy only from merged `main`.** Never deploy a feature branch, even a
   smoke-tested one. Merge the PR first, fetch, and confirm the commit you will
   deploy is on `main`. The deployed config must be reproducible from `main`.

   ⚠ **Never deploy without an explicit go-ahead for that specific deploy.**
   Permission to edit, commit, push or merge does NOT cover running
   `nixos-rebuild switch`. Name the host and the change, ask, then wait for
   the answer — one approval never carries over to the next deploy.

   ⏱ **TIME-BOX FIRST (mandatory):** before starting, state an estimate for the
   *whole* job — flake eval + dry-build + build + activation + any adjacent
   work (commit/push, other hosts, follow-up fixes). Then report elapsed vs
   estimate when done. NixOS flake evals (den + home-manager) take 5–15 min;
   builds 5–60 min depending on cache hits. Never begin a switch without
   saying how long it should take. Time-blindness needs an external clock.

   **Agent workflow — in this order, no shortcuts:**
   1. **Be on latest.** `jj git fetch`, then confirm your `@` sits on `main`
      (`jj log -r 'main'`). A stale checkout silently deploys an old pin —
      `/Git/hermes/spectacle` sat 44 commits behind and still pinned
      hermes-agent v2026.9.7 while serenity ran v2026.9.24.
   2. **Work in your own workspace**, never the shared checkout:
      `jj workspace add --name spectacle-<sessionid> -r main \
         /Git/hermes/.workspaces/spectacle/spectacle-<sessionid>`
   3. **Edit** in that workspace.
   4. **Rebase onto latest main** and resolve conflicts before building
      anything: `jj git fetch && jj rebase -d main`.
   5. **Only then deploy** (below), from that workspace.

   ```bash
   # 0. Check which host you're actually on (same repo path exists on
   #    Erebus, Serenity, Traversal — don't assume).
   hostname -s

   # 1. Pre-deploy check FIRST: dry-build.
   #    Never skip this before deploying. (Hydra cache check is §7 — only
   #    needed when bumping packages that might build from source.)
   nix build .#nixosConfigurations.<host>.config.system.build.toplevel --dry-run

   # 2. Serenity only: boot the WHOLE new host in a VM before anything touches
   #    disk. Builds the real toplevel and asserts: no failed system units
   #    outside a documented allowlist, the hermes user units (gateway,
   #    dashboard), linger + the user bus, and that the upstream
   #    `systemd-run --user --scope` primitive works (cron dispatch needs it).
   #    ~5-10 min; prints SERENITY_SMOKE_PASS or SERENITY_SMOKE_FAIL.
   #    Note: it inherits everything except real hardware/secrets, so a green
   #    gate means the config boots healthy - not that the TPM unseals or the
   #    disks/zpool are fine. SKIP this only if you are not changing serenity.
   nix run .#serenity-smoke

   # 3. Push a feature bookmark, then open a PR. Direct pushes to main are
   #    forbidden by the ruleset (no bypass actors, not even admins) and the
   #    merge is squash-only. See "Reaching main (PR flow)" above.
   jj bookmark set feat/<topic> -r @ && jj git push --bookmark feat/<topic>

   # 4. Deploy — LOCAL if you're on the target host, REMOTE otherwise.
   #    Serenity is the LOCAL host now (the agent runs on it).
   #
   # ⚠ Agents: do NOT run a bare `sudo nixos-rebuild switch` from your own
   # shell. You run inside the hermes-gateway.service cgroup, and when the
   # activation restarts that unit, the switch (sudo'd to root but still in
   # the same cgroup) leaves a root-owned process the user manager can't
   # kill → "Operation not permitted" → the gateway wedges half-stopped and
   # never comes back until a reboot. Detach into a SYSTEM-scope transient
   # unit so the switch survives its own gateway restart. Two gotchas:
   #   - flake must be `path:`-prefixed ABSOLUTE: systemd-run cwd is `/` and
   #     root fails libgit2 safe.directory on the git+file:// repo.
   #   - wrap in `bash -lc`: nixos-rebuild's activation runs
   #     `switch-to-configuration test`, which needs coreutils (`test`) +
   #     systemctl on PATH — absent from systemd-run's minimal env.
   WS=$(jj workspace root)   # your session workspace — never the shared checkout
   sudo systemd-run --collect --unit=nixos-rebuild-serenity \
     --working-directory="$WS" \
     bash -lc "exec nixos-rebuild switch --flake path:$WS#serenity"

   # (A human on a real root shell may use the plain `sudo nixos-rebuild
   #  switch --flake .#serenity` — the cgroup hazard is agent-specific.)

   # Erebus / Traversal / Poweredge (remote)
   # Erebus's tailscale node is `erebus-3` (100.69.167.88); the bare `erebus`
   # peer is a stale offline node — address the live one.
   nixos-rebuild switch --flake .#erebus --build-host likivik@erebus-3 --target-host likivik@erebus-3 --elevate=sudo
   nixos-rebuild switch --flake .#traversal --build-host likivik@traversal --target-host likivik@traversal --elevate=sudo
   nixos-rebuild switch --flake .#poweredge --build-host likivik@poweredge --target-host likivik@poweredge --elevate=sudo
   ```

   Gotchas:
   - Local = `sudo nixos-rebuild ...` with no `--host` — but as an *agent* detach it
     (`sudo systemd-run --collect --unit=nixos-rebuild-<host> ...`, see above). Remote =
     `--build-host` + `--target-host` + `--elevate=sudo`.
   - ⚠ If the deploy bumps nixpkgs the **kernel changes** (6.18.49 → 6.18.55 in the
     2026-10-06 bump). `switch` activates userspace only: the running kernel cannot load
     the new module tree (nvidia, ZFS), so the box is in a half-state until reboot. Prefer
     `nixos-rebuild boot` + reboot, or reboot right after the switch. The VM smoke gate
     validates exactly that fresh-boot path — a switch does not exercise it.
   - To avoid a reboot entirely, bump **only** the input you need (e.g. `nix flake update
     hermes-agent`) and leave nixpkgs pinned: userspace-only changes take effect on switch.
   - ⚠ **A switch that changes a `sops.templates` entry can exit red while the host is
     fine.** `switch-to-configuration` stops and starts the `hermes-*` user units before
     `sops-install-secrets.service` runs, so a unit whose `EnvironmentFile` is that
     render fails its start ("Failed to start user unit hermes-gateway.service") and the
     switch returns status 4 / NOPERMISSION — and then `Restart=always` brings the unit
     back a minute later, with the file present and working. Diagnose before reacting:
     check `systemctl --user -M hermes@.host is-active hermes-gateway.service`, the
     render under `/run/secrets/rendered/hermes/`, and that the value is in
     `/proc/<MainPID>/environ`. Re-running the switch once the render exists is a
     no-op that exits clean. Never "fix" it by pasting the secret back into config.
   - A detached `systemd-run` launch leaves nothing behind when the unit is transient
     (`--collect`): "unit could not be found" afterwards means it finished or never
     started, so verify by state (generation, unit uptime, `/run/current-system`) and
     never by the transient unit's existence.
   - `--flake .#<hostname>` must match the *target*, never the calling host.

4. **Each host builds its own closure.** No central build host — `--build-host` and `--target-host` point to the same machine.

5. **Pre-deploy check — always run FIRST, before push then deploy:**

   ```bash
   # Dry-build: check if derivation evaluates and what will be built vs fetched
   nix build .#nixosConfigurations.<host>.config.system.build.toplevel --dry-run
   ```

6. **Hydra cache check — separate tip, run when bumping packages** that might build from source:

   ```bash
   # The flake pins nixpkgs to a recent revision; Hydra may not have cached
   # those versions yet, causing 30-60min source builds.
   nix run nixpkgs#hydra-check -- python312Packages.pymupdf python312Packages.onnxruntime

   # If Hydra shows ✔ for the exact version in the flake → binary cache hit expected.
   # If versions mismatch → expect source build. Consider pinning nixpkgs older
   # or waiting for the build.
   ```

7. **CN cache fallback — for when VPN breaks / official cache unreachable from a host.** Rare; use only if `cache.nixos.org` is slow or blocked. Prefix any `nixos-rebuild`/`nix build` with these substituters (USTC, TUNA, SJTU):

   ```bash
   NIX_CONFIG='substituters = https://mirrors.ustc.edu.cn/nix-channels/store https://mirrors.tuna.tsinghua.edu.cn/nix-channels/store https://mirror.sjtu.edu.cn/nix-channels/store https://cache.nixos.org' \
     nixos-rebuild switch --flake .#<host> ...
   ```

8. **Working with jj changes:**
   - Each task = one `jj new`
   - Edit files normally
   - jj auto-tracks all changes (no `git add` needed)
   - `jj log` to see all changes
   - Before merging to main: `jj squash` + `jj describe` to clean up
   - Push: `jj bookmark set feat/<topic> -r @ && jj git push --bookmark feat/<topic>`

9. **Migrating existing git branches:**
   - jj reads existing git history automatically
   - Old branches appear as bookmarks: `jj bookmark list`
   - No conversion needed — jj works on the same .git directory

10. **Emergency: fall back to git**
   - git commands still work: `git log`, `git status`, `git diff`
   - But prefer jj for all create/commit/push operations
   - If jj breaks: `git checkout` + `git commit` still function

## Agent ssh trust after a re-deploy / reinstall (mandatory)

Every Hermes host's `hermes` user reaches the others as `likivik` with its own
ed25519 key (`/var/lib/hermes/.ssh/id_ed25519`, comment `hermes@<host>`). A
reinstall regenerates that key, and the gateway silently loses ssh until the
trust is re-wired. Run this step after **any** reinstall / new host, from a
host that already has working access (serenity's `hermes` is authorized on
`hermes@erebus-3` and on `likivik@` every peer):

```bash
scripts/agent-ssh-trust.sh erebus-3    # new host's tailscale name
```

It is idempotent and: reads the new host's hermes pubkey, installs its
`~/.ssh/config` (Host aliases, `BatchMode yes`, `StrictHostKeyChecking yes`)
and `known_hosts` (pinned peer ed25519 host keys — without them ssh dies on
"Host key verification failed" before auth), appends the new pubkey to every
peer's `/home/likivik/.ssh/authorized_keys`, and verifies
`ssh -o BatchMode=yes likivik@<peer> hostname` from the new host. The runtime
append is not durable: the script prints the pubkey — commit it into
`users.users.likivik.openssh.authorizedKeys.keys` on serenity, poweredge,
traversal, afterglow-avia and the host's own block in the same PR.
