# Plan: fix 2026-12-29 memory-thrash freezes (serenity)

Status: **PLAN ONLY — nothing applied, not deployed.** jj commit on this workspace; push/PR and any deploy need separate approval.

## Incident summary

Two hard freezes on 2026-12-29, no clean shutdown either time:

- Boot ending 04:06:45 — hermes kanban dispatch logged "memory pressure is critical" at 04:04:03; journald "Under memory pressure, flushing caches" at 04:06:45, then silence.
- Boot ending 20:26:04 — pressure warnings from 20:18 ("critical" 20:18:36), last line an NTP timeout; then silence.
- No kernel OOM kill and no oomd kill in either boot: the box thrashed (swap 12.6/16.5 GiB used, root PSI avg10 52% at one probe) and was power-cycled. ~6.9 GiB of `java` across 4 parallel Gradle/KMP builds in `hermes-worker-*` scopes was the dominant consumer.
- Post-freeze cost: unclean ext4/vfat unmounts, e2fsck, journald corruption notice.

Root-cause hypothesis: **swap thrashing below every kill threshold.** oomd was armed (user.slice ManagedOOMMemoryPressure=kill @ 80%) but root pressure stayed under 80% while the machine crawled. MGLRU thrash-prevention is off (`min_ttl_ms=0`), so nothing pulls the plug at the paging level.

## Current baseline (measured 2026-12-29/30)

| Item | Value |
|---|---|
| RAM | 15.5 GiB, 14 used, load 6+ |
| Swap | zram 7.8 GiB (zstd, prio 5, data 7.3G→2G compressed) + /dev/disk/by-uuid f8ffc153… 8.8 GiB on the root SSD (prio −2) |
| zswap | disabled (pinned by `kernelParams = [ "zswap.enabled=0" ]`) |
| sysctls | `vm.swappiness=60`, `vm.page-cluster=3`, `vm.watermark_scale_factor=10`, `vm.min_free_kbytes=67584`, overcommit 0 |
| MGLRU | kernel 6.18.62, `CONFIG_LRU_GEN=y` + `CONFIG_LRU_GEN_ENABLED=y`; runtime `enabled=0x0007`, **`min_ttl_ms=0`** |
| oomd | enabled root+system+user slices; system 60%, user 80%; `ManagedOOMPreference=avoid` on sshd/tailscaled/nix-daemon/hermes-gateway; **no swap-monitored cgroups** |
| Config | `modules/hosts/serenity/serenity.nix` (memory-hardening block ~line 494), llama units in `modules/aspects/server/hermes/_llama.nix` |
| Note | `/etc/nixos/configuration.nix` symlink → dead `/Storage/Git/Configs-and-Scripts/...` path; repo is the source of truth via flake. Fixing the symlink is housekeeping, not a blocker. |

## Sources

- kernel docs, Multi-Gen LRU (docs.kernel.org/admin-guide/mm/multigen_lru.html): `min_ttl_ms` = thrash-prevention valve; `N=1000` "usually eliminates intolerable janks"; 3000 = fewer janks, more premature kills; 0 = off.
- link2xt blog 2026-01-23 "Fixing out-of-memory freezing on Linux": identical failure mode (freeze below OOM/oomd thresholds), MGLRU `min_ttl_ms=1000` as the fix; notes oomd-on-PSI can kill the *suffering* process (compositor) rather than the cause.
- brain.ckelley.dev "Linux Memory Tuning" (2026-09): zram-primary ⇒ **high** swappiness (kernel sanction: in-RAM swap may use >100; ArchWiki 180), `page-cluster=0` (each zram fault is its own decompress — readahead is waste), containment belongs on the workload cgroup, not the swap device.
- chrisdown.name 2026-03 zswap-vs-zram: prefer one backend; zswap off when zram is primary (already our state).
- nixpkgs #338175: oomd + MGLRU coexistence is intentional/supported.
- ArchWiki zram: swappiness 180 with zram-generator defaults.
- Gradle #28397 / #15243: no global cross-daemon daemon/worker cap exists in Gradle — per-build limits only (JVM cap is a separate pylon-repo item, out of scope here).

## Proposed changes (all in `modules/hosts/serenity/serenity.nix`)

### 1. MGLRU thrash-prevention (highest value, lowest risk)

