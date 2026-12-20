# Plan: Hermes desktop-half publish from a read-only store (Nix-managed fish-audio)

Date: 2026-12-20 · Workspace: `/Git/hermes/.workspaces/spectacle/hermes-update` · Base: main `dc54b10138c5`

## Problem

`fish-audio` is the only nix-managed plugin with a desktop half (`desktop/plugin.js`).
`publish_desktop_tree` (`hermes_cli/desktop_plugin_halves.py`) copies it with
`shutil.copytree`, which preserves the store's `0555` dir modes, so writing
`.hermes-package.json` into the staged copy raises `EACCES`. The failed copy leaks a
`.nix-managed-fish-audio.staging-*` folder on every reconcile (~every 5 s).

Verified on serenity (2026-12-20 02:33–03:12):

- gateway log: repeating `desktop-plugins: skipping package nix-managed-fish-audio: [Errno 13]` (~2/s);
- **167** leaked `.staging-*` dirs, 43 MB under `~/.hermes/desktop-plugins/`;
- no `Plugin … will fail when used` warnings — the agent-side plugins themselves are fine.

Upstream: issue **#154579** (open), PR **#154676** (open, head `9e3a0823`), PR #167766 (open, narrower).
`v1.0.6` pin `bfc3c81c` does not contain the fix. `git apply --check` of the PR diff against a
copy of the pinned source: **clean**.

## Why #154676 and not #167766

#154676 additionally switches the staging cleanup to `rmtree_readonly`, so a failed publish no
longer leaks read-only staging dirs (needed for deb/rpm installs too), and removes already-leaked
ones on reconcile. #167766 only makes the copy owner-writable.

## Steps (gate order: patch → build → smoke → PR → merge → deploy → cleanup → verify)

1. **Patch**: save the PR diff as
   `modules/aspects/server/hermes/hermes-desktop-readonly-staging.patch` (source: `gh pr diff 154676`,
   upstream head `9e3a0823`; touches `hermes_cli/desktop_plugin_halves.py` +
   `tests/hermes_cli/test_desktop_plugin_halves_tree.py`). Add to the `patches = [ … ]` list in
   `modules/aspects/server/hermes/hermes-agent.nix` next to `hermes-patchelf-gate.patch`, with a
   comment: removal condition — drop when a hermes-agent bump includes #154676/#167766.
2. **Build**: `nix build --no-link .#nixosConfigurations.serenity.config.system.build.toplevel` → EXIT=0.
3. **Smoke**: `nix run .#serenity-smoke` from a standalone `systemd-run` unit → `SERENITY_SMOKE_PASS`.
4. **PR**: branch from working copy, body links issue #154579 + PR #154676, evidence = the log line
   and staging counts; Merge Danger: two-way, revert commit + rebuild; staging cleanup is
   independent and one-sided. Wait for `nix eval (all hosts)` + `nix checks`, squash-merge.
5. **Deploy**: `jj new main` (NOT `jj edit main` — that trap cost one stale-revision switch on
   2026-12-20), verify `grep -c nix-managed modules/aspects/server/hermes/hermes-agent.nix` = 4 in
   the working copy, then `sudo systemd-run --unit=nixos-rebuild-serenity … nixos-rebuild switch
   --flake .#serenity`. (`/etc/gitconfig` already has the workspace `safe.directory` entry.)
6. **Cleanup** (only after a successful switch, run as `hermes`):
   `find ~/.hermes/desktop-plugins -maxdepth 1 -name '.nix-managed-*.staging-*' -type d -exec sh -c 'chmod -R u+w "$1" && rm -rf "$1"' _ {} \;`
   — record count before/after (expect 167 → 0). No backup needed: the folders are only failed
   copies.
7. **Verify**: gateway journal since the switch — 0 new `skipping package` lines; staging count
   stable across two checks a few minutes apart; `~/.hermes/desktop-plugins/nix-managed-fish-audio/`
   published with `.hermes-package.json`; no `Plugin … will fail when used` regressions.
8. Optional: comment on #154579 that a Nix install reproduces it and the fix is backported.

## Rollback

Remove the patch from the `patches` list, rebuild, switch. Staging cleanup is independent; leaked
dirs can be removed at any time.
