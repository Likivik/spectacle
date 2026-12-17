# flake-parts `checks` + `apps` — CI guards + VM test for the Hermes deployment.
{ inputs, ... }:
{
  perSystem =
    { config, pkgs, lib, ... }:
    {
      checks = {
        # CI entry point. This is the ONE attr CI builds
        # (`nix build .#checks.<system>.ci`), so a new suite joins CI by adding a
        # single line below — no workflow edit, and no ruleset edit, because the
        # required check name ("nix checks") never changes.
        #
        # Membership is explicit on purpose: "CI-safe" is a decision, not a name
        # pattern. serenity-smoke-vm is the counterexample and the reason the
        # smoke is not a CI check at all — a hosted runner cannot cold-build
        # that closure inside a job timeout (the build job was killed at its
        # 90-minute limit with nix still running). forgejo-boot boots a VM too,
        # so it stays out as well. A
        # blanket `nix build .#checks` would silently reintroduce a job that
        # cannot finish, which is worse than having no job.
        ci =
          pkgs.linkFarm "ci-checks" [
            { name = "hermes-tests"; path = config.checks.hermes-tests; }
            { name = "hr-bot-units"; path = config.checks.hr-bot-units; }
            # One bot token, one owner — see the check's comment for the two
            # invariants it asserts.
            { name = "telegram-token-ownership"; path = config.checks.telegram-token-ownership; }

            # Package builds. CI previously evaluated the flake and ran the
            # config guards but never *built* the uv2nix or npm packages, so a
            # lockfile that resolves but cannot build (or whose npmDepsHash no
            # longer matches) merged and deployed silently.
            #
            # These catch lockfile/build breakage. They do NOT catch runtime
            # incompatibilities.
            # The OCR app tree comes from the ocrflow flake now. Still built by
            # CI: it is a copy of appinfo/ lib/ templates/ js/ img/ (the JS
            # bundle is committed), so it is seconds, and a renamed or missing
            # file in the upstream package would otherwise only surface on a
            # deploy.
            { name = "ocrflow-app"; path = inputs.ocrflow.packages.${pkgs.system}.ocrflow-app; }
          ];

        # Config still evaluates + builds (the "won't break Hermes on deploy" guard).
        erebus-build = inputs.self.nixosConfigurations.erebus.config.system.build.toplevel;

        # Fleet invariant: one chat token, one owner. The rules live in
        # lib/token-ownership.nix, the synthetic cases in
        # tests/token-ownership-fixtures.nix; this attr only feeds it evaluated
        # host config. Two hosts polling one token make Telegram answer 409 and
        # drop both (2026-11-24: erebus hijacked serenity's getUpdates queue,
        # and Salem's bot was live on two hosts at once).
        #
        # The whitelist is repeated here on purpose: this check pins the
        # decision, it does not follow it. Moving the token owner must be a
        # deliberate edit in two places.
        telegram-token-ownership =
          let
            ownership = import ../../lib/token-ownership.nix { inherit lib; };
            sopsOf = h: lib.attrByPath [ "sops" ] { } inputs.self.nixosConfigurations.${h}.config;
            templatesOf = h: (sopsOf h).templates or { };
            secretsOf = h: (sopsOf h).secrets or { };
            hosts = builtins.filter (h: (templatesOf h) != { })
              (builtins.attrNames inputs.self.nixosConfigurations);
            rendersToken = h:
              builtins.hasAttr "hermes/sops-env" (templatesOf h)
              && lib.hasInfix "TELEGRAM_BOT_TOKEN=" (templatesOf h)."hermes/sops-env".content;
            tokenSecretsOf = h:
              lib.mapAttrsToList
                (name: v: {
                  file = toString (v.sopsFile or "");
                  key = if (v.key or null) == null then name else v.key;
                })
                (lib.filterAttrs (n: _: lib.hasInfix "bot-token" n) (secretsOf h));
            facts = map
              (h: { host = h; rendersToken = rendersToken h; tokenSecrets = tokenSecretsOf h; })
              hosts;
            fixtureFailures = import ../../tests/token-ownership-fixtures.nix {
              inherit lib;
              tokenOwnership = ownership;
            };
            problems = ownership.violations {
              hosts = facts;
              telegramHosts = [ "serenity" ];
            };
          in
          if fixtureFailures != [ ] then
            throw "telegram-token-ownership fixtures failed: ${lib.concatStringsSep "; " fixtureFailures}"
          else if problems != [ ] then
            throw "telegram-token-ownership: ${lib.concatStringsSep "; " problems}"
          else
            pkgs.runCommand "telegram-token-ownership" { } "touch $out";

        # Serenity toplevel eval+build guard. Serenity hosts the agent and the
        # dev/build/CI load now, so a config that stops evaluating here costs
        # more than elsewhere. Same shape as erebus-build.
        serenity-build = inputs.self.nixosConfigurations.serenity.config.system.build.toplevel;

        # The exact VM apps.serenity-smoke boots: same host config, same extra
        # module. Kept as a buildable handle rather than only an app, so it can
        # be realised (and pushed to a binary cache) without booting anything.
        # This is the output a fleet-wide cache would seed from, if attic gets
        # built; CI no longer touches it, because a hosted runner cannot build
        # this closure inside its timeout.
        serenity-smoke-vm =
          (inputs.self.nixosConfigurations.serenity.extendModules {
            # `base` has to be supplied here too — see the note on
            # apps.serenity-smoke below. Without it the smoke module's `base`
            # argument is unbound and this CHECK fails to evaluate. That went
            # unnoticed because the app path supplies it and is the one normally
            # run, while this handle is only realised on demand.
            specialArgs = { base = inputs.self.nixosConfigurations.serenity; };
            modules = [ (import ../../tests/serenity-smoke.nix) ];
          }).config.system.build.vm;

        # Full-host boot smoke for poweredge. Boots the ENTIRE host config in a
        # VM with a build-time dummy sops file, then asserts at runtime: no failed
        # units outside the probe's allowlist, every declared secret rendered
        # non-empty, Nextcloud serving with the ocrflow app enabled and its panel
        # rendering, the app accepting the worker secret over OCS, ocrflow-worker
        # active with both LoadCredential entries, and nothing on :8095.
        #
        # NOT a CI check: the worker closure (PyMuPDF, onnxruntime, fastapi) cannot
        # be built on a hosted runner inside its timeout. Run it by hand:
        #   nix run .#poweredge-smoke
        poweredge-smoke-vm =
          (inputs.self.nixosConfigurations.poweredge.extendModules {
            specialArgs = { base = inputs.self.nixosConfigurations.poweredge; };
            modules = [ (import ../../tests/poweredge-smoke.nix) ];
          }).config.system.build.vm;

        # Hermes cron dispatch fix (upstream #111484, first shipped v2026.9.21).
        #
        # Pre-fix, a SUCCESSFUL scope probe was cached permanently
        # ("if _SYSTEMD_SCOPE_AVAILABLE is True: return True"); only the failure
        # verdict expired. So once the user D-Bus bus vanished, every cron tick
        # still wrapped its worker in `systemd-run --user --scope`, exited 1, and
        # the gateway blamed the worker: 100% of scheduled jobs failed with
        # "Restart-safe cron worker dispatch failed", forever, with no incident
        # recorded. v2026.9.24 re-probes on a 60s TTL and degrades to unscoped
        # dispatch instead of failing every tick. Pin rationale lives in
        # modules/defaults/inputs.nix.
        #
        # Hermetic and instant: the fix is plain source in the pinned agent, so
        # this catches a re-pin below v2026.9.21 without needing a VM boot.
        hermes-cron-dispatch-fix =
          let
            hermes-pkg = (inputs.hermes-agent.packages.${pkgs.system}.minimal).override {
              extraDependencyGroups = [ "messaging" ];
            };
          in
          pkgs.runCommand "hermes-cron-dispatch-fix" { } ''
            src=$(find ${hermes-pkg} ${hermes-pkg.hermesVenv} -name process_registry.py -print -quit 2>/dev/null)
            if [ -z "$src" ]; then
              echo "FAIL: process_registry.py not found in the pinned hermes-agent" >&2
              exit 1
            fi
            echo "checking $src"
            if ! grep -q '_SYSTEMD_SCOPE_PROBE_TTL_SECONDS' "$src"; then
              echo "FAIL: the scope-probe re-probe fix is missing (pre-#111484)." >&2
              echo "      A successful probe would be cached forever again, so every" >&2
              echo "      cron tick fails once the user bus vanishes." >&2
              exit 1
            fi
            if ! grep -q 'GatewayChildDispatch' "$src"; then
              echo "FAIL: degraded (unscoped) dispatch fallback missing (pre-#111484)." >&2
              exit 1
            fi
            touch "$out"
          '';

        # Forgejo aspect: boots a VM with the real forgejo module and asserts the
        # deployable contract — service active, data dirs created/owned, parent
        # dir readable (users group), sandbox ReadWritePaths exposes it, HTTP on
        # loopback. Guards the namespace / sandbox / group regressions hit on the
        # first serenity deploy.
        forgejo-boot = import ../../tests/forgejo-boot.nix { inherit inputs pkgs; };

        # CryptoPro CSP trust stores + CRL refresher: boots the cprocsp aspect
        # in a VM and asserts the pinned CA certs seed mRoot/mCa, a good CRL
        # installs, garbage and stale copies are skipped. Not in `ci` for the
        # same reason as forgejo-boot: a VM with the cprocsp closure cannot
        # cold-build inside a hosted job.
        cprocsp-trust = import ../../tests/cprocsp-trust.nix { inherit pkgs; };

        # No-VM dependency-contract smoke against the *sealed* hermes venv.
        # Catches mcp 1.x->2.0 rename and venv import regressions — all in
        # seconds, no VM. (otel/langfuse moved out of the venv: langfuse is
        # upstream's bundled opt-in plugin with lazy-install; otel belongs to
        # the agent's own closure.)
        hermes-imports =
          let
            hermes-pkg = (inputs.hermes-agent.packages.${pkgs.system}.minimal).override {
              extraDependencyGroups = [ "messaging" ];
            };
          in
          pkgs.runCommand "hermes-imports" { } ''
            ${hermes-pkg.hermesVenv}/bin/python3 ${../../pkgs/hermes-tests/venv_imports.py}
            touch "$out"
          '';

        hr-bot-units =
          let
            # engine.py + test are pure stdlib (no aiogram import needed);
            # keep a stocked python3 so a future handler-level test can use it.
            py = pkgs.python3.withPackages (p: [ p.aiogram p.pytest ]);
          in
          pkgs.runCommand "hr-bot-units" { } ''
            ${pkgs.coreutils}/bin/cp ${../../pkgs/hr-bot/engine.py} ./engine.py
            ${pkgs.coreutils}/bin/cp ${../../pkgs/hr-bot/hr_bot.py} ./hr_bot.py
            ${pkgs.coreutils}/bin/cp ${../../pkgs/hr-bot/test_hr_bot_engine.py} ./test_hr_bot_engine.py
            ${py}/bin/python ./test_hr_bot_engine.py
            # hr_bot.py is the FSM handler layer — at least compile-guard it so
            # a syntax/import-shape error ships as a red check, not a crash.
            ${py}/bin/python -c "import ast; ast.parse(open('hr_bot.py').read()); ast.parse(open('engine.py').read()); print('hr-bot compile OK')"
            touch "$out"
          '';

        # Hermetic hermes-tests (gateway proxy-removal guard).
        # Reads the repo's .nix source via conftest, so copy the tree in.
        hermes-tests =
          let
            py = pkgs.python3.withPackages (p: [ p.pytest ]);
          in
          pkgs.runCommand "hermes-tests" { buildInputs = [ py ]; } ''
            cp -r ${../..} repo
            cd repo/pkgs/hermes-tests
            HOME=$(mktemp -d) ${py}/bin/python -m pytest -m "not live" -q
            touch "$out"
          '';

        email-mcp-roundtrip =
          let
            himalaya-mcp = import ../../pkgs/himalaya-mcp.nix {
              inherit pkgs;
              lib = pkgs.lib;
            };
            # The 2.1.0 override (same as the aspect deploys) — NOT pkgs.himalaya
            # (nixpkgs 2.0.0, which dies mid-exchange with EAGAIN on large APPEND,
            # himalaya #731/#732). The test must exercise what actually ships.
            himalaya = pkgs.callPackage ../../pkgs/himalaya.nix { };
            driver-py = pkgs.python3.withPackages (p: [ p.mcp ]);
            driver = ../../pkgs/hermes-tests/email/email_mcp_roundtrip.py;
          in
          pkgs.testers.nixosTest {
            name = "email-mcp-roundtrip";
            nodes.machine = { ... }: {
              environment.systemPackages = [ himalaya pkgs.nodejs ];
            };
            testScript = ''
              start_all()
              machine.wait_for_unit("multi-user.target")
              # CLI smoke: binary runs and is the 2.1.0 override (transport retry),
              # guarding against silent drift back to nixpkgs 2.0.0.
              machine.succeed("${himalaya}/bin/himalaya --version | grep -q 'v2.1.0'")
              machine.succeed(
                "${driver-py}/bin/python3 ${driver} ${himalaya-mcp}/dist/index.js ${himalaya}/bin/himalaya"
              )
            '';
          };
      };

      # Full-host serenity boot smoke test: boots the ENTIRE serenity config in
      # QEMU and asserts (a) no FAILED system unit outside an explicit allowlist,
      # (b) every systemd.user.services entry the config declares exists for
      # hermes, (c) the declarative linger file, and (d) that
      # systemd-run --user --scope SUCCEEDS as hermes — the primitive
      # restart-safe cron dispatch needs (upstream #111484 broke exactly this).
      # See tests/serenity-smoke.nix for what is neutralised and why.
      #   nix run .#serenity-smoke
        # Full-host boot smoke for poweredge: boots the ENTIRE host config in QEMU
        # with a build-time dummy sops file, then asserts at runtime — no failed unit
        # outside an anchored allowlist, multi-user.target reached, nothing stuck in
        # `activating`, every declared secret rendered non-empty, Nextcloud serving
        # with the ocrflow app enabled, worker_secret seeded, the worker plane
        # accepting the delivered secret, ocrflow-worker active with both
        # LoadCredential entries, and nothing on :8095.
        #
        # NOT in CI: the worker closure (PyMuPDF, onnxruntime, fastapi) and Nextcloud
        # cannot be built on a hosted runner inside its timeout. Run it by hand:
        #   nix run .#poweredge-smoke
        #
        # The verdict is a MARKER in the serial log, not QEMU's exit code: the guest
        # powers itself off, so QEMU exits 0 even when the probe failed.
        apps.poweredge-smoke =
          let
            vm = inputs.self.nixosConfigurations.poweredge.extendModules {
              specialArgs = { base = inputs.self.nixosConfigurations.poweredge; };
              modules = [ (import ../../tests/poweredge-smoke.nix) ];
            };
            run-vm = "${vm.config.system.build.vm}/bin/run-poweredge-vm";
          in
          {
            type = "app";
            program = "${pkgs.writeShellScript "poweredge-smoke" ''
              set -eu
              IMG="$PWD/poweredge.qcow2"
              LOG="$PWD/poweredge-smoke.log"

              # Two QEMUs cannot share one disk image, and a previous run may still be
              # releasing it. This scan runs as the invoking user — the only identity
              # that can read the fds of its own qemu processes.
              if [ -e "$IMG" ]; then
                for attempt in 1 2 3 4 5 6 7 8 9 10; do
                  HOLDERS=""
                  for p in /proc/[0-9]*; do
                    for f in "$p"/fd/*; do
                      case "$(readlink "$f" 2>/dev/null)" in
                        *"$IMG") HOLDERS="$HOLDERS ''${p#/proc/}" ;;
                      esac
                    done
                  done
                  [ -z "''${HOLDERS// /}" ] && break
                  for holder in $HOLDERS; do
                    if [ "$attempt" -le 3 ]; then kill "$holder" 2>/dev/null || true
                    else kill -9 "$holder" 2>/dev/null || true; fi
                  done
                  sleep 2
                done
                [ -z "''${HOLDERS// /}" ] || { echo "refusing to start: $IMG still held by$HOLDERS" >&2; exit 1; }
              fi

              # 0600: the serial log is pasted into PRs, and it must contain no secret.
              # The probe enforces that; this file mode keeps it from being world-readable
              # in the meantime.
              ( umask 077; : > "$LOG" )
              echo "=== booting the WHOLE poweredge host in QEMU (report follows) ==="
              RC=0
              ${run-vm} -nographic "$@" 2>&1 | tee -a "$LOG" || RC=$?

              if grep -q 'POWEREDGE_SMOKE_VERDICT: PASS' "$LOG"; then
                echo "=== verdict: PASS ==="
                exit 0
              fi
              if grep -q 'POWEREDGE_SMOKE_VERDICT: FAIL' "$LOG"; then
                echo "=== verdict: FAIL (probe reported failures; full log: $LOG) ===" >&2
                exit 1
              fi
              echo "=== verdict: NO VERDICT (VM exited before the probe finished; qemu rc=$RC, log: $LOG) ===" >&2
              exit 1
            ''}";
          };

      apps.serenity-smoke =
        let
          vm = inputs.self.nixosConfigurations.serenity.extendModules {
            # `base` is passed as a specialArg, not as an import argument: the
            # smoke file is a MODULE (it takes config/pkgs/lib), so calling it
            # like a function with { base = ...; } leaves every other argument
            # unbound. The smoke needs the UN-extended config to read the host's
            # real sops.secrets declarations before it overrides them.
            specialArgs = { base = inputs.self.nixosConfigurations.serenity; };
            modules = [ (import ../../tests/serenity-smoke.nix) ];
          };
          run-vm = "${vm.config.system.build.vm}/bin/run-serenity-vm";
        in
        {
          type = "app";
          # program must be a string; writeShellScript emits one file at out.
          # Boots the whole host; the probe (tests/serenity-smoke-probe.sh) runs
          # in-guest, reports on the serial console and powers the VM off, so this
          # exits on its own. Report markers: SERENITY_SMOKE_PASS/FAIL.
          program =
            "${pkgs.writeShellScript "serenity-smoke" ''
              set -eu
              IMG="$PWD/serenity.qcow2"

              # Two QEMUs cannot share the disk image. A previous VM may still be
              # shutting down (qemu takes a few seconds to release it), so clean
              # up rather than fail: TERM, wait, then KILL, then continue. This
              # scan runs as the invoking user - the only identity that can read
              # the fds of its own qemu processes.
              if [ -e "$IMG" ]; then
                for attempt in 1 2 3 4 5 6 7 8 9 10; do
                  HOLDERS=""
                  for p in /proc/[0-9]*; do
                    for f in "$p"/fd/*; do
                      case "$(readlink "$f" 2>/dev/null)" in
                        *"$IMG") HOLDERS="$HOLDERS ''${p#/proc/}" ;;
                      esac
                    done
                  done
                  [ -z "''${HOLDERS// /}" ] && break
                  for holder in $HOLDERS; do
                    if [ "$attempt" -le 3 ]; then
                      kill "$holder" 2>/dev/null || true
                    else
                      kill -9 "$holder" 2>/dev/null || true
                    fi
                  done
                  sleep 2
                done
                if [ -n "''${HOLDERS// /}" ]; then
                  echo "refusing to start: $IMG still held by$HOLDERS after cleanup" >&2
                  exit 1
                fi
              fi

              echo "=== booting the WHOLE serenity host in QEMU (report follows) ==="
              # Capture the serial output so the verdict can be read back. The
              # guest powers itself off, so QEMU exits 0 whether the probe said
              # PASS or FAIL: the exit code of run-vm is NOT the verdict, and
              # relying on it made every failed gate look green to a script.
              LOG="$PWD/serenity-smoke.log"
              RC=0
              ${run-vm} -nographic "$@" 2>&1 | tee "$LOG" || RC=$?

              # The guest powers itself off when the probe finishes. If a QEMU
              # survives anyway (interrupted run), release the disk image here:
              # the next run would otherwise refuse to start on the write lock.
              # This scan runs as the invoking user, which is the only way it can
              # read the fds of its own qemu processes.
              for p in /proc/[0-9]*; do
                for f in "$p"/fd/*; do
                  case "$(readlink "$f" 2>/dev/null)" in
                    *"$IMG")
                      echo "cleaning up leftover VM process ''${p#/proc/}" >&2
                      kill "''${p#/proc/}" 2>/dev/null || true
                      ;;
                  esac
                done
              done
              if grep -q 'SERENITY_SMOKE_PASS' "$LOG"; then
                echo "=== verdict: PASS ==="
                exit 0
              fi
              if grep -q 'SERENITY_SMOKE_FAIL' "$LOG"; then
                echo "=== verdict: FAIL (probe printed SERENITY_SMOKE_FAIL; report above, full log: $LOG) ===" >&2
                exit 1
              fi
              echo "=== verdict: NO VERDICT (VM exited before the probe finished; qemu rc=$RC, full log: $LOG) ===" >&2
              exit 1
            ''}";
        };

      # Per-host config EVAL guard — run manually, one host at a time (bounded
      # RAM: each is a fresh `nix eval` subprocess, so heavy hosts can't OOM a
      # small builder). Run from the repo root:
      #   nix run .#host-eval -- poweredge
      apps.host-eval = {
        type = "app";
        program = toString (pkgs.writeShellScript "host-eval" ''
          set -eu
          host="''${1:?usage: nix run .#host-eval -- <host> (from repo root)}"
          nix eval --accept-flake-config --raw ".#nixosConfigurations.$host.config.system.build.toplevel.drvPath"
        '');
      };
    };
}