```nix
# Thrash-prevention valve: if the working set of the last 1000 ms cannot be
# kept resident, the kernel OOM-killer fires instead of the box crawling.
# MGLRU itself is already enabled (0x0007); only the valve defaults to 0.
systemd.services.mglru-thrash-prevention = {
  description = "MGLRU thrashing prevention (min_ttl_ms)";
  wantedBy = [ "multi-user.target" ];
  after = [ "local-fs.target" ];
  serviceConfig = {
    Type = "oneshot";
    RemainAfterExit = true;
  };
  script = ''
    echo 1000 > /sys/kernel/mm/lru_gen/min_ttl_ms
  '';
};
```

- Kills by oom_score: Gradle/KMP workers run `oom_score_adj=200` → they die first, desktop survives.
- 1000 vs 3000: start at 1000 (kernel doc's default recommendation); 3000 only if janks still visible.
- Rollback: set `min_ttl_ms` back to `0` (runtime `echo 0 > ...`) or drop the unit.

### 2. Swap retune (zram-primary)

```nix
zramSwap.memoryPercent = 75;   # was 50 → ~11.6 GiB uncompressed; thin, costs nothing idle

boot.kernel.sysctl = {
  "vm.swappiness" = 150;        # zram is a memcpy+zstd round-trip, not disk I/O —
                                # 60 tells the kernel the wrong cost ratio and it
                                # evicts hot page cache instead
  "vm.page-cluster" = 0;        # no readahead on in-RAM swap
  "vm.watermark_scale_factor" = 125;  # start reclaim earlier, avoid direct-reclaim stalls
};
```

- Disk swap on sdc3 stays as low-priority emergency overflow (do not delete the partition; hibernation is not used so it is safe to keep last).
- Live-tunable except zram size (needs reboot).
- Trade-off: swappiness 150 with the disk fallback still present means zram fills first; only genuine overflow reaches the SSD. If that ever hurts, next step is dropping sdc3 from `swapDevices`, not tuning further.

### 3. Build concurrency gate — **two slots, never kills a session**

User decision (2026-12-30): **do not kill hermes sessions**, and prefer one or two fast
builds over four slow ones. No `ManagedOOMSwap=kill`, no `MemoryHigh` on the
hermes/user slice (a soft ceiling would throttle a *single* build and defeat the
"fast" goal).

Two-slot `flock` semaphore — a build takes the first free slot, otherwise waits;
a lone build runs at full speed with no artificial ceiling:

```bash
# ~/.local/bin/gradle-slots (or a wrapper around gradlew): N=2 slots
#   slot1/slot2 lock files under ~/.cache/build-slots/
#   flock -n slot1 … || flock -n slot2 … || wait for whichever frees
```

- Two builds × `-Xmx2g` = ~5 GiB peak, comfortable in 15 GiB; four were 16 GiB.
- Mechanism is a queue, not a throttle: one build alone is unconstrained.
- `-Xmx2g` per build still applied in pylon repo (`gradle.properties`), separate PR.
- llama services keep a non-lethal `MemoryHigh=2G` each (soft throttle; RSS 152–310 MiB, peaks ~1.7 GiB).
- NOT proposed: `ManagedOOMSwap=kill` (kills the hermes slice), MemoryHigh/Max on the
  user or hermes slice (throttles/kills sessions), earlyoom (blind to thrashing),
  delegation changes (hands off), global Gradle cap (does not exist — gradle#28397).

## Staged rollout

1. `jj diff --stat --from main --to @` — review only these files.
2. Smoke gate (AGENTS.md): `nix run .#serenity-smoke`.
3. Deploy **with explicit per-deploy approval**: dry-build → `nixos-rebuild switch` (detached).
4. Verify live:
   - `cat /sys/kernel/mm/lru_gen/min_ttl_ms` → 1000
   - `sysctl vm.swappiness vm.page-cluster vm.watermark_scale_factor`
   - `zramctl` → ~11.6G device
   - `oomctl dump` → Swap Monitored CGroups now lists `/user.slice/user-976.slice`
   - `systemctl show llama-embedder -p MemoryHigh`
5. Watch during the next heavy build: `/proc/pressure/memory`, `free -h`, and confirm any kill lands on a `hermes-worker-*` java scope, not the gateway/compositor.
6. Reboot still needed for the zram resize; sysctls + units apply on switch.

## Open questions for the user

- min_ttl_ms: 1000 (default rec) or 3000 (stiffer)?
- zram 75% OK, or go 100% (aggressive)?
- Resolved: sessions are never killed; the gate is 2 parallel builds via flock slots.
- Gradle JVM cap in pylon repo as follow-up (user already half-approved "3rd option")?
