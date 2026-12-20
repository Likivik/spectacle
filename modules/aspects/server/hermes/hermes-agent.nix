{ inputs, den, lib, ... }:
{
  den.aspects.server.hermes-agent = {
    nixos = { config, pkgs, lib, ... }: let
      # Upstream v0.21.1: otel 1.39.1 suffices (mcp 2.0.0 requires >=1.28; no
      # code uses TraceFlags.RANDOM_TRACE_ID). Langfuse is the official catalog
      # plugin (not bundled); its SDK and every plugin's Python deps come from
      # extraPythonPackages — Nix PM refuses to build a venv (v1.0.6
      # pm/nix_admission.py). Version: v0.21.7 moved to stamp-based versioning —
      # pyproject.toml now carries the `0.0.0` placeholder and the CLI reads
      # baseVersion from install-stamp.json. Nix sources keep no .git, so nothing
      # can infer the tag; upstream's flake leaves `version ? "0.0.0"` and stamps
      # 0.0.0 (upstream #130070, open). Pass it explicitly.
      # ⚠ keep in sync with the hermes-agent input tag in flake.nix /
      #   modules/defaults/inputs.nix.
      hermesVersion = "1.0.6";

      # v0.23.1's nix/pm-packages.nix backports NixOS/patchelf#672 onto
      # `patchelf` unconditionally, but that patch is written for 0.19 and
      # rejects 4 of 6 hunks against the 0.15.2 that nixpkgs reverted to
      # (NixOS/nixpkgs@61a15beb37, 2026-10-30; tracking #577387). Upstream fix
      # is PR NousResearch/hermes-agent#152542 (open, P2) — it gates the
      # backport on 0.19.0-0.19.2. Apply that gate locally so hermes builds
      # against our cached patchelf. DROP this patch and go back to
      # `(inputs.hermes-agent.packages.${pkgs.system}.minimal).override { … }`
      # once a released tag contains it.
      hermes-src = pkgs.applyPatches {
        name = "hermes-agent-${hermesVersion}-patched";
        src = inputs.hermes-agent;
        patches = [
          ./hermes-patchelf-gate.patch
          # PR #154676 (issue #154579): publish_desktop_tree must make its staged
          # copy owner-writable before writing the marker, and clean staging with
          # rmtree_readonly. Without it a nix-managed plugin's desktop half
          # (fish-audio) fails with EACCES every reconcile and leaks a read-only
          # .staging-* dir. DROP this patch when a hermes-agent bump includes
          # #154676 (or #167766 plus the staging cleanup).
          ./hermes-desktop-readonly-staging.patch
        ];
      };

      # Plugin deps missing from the sealed uv2nix venv. The venv is merged
      # file-by-file (make_venv), so a nixpkgs package that duplicates anything
      # the lock already ships (annotated-types, opentelemetry-api, ...) is a
      # hard FileCollisionError. Instead of pulling nixpkgs' opentelemetry 1.43
      # (its sdk imports _ExtendedAttributes, removed in the core's api 1.45.2),
      # take the pure-Python 1.45.2 wheels — the same release as the core api.
      # Their runtime deps (opentelemetry-api 1.45.2, typing-extensions,
      # protobuf, requests, urllib3, googleapis-common-protos) already ship in
      # the sealed venv. Upstream #43810 tracks a proper collision filter.
      hermesPy = pkgs.python3Packages;
      pyWheel = pname: version: url: hash:
        hermesPy.buildPythonPackage {
          inherit pname version;
          format = "wheel";
          src = pkgs.fetchurl { inherit url hash; };
          dependencies = [ ];
          doCheck = false;
          dontCheckRuntimeDeps = true;
        };
      otelWheels = [
        (pyWheel "opentelemetry-sdk" "1.45.2"
          "https://files.pythonhosted.org/packages/9f/a5/9a3b793ef48245f2336a16beb2324c2397dbb3f987cd68942f77cca06156/opentelemetry_sdk-1.45.2-py3-none-any.whl"
          "sha256-/5dOpw7k8dUeLsFS2zfCtibHv4K7P32GEU/YcE5xmcY=")
        (pyWheel "opentelemetry-semantic-conventions" "0.66b2"
          "https://files.pythonhosted.org/packages/67/bd/6bf33ed31521c565931c037e9e81bac47c1acb000e850c6e24220e2a0c00/opentelemetry_semantic_conventions-0.66b2-py3-none-any.whl"
          "sha256-TL5h5fknXVerMXCERueTjvQpHrvmp/ym96Ypxayuh9g=")
        (pyWheel "opentelemetry-proto" "1.45.2"
          "https://files.pythonhosted.org/packages/7e/0d/a0b8f2b9efe2ec1abdf639d3696db9b1563ebeb11d91aac08ba7341e9122/opentelemetry_proto-1.45.2-py3-none-any.whl"
          "sha256-A6fKG0P4n9W5ZdWXWQK7JRXAyG4kKLRWg26aYUnGI1o=")
        (pyWheel "opentelemetry-exporter-http-transport" "0.66b2"
          "https://files.pythonhosted.org/packages/a1/b2/c622a101f31c0e6670b82f4264c4e77c161bce415bc6fc158fda0b82e218/opentelemetry_exporter_http_transport-0.66b2-py3-none-any.whl"
          "sha256-/V9bSQwJms2hzXuQnV6JgUNr8YzIxgmNMC0RTCcXIOk=")
        (pyWheel "opentelemetry-exporter-otlp-common" "0.66b2"
          "https://files.pythonhosted.org/packages/a8/47/b3049e30b339c82e3c7ec1fc692185a5d5a3ba65a94c570bb39b2c0b8424/opentelemetry_exporter_otlp_common-0.66b2-py3-none-any.whl"
          "sha256-rOhu+3VIn5JfHvgJhWrl8MfbU05K/cYkUwIiIosSNqU=")
        (pyWheel "opentelemetry-exporter-otlp-proto-common" "1.45.2"
          "https://files.pythonhosted.org/packages/e6/d6/0f30d38120a949aef70528f845bf539f80df62abb4b8e62fdf69c2b6df5a/opentelemetry_exporter_otlp_proto_common-1.45.2-py3-none-any.whl"
          "sha256-r0g7JCFwKIkvAXCWcxt5SxlreFAl0uaAiHRyD9CwWoA=")
        (pyWheel "opentelemetry-exporter-otlp-proto-http" "1.45.2"
          "https://files.pythonhosted.org/packages/32/65/f64d7d2450217e2989714e1dee15e19bf79a77a313387abac0cac77bc10e/opentelemetry_exporter_otlp_proto_http-1.45.2-py3-none-any.whl"
          "sha256-bk0CUTiCnQ7leUaTDCzK1kka1NkqlY6cfuppJ4/mDPw=")
      ];

      # Langfuse Python SDK 4.15.2: the official langfuse plugin pins `==4.15.2`;
      # nixpkgs 26.05 ships 4.0.2, so build the wheel from PyPI.
      langfuse-sdk = pyWheel "langfuse" "4.15.2"
        "https://files.pythonhosted.org/packages/02/de/e59da18cb5ca9cb8515a254199bd96ace8cf918788d13ded66aa2693e007/langfuse-4.15.2-py3-none-any.whl"
        "sha256-mMJ6PAbhjESXBF8tTezOLHFu8RyyFc9bJ7vqbuCHcRU=";

      # Declarative plugin sources, symlinked into ~/.hermes/plugins as
      # nix-managed-<name>. Revisions match what was installed imperatively
      # (plugins/.install-metadata.json on serenity, 2026-12-18).
      official-plugins-src = pkgs.fetchFromGitHub {
        owner = "NousResearch";
        repo = "hermes-official-plugins";
        rev = "e7a218f26db88426ab3e7376f0e000b6e356f5e7";
        hash = "sha256-zDjiWUVmWUPAyasy74mUuh+d/dpBi1SBh7GZvuTjxcI=";
      };
      extraPlugins = [
        (pkgs.fetchFromGitHub {
          owner = "fishaudio";
          repo = "fish-audio-hermes";
          rev = "fb667ac694f1edb409512e6cc083dbfd2b74ef1a";
          name = "fish-audio";
          hash = "sha256-j00wM9GZFPaZ+GKbamy+fPjThM0yXiZBOJ0jlFe9q9Q=";
        })
        (pkgs.fetchFromGitHub {
          owner = "simin-yuan";
          repo = "hermes-degeneracy-guard";
          rev = "ffc28d0ab9ac6b6c0cbb118ed5fb0c06909a3dc1";
          name = "degeneracy-guard";
          hash = "sha256-/64VzhB0YWcerTJKmg3Ga67K7P+IpxxuT59ztul4vsQ=";
        })
        (pkgs.fetchFromGitHub {
          owner = "stasstepv";
          repo = "hermes-pwa";
          rev = "7dc780bf80eb957ad0c2826954b54adce7db7ad5";
          name = "hermes-pwa";
          hash = "sha256-/ikFmbux/mazChn5WkaZwKhtbbRNsIIKAlusEb7HKUM=";
        })
        (pkgs.runCommand "langfuse" { } ''
          mkdir -p $out
          cp -r ${official-plugins-src}/langfuse/. $out/
        '')
        (pkgs.runCommand "telegram-business" { } ''
          mkdir -p $out
          cp -r ${./plugins/telegram-business}/. $out/
        '')
      ];

      hermes-pkg-raw = pkgs.callPackage "${hermes-src}/nix/hermes-agent.nix" {
        # Use hermes-agent's OWN pinned pyproject stack, not ours: its
        # python.nix calls uv2nix APIs (e.g. `default-groups`) that older
        # uv2nix revisions do not accept.
        uv2nix = inputs.hermes-agent.inputs.uv2nix;
        pyproject-nix = inputs.hermes-agent.inputs.pyproject-nix;
        pyproject-build-systems = inputs.hermes-agent.inputs.pyproject-build-systems;
        pmPackages = lib.filterAttrs (_: lib.isDerivation) (
          pkgs.callPackage "${hermes-src}/nix/pm-packages.nix" { }
        );
        extraDependencyGroups = [ "messaging" "anthropic" ];
        # Plugin deps the Nix package must carry (message config.yaml's plugin
        # set). msgpack: fish-audio (>=1.0,<2); otelWheels + langfuse-sdk:
        # langfuse's missing requires (the rest ships in the sealed venv).
        extraPythonPackages =
          [ hermesPy.msgpack hermesPy.backoff hermesPy.wrapt ]
          ++ otelWheels ++ [ langfuse-sdk ];
        version = hermesVersion;
        rev = inputs.hermes-agent.rev or null;
        lastModified = inputs.hermes-agent.lastModified or null;
      };

      hermes-pkg = hermes-pkg-raw;

      # Extra (non-default) Hermes profiles. `default` stays hardcoded below for
      # zero churn; these get parameterized gateway units.
      # apiPort: per-profile gateway API listener (each profile owns its own
      # port; default = 8642, first extra = 8643, ...).apiKeySecret: sops path
      # for that profile's API_SERVER_KEY.
      # Salem lives on serenity only. Whitelist rather than blacklist: adding a
      # host to the fleet must not silently clone her gateway, which is what
      # happened on erebus — both hosts polled the same bot token and Telegram
      # killed one of them with telegram_polling_conflict.
      salemOnHost = config.networking.hostName == "serenity";
      extraHermesProfiles = lib.optionals salemOnHost [
        {
          name = "salem";
          # Own OS user (2026-11-13): her own UID, home and credentials, so a
          # bot's mistake can no longer touch the main profile's tree. Because
          # she is the only gateway under this user, the host multiplexer has
          # nothing to compete with — no `gateway.standalone` opt-out needed.
          user = "salem";
          home = "/var/lib/salem/.hermes";
          botTokenSecret = "hermes/salem-bot-token";
          apiPort = 8643;
          apiKeySecret = "hermes/salem-api-server-key";
          # Nothing calls her API listener; it existed only because her unit
          # inherited the default profile's env file.
          apiEnabled = false;
        }
      ];

      # The agent's own bge-m3 embedder (:8081). Skipped on serenity — see
      # the gate in the mkMerge below.
      llamaConfigRaw = import ./_llama.nix { inherit config pkgs lib; };
      playwrightConfig = import ./_playwright.nix { inherit config pkgs lib; };

      # ── Secrets → env, done by sops-nix instead of by us ──────────────
      #
      # sops-nix renders these templates inside the SAME `sops-install-secrets`
      # manifest pass that installs the secrets, and places the result with
      # os.Rename — so the file is atomic, ordered after the secrets it reads,
      # and a placeholder with no matching secret is a hard ERROR instead of a
      # blank. That is the entire reason this replaced the hand-rolled
      # activation script that used to `cat` each secret file: that script wrote
      # `KEY=` whenever a secret was unreadable, and because this file is the
      # LAST EnvironmentFile a unit loads, systemd let the blank silently win
      # over the real value. On 2026-10-14 that cost Telegram ~11h.
      #
      # Values never reach the Nix store: `sops.placeholder.<name>` evaluates to
      # "<SOPS:<sha256 of the NAME>:PLACEHOLDER>" and the installer substitutes
      # the real value at activation. So template content may ONLY contain
      # placeholders — a literal secret here would land in the world-readable
      # store. Enforced by the assertion below (the key *shapes* are covered
      # separately by pkgs/hermes-tests).
      #
      # One list per profile drives the template, and the coverage test reads
      # these rows. The smoke gate's dummy secret set instead follows the host's
      # sops.secrets declarations — which a row requires anyway, since
      # `sops.placeholder.<name>` only exists for a declared secret, so an
      # undeclared one is an eval error rather than a missing env var. Add a row
      # AND declare the secret, and all three follow.
      commonSecretEnv = [
        { env = "EXA_API_KEY"; secret = "hermes/exa-api-key"; }
        { env = "MINIMAX_API_KEY"; secret = "hermes/minimax-api-key"; }
        { env = "SYNTHETIC_API_KEY"; secret = "hermes/synthetic-api-key"; }
        { env = "HERMES_LANGFUSE_PUBLIC_KEY"; secret = "langfuse/hermes-erebus/public-key"; }
        { env = "HERMES_LANGFUSE_SECRET_KEY"; secret = "langfuse/hermes-erebus/secret-key"; }
        { env = "OPENROUTER_API_KEY"; secret = "hermes-mitmproxy/llm-providers/openrouter/api-key"; }
        { env = "GITHUB_TOKEN"; secret = "hermes-mitmproxy/github/pat-hermes-full"; }
      ];

      # The default profile additionally carries the Webapp/basic-auth
      # credentials (the env var names remain HERMES_DASHBOARD_* upstream).
      # apiEnabled = false (2026-11-13): nothing calls the OpenAI-compatible
      # listener on 8642, and the platform enables itself from the environment
      # alone, so the template no longer renders it at all.
      defaultSecretEnv = commonSecretEnv ++ [
        { env = "HERMES_DASHBOARD_BASIC_AUTH_PASSWORD_HASH"; secret = "hermes/dashboard-basic-auth-hash"; }
        { env = "HERMES_DASHBOARD_BASIC_AUTH_SECRET"; secret = "hermes/dashboard-basic-auth-secret"; }
      ];

      # Non-secret settings that every consumer of the env file expects. They
      # live here (not only in serviceConfig.Environment) because the webui
      # loads the same file as a different service.
      commonLiteralEnv = apiPort: apiEnabled: if apiEnabled then [
        "API_SERVER_ENABLED=true"
        "API_SERVER_HOST=0.0.0.0"
        "API_SERVER_PORT=${toString apiPort}"
        "HERMES_LANGFUSE_BASE_URL=https://cloud.langfuse.com"
      ] else [
        # Messaging-only profile: no listener. Until 2026-11-13 salem inherited
        # API_SERVER_ENABLED=true from the default profile's env file and bound
        # 0.0.0.0:8643/8644 that nothing ever called.
        "API_SERVER_ENABLED=false"
        "HERMES_LANGFUSE_BASE_URL=https://cloud.langfuse.com"
      ];

      # The exact non-placeholder lines a template is permitted to contain.
      # Deliberately NOT derived from commonLiteralEnv: an allow-list built from
      # the same binding it validates would approve anything added there —
      # including a secret, which is the one thing this guard exists to stop.
      # Adding a legitimate new literal therefore means two edits, and that
      # duplication is the point: it is an independent statement of intent.
      permittedLiteralLines = [
        "API_SERVER_ENABLED=true"
        "API_SERVER_ENABLED=false"
        "API_SERVER_HOST=0.0.0.0"
        "API_SERVER_PORT=8642"
        "API_SERVER_PORT=8643"
        "HERMES_LANGFUSE_BASE_URL=https://cloud.langfuse.com"
        "HERMES_DASHBOARD_BASIC_AUTH_USERNAME=likivik"
      ];

      # Telegram ownership: ONE bot token per fleet, owned by serenity's default
      # profile. Whitelist, not blacklist: a host added to the fleet must be
      # telegramless until someone opts it in, because the failure mode is
      # silent — two pollers on one token, and Telegram kills one of them
      # (2026-11-24: erebus hijacked serenity's getUpdates queue, see #158).
      # Hosts absent from this list render no TELEGRAM_BOT_TOKEN at all — the
      # adapter then cannot enable itself from the environment (a disabled
      # platform flag is not enough: the env key alone re-enables the adapter).
      telegramHosts = [ "serenity" ];

      mkSopsTemplate = { botTokenSecret, apiKeySecret, apiPort, secretEnv, owner ? "hermes", apiEnabled ? true, extraLiterals ? [ ] }:
        let
          telegramHere = builtins.elem config.networking.hostName telegramHosts;
          tokenDeclared = builtins.hasAttr botTokenSecret config.sops.placeholder;
        in
        {
          # Kept as a plain `if` around the whole content, not an `or (throw …)`
          # inside the placeholder: test_env_shadowing.py finds placeholder rows
          # with a regex that expects the key and the interpolation on ONE line,
          # so a multi-line interpolation silently stops matching it.
          content =
            if telegramHere && !tokenDeclared then
              throw "telegramHosts lists ${config.networking.hostName}, but that host declares no sops secret \"${botTokenSecret}\". Either add sops.secrets.\"${botTokenSecret}\" to the host module, or drop the host from telegramHosts."
            else
              lib.concatStringsSep "\n" (
                # No token line for hosts outside the whitelist — the template
                # must carry NO TELEGRAM_BOT_TOKEN, not an empty one (see #158).
                lib.optionals telegramHere
                  [ "TELEGRAM_BOT_TOKEN=${config.sops.placeholder.${botTokenSecret}}" ]
                ++ map (r: "${r.env}=${config.sops.placeholder.${r.secret}}") secretEnv
                # No listener => no key. Leaving a key behind invites the adapter
                # to enable itself from the environment alone.
                ++ lib.optional apiEnabled "API_SERVER_KEY=${config.sops.placeholder.${apiKeySecret}}"
                ++ commonLiteralEnv apiPort apiEnabled
                ++ extraLiterals
              ) + "\n";
          inherit owner;
          mode = "0600";
        };

      # Template name -> rendered path. `/run/secrets/rendered/<name>`, inside
      # /run/secrets/ so the smoke gate's path discovery picks it up like any
      # other secret (sops-install-secrets MkdirAll's the parent).
      sopsTemplates = {
        "hermes/sops-env" = mkSopsTemplate {
          botTokenSecret = "hermes/telegram-bot-token";
          apiKeySecret = "hermes/api-server-key";
          apiPort = 8642;
          apiEnabled = false;
          secretEnv = defaultSecretEnv;
          extraLiterals = [ "HERMES_DASHBOARD_BASIC_AUTH_USERNAME=likivik" ];
        };
      } // lib.listToAttrs (map (p:
        lib.nameValuePair "hermes/${p.name}-sops-env" (mkSopsTemplate {
          inherit (p) botTokenSecret apiKeySecret apiPort;
          owner = p.user or "hermes";
          apiEnabled = p.apiEnabled or true;
          secretEnv = commonSecretEnv;
        })
      ) extraHermesProfiles);

      envFileFor = name: config.sops.templates.${name}.path;

      # Per-profile gateways. 0.23.1's model: the host gateway multiplexes every
      # profile of its OS user; a profile that wants its own unit either gets its
      # own OS user (the supported isolation boundary — see salem) or has
      # `gateway.standalone: true` set imperatively via `hermes config set`.
      # nix no longer writes that key: runtime config is managed by hand.
      # See hermes_cli/profiles.py:profile_is_standalone + profiles_to_serve.

      # `hermes-gateway-<name>` is a per-profile gateway that uses the
      # rendered env from the corresponding sops template (placed on disk by
      # sops-install-secrets.service). Both ordering lines below are mandatory:
      #   * sops-install-secrets.service — the rendered EnvironmentFile this
      #     unit reads does not exist before that service completes. Without
      #     this, the unit starts in parallel and exits on a missing env file
      #     (2026-10-15 14:02:41 incident). Restart=always masked it; the
      #     ordering stops the mask instead.
      #   * hermes-gateway.service — the default-profile gateway. Salem runs
      #     with `gateway.standalone: true` and refuses to start while
      #     another gateway owns the host socket but has not yet published
      #     its served-set (CLI exit 75/TEMPFAIL). Waiting for the default
      #     gateway removes the race, so the retry chain (typically 3-4
      #     cycles at RestartSec=5) collapses to one start.
      extraGatewayUnits = lib.listToAttrs (map (p:
        lib.nameValuePair "hermes-gateway-${p.name}" {
          description = "Hermes Agent Gateway (${p.name})";
          # A profile with its own OS user is served by that user's systemd
          # manager, so ordering against hermes-gateway.service — a unit of a
          # different manager — would be silently ignored anyway.
          after = [
            "network-online.target"
            "sops-install-secrets.service"
          ] ++ lib.optional ((p.user or "hermes") == "hermes") "hermes-gateway.service";
          wants = [
            "network-online.target"
            "sops-install-secrets.service"
          ] ++ lib.optional ((p.user or "hermes") == "hermes") "hermes-gateway.service";
          wantedBy = [ "default.target" ];
          unitConfig.ConditionUser = p.user or "hermes";
          serviceConfig = {
            Restart = "always";
            # Same cold-reconcile race as the default gateway's unit.
            TimeoutStartSec = "420";
            RestartSec = 5;
            Environment = [
              "HERMES_HOME=${p.home}"
              "HERMES_PROFILE=${p.name}"
              "NO_PROXY=127.0.0.1,localhost"
              "WHATSAPP_ENABLED=false"
              "WHATSAPP_MODE=self-chat"
              "HERMES_BUNDLED_SKILLS=${hermes-pkg}/share/hermes-agent/skills"
              "HERMES_BUNDLED_PLUGINS=${hermes-pkg}/share/hermes-agent/plugins"
              "HERMES_BUNDLED_LOCALES=${hermes-pkg}/share/hermes-agent/locales"
              "HERMES_OPTIONAL_MCPS=${hermes-pkg}/share/hermes-agent/optional-mcps"
              "HERMES_LAZY_INSTALL_TARGET=${p.home}/lazy-packages"
            ];
            # Same reason as the default gateway's pre-steps: reconcile PM before
            # the process exists (the env is never swapped under a live
            # gateway), and swap in a staged compact DB for this profile's home.
            # Both are non-fatal on purpose.
            ExecStartPre = [
              (pkgs.writeShellScript "hermes-pm-reconcile-${p.name}" ''
                ${pkgs.coreutils}/bin/timeout 300 ${hermes-pkg}/bin/hermes pm install \
                  || echo "pm reconcile failed (non-fatal); starting the gateway anyway"
              '')
              (pkgs.writeShellScript "hermes-db-swap-${p.name}" ''
                set -euo pipefail
                DB=${p.home}/state.db
                NEW=${p.home}/state.db.new
                OLD=${p.home}/state.db.pre-vacuum
                [ -s "$NEW" ] || exit 0
                check() {
                  ${pkgs.python3}/bin/python3 - "$1" <<'PY'
                import sqlite3, sys
                con = sqlite3.connect("file:" + sys.argv[1] + "?mode=ro", uri=True)
                print(con.execute("PRAGMA quick_check").fetchone()[0])
                PY
                }
                res=$(check "$NEW")
                [ "$res" = "ok" ] || { echo "staged db failed quick_check: $res"; exit 1; }
                mv -f "$DB" "$OLD"
                mv -f "$NEW" "$DB"
                rm -f "$DB-wal" "$DB-shm"
                rm -f "$OLD"
              '')
            ];
            ExecStart = "${hermes-pkg}/bin/hermes gateway run";
            # A profile with its own OS user must NOT load the default profile's
            # env file. That inheritance is what silently gave salem
            # API_SERVER_ENABLED=true and bound 0.0.0.0:8643 until 2026-11-13.
            EnvironmentFile =
              lib.optionals ((p.user or "hermes") == "hermes") [ "/run/secrets/hermes/env" ]
              ++ [ (envFileFor "hermes/${p.name}-sops-env") ];
          };
        }
      ) extraHermesProfiles);
    in lib.mkMerge [
      # Gate by host, the same idiom nc-rag uses for its host-specific units:
      # serenity already runs an identical bge-m3 embedder for nc-rag (same
      # model, same port, CUDA), so the agent's copy is skipped there instead
      # of colliding on :8081 and pulling a second copy of the weights.
      (lib.mkIf (config.networking.hostName != "serenity") llamaConfigRaw)
      playwrightConfig
      (lib.mkIf (extraHermesProfiles != []) {
        systemd.user.services = extraGatewayUnits;
      })
      {
        users.groups.hermes = { };
        users.users.hermes = {
          isSystemUser = true;
          group = "hermes";
          home = "/var/lib/hermes";
          createHome = true;
          shell = pkgs.bash;
          subUidRanges = [{ startUid = 165536; count = 65536; }];
          subGidRanges = [{ startGid = 165536; count = 65536; }];
          # nix-maid declares maid-activation.service host-wide, so *every* user gets
          # the unit, while system.build.all-maid only links a bundle for users whose
          # `maid` is non-null (nix-maid: maidUsers = filterAttrs (... maid != null)).
          # The unit hardcodes $all-maid/nix-maid-$USER/bin/activate, so for a user
          # with no maid config it execs a path that was never built -> exit 127.
          # An empty config is all it takes: the bundle exists, and the unit becomes
          # a no-op. (Not a class question - hermes isn't a den user.)
          maid = { };
        };

        # Salem runs as her own OS user (2026-11-13). Separate UID means separate
        # $HOME, separate credentials and separate gateway lock scope — the
        # granularity Hermes's own rendezvous code assumes. `maid = { }` for the
        # same reason as above: nix-maid ships the unit to every user host-wide.
        users.groups.salem = lib.mkIf salemOnHost { };
        users.users.salem = lib.mkIf salemOnHost {
          isSystemUser = true;
          group = "salem";
          home = "/var/lib/salem";
          createHome = true;
          shell = pkgs.bash;
          # Her gateway is a user unit; without linger it dies with her last
          # session (the hermes user gets the same via tmpfiles below).
          linger = true;
        };

        # Bitwarden CLI sits here so the agent's vault can use it as a login
        # source: agent/vault_backends/bitwarden.py shells out to `bw` via
        # shutil.which, and items are fillable only on the origin saved in the
        # item. Opt out of a detected manager with vault.bitwarden.enabled.
        environment.systemPackages = [ hermes-pkg pkgs.bitwarden-cli ];
        # The agent downloads its own toolchain (node, npm, pnpm, ripgrep,
        # python, chromium) into ~/.hermes/tools and verifies each by running
        # it. Those are generic-Linux ELF with interpreter
        # /lib64/ld-linux-x86-64.so.2, so on NixOS they exit 127 ("Could not
        # start dynamically linked executable") unless nix-ld provides that
        # path — the install then rolls back and every node/npx MCP server
        # parks. No library list is needed: nixpkgs merges its baseLibraries
        # (zlib, zstd, gcc, curl, openssl, attr, libssh, bzip2, libxml2, acl,
        # libsodium, util-linux, xz, systemd) whenever nix-ld is enabled, and
        # node's DT_NEEDED (libstdc++, libgcc_s, libatomic) is covered by
        # stdenv.cc.cc. This used to be inherited by accident from the dev
        # aspects (omp/opencode), which is why serenity worked and erebus did
        # not — declare it here, where the dependency lives.
        programs.nix-ld.enable = true;
        # Make the expected agent version machine-readable so the VM smoke probe
        # cannot drift from it (it used to hardcode the tag and broke on every
        # bump). Single source of truth: hermesVersion above.
        environment.etc."hermes-expected-version".text = "${hermesVersion}\n";

        # Hermes managed-scope overlay for the default gateway only. The
        # gateway serves the Webapp on the retired dashboard address; salem's
        # gateway must not read this (global /etc/hermes would enable a second
        # listener on the same port), hence HERMES_MANAGED_DIR in its unit.
        environment.etc."hermes/default/config.yaml".text = ''
          webapp:
            enabled: true
            host: 127.0.0.1
            port: 9119
            public_url: https://serenity.oryx-galaxy.ts.net:8443
        '';

        # Secrets reach every unit as a rendered env file, never as a
        # hand-written one. See the sopsTemplates block above for why.
        sops.templates = sopsTemplates;

        # A literal secret typed into a template would land in the
        # world-readable Nix store, because template content is written there as
        # a plain file (only the placeholders are inert). Only placeholders and
        # the explicitly allow-listed non-secret settings may appear; anything
        # else fails the build rather than leaking.
        assertions = [
          {
            assertion = lib.all
              (t:
                lib.all
                  (l:
                    lib.hasInfix "PLACEHOLDER>" l
                    || lib.elem l permittedLiteralLines)
                  (lib.filter (l: l != "") (lib.splitString "\n" t.content)))
              (lib.attrValues sopsTemplates);
            message = ''
              A sops.templates entry in the hermes-agent aspect has a line that
              is neither a sops placeholder nor an allow-listed setting.
              Template content is written to the world-readable Nix store, so a
              literal secret there is a leak. Add a
              `{ env = "..."; secret = "..."; }` row to commonSecretEnv (or
              defaultSecretEnv) instead of typing the value.
            '';
          }
        ];

        # The retired dashboard unit is gone: the gateway's Webapp owns 9119.
        # Gateway as a real NixOS-managed user unit. Replaces the old imperative
        # `hermes gateway install` dance, which silently broke on every boot:
        # boot-time activation runs before PAM/sudo-as-user works, so the
        # sudo -u hermes calls failed, but the preceding rm -f still deleted
        # the only copy of the unit file → not-found after every reboot.
        systemd.user.services.hermes-gateway = {
          description = "Hermes Agent Gateway - Messaging Platform Integration";
          # Order against sops-install-secrets.service: this unit's
          # EnvironmentFile is a sops.templates render, populated by
          # sops-install-secrets.service. Without this directive, the user
          # unit starts in parallel with that service and exits on
          # "Failed to load environment files" (cf. 2026-10-15 14:02:41
          # incident). Restart=always masked the race; the ordering stops the
          # mask instead.
          after = [
            "network-online.target"
            "sops-install-secrets.service"
          ];
          wants = [
            "network-online.target"
            "sops-install-secrets.service"
          ];
          wantedBy = [ "default.target" ];

          unitConfig.ConditionUser = "hermes";

          serviceConfig = {
            Restart = "always";
            # Same cold-reconcile race as the default gateway's unit.
            TimeoutStartSec = "420";
            RestartSec = 5;
            Environment = [
              "HERMES_HOME=/var/lib/hermes/.hermes"
              "HERMES_MANAGED_DIR=/etc/hermes/default"
              "NO_PROXY=127.0.0.1,localhost"
              "WHATSAPP_ENABLED=false"
              "WHATSAPP_MODE=self-chat"
              # Default profile's gateway API listener — own port (8642),
              # key comes from the rendered env file (API_SERVER_KEY). Extra
              # profiles get their own ports the same way (8643, ...).
              "API_SERVER_ENABLED=true"
              "API_SERVER_HOST=0.0.0.0"
              "API_SERVER_PORT=8642"
              "HERMES_BUNDLED_SKILLS=${hermes-pkg}/share/hermes-agent/skills"
              "HERMES_BUNDLED_PLUGINS=${hermes-pkg}/share/hermes-agent/plugins"
              "HERMES_BUNDLED_LOCALES=${hermes-pkg}/share/hermes-agent/locales"
              "HERMES_OPTIONAL_MCPS=${hermes-pkg}/share/hermes-agent/optional-mcps"
              "HERMES_LAZY_INSTALL_TARGET=/var/lib/hermes/.hermes/lazy-packages"
            ];
            # Swap in a pre-built compact DB (if staged) before opening it:
            # ExecStartPre runs with no live writers, so no service juggling.
            ExecStartPre = [
              # Reconcile PM dependencies BEFORE the gateway process exists.
              # Done in-process, uv replaces the environment directory under the
              # live gateway: measured 2026-11-13 13:28 on serenity, the install
              # finished 13:28:05 and Telegram still failed at 13:28:25 because
              # the process kept importing the replaced env — the platform was
              # dropped for the whole process lifetime while the unit stayed
              # green. A child process leaves the gateway a settled env; when the
              # stamp already matches this is a no-op (8 s measured).
              # Deliberately non-fatal: an offline or PyPI-less boot must still
              # start the agent.
              (pkgs.writeShellScript "hermes-pm-reconcile" ''
                ${pkgs.coreutils}/bin/timeout 300 ${hermes-pkg}/bin/hermes pm install \
                  || echo "pm reconcile failed (non-fatal); starting the gateway anyway"
              '')
              (pkgs.writeShellScript "hermes-db-swap" ''
              set -euo pipefail
              DB=/var/lib/hermes/.hermes/state.db
              NEW=/var/lib/hermes/.hermes/state.db.new
              OLD=/var/lib/hermes/.hermes/state.db.pre-vacuum
              [ -s "$NEW" ] || exit 0
              check() {
                ${pkgs.python3}/bin/python3 - "$1" <<'PY'
              import sqlite3, sys
              con = sqlite3.connect("file:" + sys.argv[1] + "?mode=ro", uri=True)
              print(con.execute("PRAGMA quick_check").fetchone()[0])
              PY
              }
              res=$(check "$NEW")
              [ "$res" = "ok" ] || { echo "staged db failed quick_check: $res"; exit 1; }
              mv -f "$DB" "$OLD"
              mv -f "$NEW" "$DB"
              rm -f "$DB-wal" "$DB-shm"
              res=$(check "$DB")
              [ "$res" = "ok" ] || { echo "swapped db failed quick_check: $res"; mv -f "$OLD" "$DB"; exit 1; }
              rm -f "$OLD"
              echo "swapped; db bytes=$(stat -c %s "$DB")"
              '')
            ];
            ExecStart = "${hermes-pkg}/bin/hermes gateway run";
            EnvironmentFile = [
              "/run/secrets/hermes/env"
              (envFileFor "hermes/sops-env")
            ];
          };
        };

        # Post-boot / post-switch proof that Telegram actually works, using the
        # REAL token and the REAL egress path. `systemctl is-active
        # hermes-gateway` proves neither: the adapter reconnects while the unit
        # stays green (2026-10-28: ConnectTimeout on 149.154.166.110, DoH
        # discovery timed out, "home-channel startup notification failed:
        # send_path_degraded" - and nothing failed), and a stale mitmproxy CA in
        # the process environment stalls every connect silently.
        #
        # getMe, never getUpdates: getUpdates would consume the updates the live
        # poller needs.
        #
        # A guest cannot make this check - no exit node, dummy secret values - so
        # it is skipped by the session key the VM smoke installs.
        systemd.user.services."hermes-telegram-egress-check" = {
          description = "Hermes: Telegram egress + bot token check (getMe)";
          after = [
            "network-online.target"
            "sops-install-secrets.service"
            "hermes-gateway.service"
          ];
          wants = [
            "network-online.target"
            "sops-install-secrets.service"
          ];
          wantedBy = [ "default.target" ];
          # NOT restartTriggers = [ config.system.build.toplevel ]: that forces
          # the whole toplevel to be evaluated from inside a unit definition,
          # and the fleet-wide `nix eval` CI job went from 3m32s to >45m and was
          # cancelled. The deploy step starts this unit explicitly instead:
          #   systemctl --user start hermes-telegram-egress-check
          unitConfig = {
            ConditionUser = "hermes";
            ConditionPathExists = "!/run/smoke-age-key.txt";
          };
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            TimeoutStartSec = "240";
            EnvironmentFile = [
              "/run/secrets/hermes/env"
              (envFileFor "hermes/sops-env")
            ];
            ExecStart = pkgs.writeShellScript "hermes-telegram-egress-check" ''
              set -uo pipefail
              fail() { echo "$1"; exit 1; }
              [ -n "''${TELEGRAM_BOT_TOKEN:-}" ] || fail "TELEGRAM_EGRESS_NO_TOKEN: rendered env has no TELEGRAM_BOT_TOKEN"

              # The tailscale exit node comes up asynchronously after boot and
              # flaps afterwards, so retry instead of declaring a deploy dead on
              # the first timeout.
              code=""
              for i in 1 2 3 4 5; do
                code=$(${pkgs.curl}/bin/curl -sS --max-time 20 -o /dev/null \
                  -w '%{http_code}' \
                  "https://api.telegram.org/bot$TELEGRAM_BOT_TOKEN/getMe" 2>/dev/null)
                [ "$code" = "200" ] && break
                echo "attempt $i: http=$code, retrying in 10s"
                sleep 10
              done
              [ "$code" = "200" ] || fail "TELEGRAM_EGRESS_FAIL: getMe http=$code (token, DNS, TLS, CA or exit node)"

              # The RUNNING gateway must not carry a mitmproxy proxy/CA: that
              # combination stalls every adapter connect while the unit stays
              # active (the 2026-10-14 class hermes-agent.nix:454 cleans up).
              pid=$(${pkgs.procps}/bin/pgrep -u hermes -f 'hermes gateway run' | ${pkgs.coreutils}/bin/head -1)
              if [ -n "''${pid:-}" ] && [ -r "/proc/$pid/environ" ]; then
                if ${pkgs.coreutils}/bin/tr '\0' '\n' < "/proc/$pid/environ" \
                  | ${pkgs.gnugrep}/bin/grep -qE '^(HTTPS_PROXY|https_proxy|SSL_CERT_FILE|REQUESTS_CA_BUNDLE)=.*mitm'; then
                  fail "TELEGRAM_GATEWAY_STALE_CA: gateway pid $pid holds a mitmproxy proxy/CA env"
                fi
                echo "gateway pid $pid: proxy/CA env clean"
              else
                echo "TELEGRAM_EGRESS_NO_GATEWAY_PID: gateway process not running yet"
              fi
              echo "TELEGRAM_EGRESS_OK"
            '';
          };
        };

        # Boot-safe one-time migration cleanup: purge remnants of the
        # hermes-CLI-managed gateway unit so they can't shadow or dangle
        # alongside the NixOS-managed one above. Pure filesystem ops (root),
        # no sudo/PAM — safe during boot-time activation.
        # No ordering against secret provisioning: this only removes stale unit
        # files and never reads a secret. It used to depend on `setupSecrets`
        # conditionally, which went dead the moment serenity moved to
        # sops.useSystemdActivation = true — that activation script no longer
        # exists, so the dep silently evaluated to []. Removed rather than left
        # as a line that looks like it orders against secrets but cannot.
        system.activationScripts."hermes-unit-cleanup" = ''
          rm -f /var/lib/hermes/.config/systemd/user/default.target.wants/hermes-gateway.service
          rm -f /var/lib/hermes/.config/systemd/user/hermes-agent.service
          rm -f /var/lib/hermes/.config/systemd/user/hermes-dashboard.service
          rm -rf /var/lib/hermes/.config/systemd/user/hermes-gateway.service.d
          rm -f /var/lib/hermes/.config/systemd/user/hermes-gateway.service
          rm -f /var/lib/hermes/.hermes/.managed
          # The env file is rendered by sops-nix into /run/secrets/rendered/ now.
          # The old hand-written copies are unmanaged leftovers: plaintext
          # secrets in the agent's home that nothing regenerates. Drop them.
          rm -f /var/lib/hermes/.hermes/sops-env
          rm -f /var/lib/hermes/.hermes/profiles/*/sops-env
          chown -R hermes:hermes /var/lib/hermes/.config/systemd
        '';

        system.activationScripts."hermes-seed" = lib.stringAfter [ "hermes-unit-cleanup" ] ''
          mkdir -p /var/lib/hermes/{.hermes,workspace}
          chown hermes:hermes /var/lib/hermes /var/lib/hermes/.hermes /var/lib/hermes/workspace
          chmod 2770 /var/lib/hermes /var/lib/hermes/.hermes /var/lib/hermes/workspace
          for _subdir in cron sessions logs memories plugins lazy-packages; do
            mkdir -p "/var/lib/hermes/.hermes/$_subdir"
            chown hermes:hermes "/var/lib/hermes/.hermes/$_subdir"
            chmod 2770 "/var/lib/hermes/.hermes/$_subdir"
          done
          mkdir -p /var/lib/hermes/.config/git
          cat > /var/lib/hermes/.config/git/config << 'GITEOF'
[fetch]
  prune = true
GITEOF
          chown -R hermes:hermes /var/lib/hermes/.config

          # podman system migrate re-execs the rootless runtime after podman
          # upgrades; per-boot is the safe idiom (audited 2026-11-13, kept:
          # it is the documented step for runtime changes, not 0.21-era cruft).
          ${pkgs.sudo}/bin/sudo -u hermes XDG_RUNTIME_DIR=/run/user/$(id -u hermes) ${pkgs.podman}/bin/podman system migrate || true
        '';

        # Declarative plugin sources (upstream moduleCommon.nix pattern): old
        # nix-managed-* symlinks are dropped first, so a plugin removed from the
        # list disappears; user-installed plugin dirs are left alone (delete the
        # imperative copy when moving a plugin here, or Hermes sees the name twice).
        system.activationScripts."hermes-plugins" = lib.stringAfter [ "hermes-seed" ] ''
          find /var/lib/hermes/.hermes/plugins -maxdepth 1 -type l -name 'nix-managed-*' -delete 2>/dev/null || true
          ${lib.concatMapStringsSep "\n" (plugin: ''
            if [ ! -f ${plugin}/plugin.yaml ]; then
              echo "hermes-agent: ERROR extraPlugins entry '${plugin}' has no plugin.yaml" >&2
              exit 1
            fi
            ln -sfn ${plugin} /var/lib/hermes/.hermes/plugins/nix-managed-${lib.getName plugin}
          '') extraPlugins}
        '';

        system.activationScripts."hermes-profile-env" = lib.stringAfter [ "hermes-seed" ] ''
          PROFILE="/var/lib/hermes/.profile"
          touch "$PROFILE"
          chown hermes:hermes "$PROFILE"
          chmod 0600 "$PROFILE"
          if ${pkgs.gnugrep}/bin/grep -q "hermes-mitmproxy" "$PROFILE"; then
            # Strip the (now-removed) mitmproxy proxy exports from a previous deploy
            ${pkgs.gnused}/bin/sed -i '/hermes-mitmproxy/d; /HTTPS_PROXY/d; /SSL_CERT_FILE/d; /REQUESTS_CA_BUNDLE/d' "$PROFILE"
            chown hermes:hermes "$PROFILE"
          fi
        '';


        # Salem's workspace (her terminal.cwd target). The one-shot home
        # migration that used to live here ran exactly once on 2026-11-13 and
        # is gone; her home is now just state.
        system.activationScripts."hermes-salem-workspace" = lib.mkIf salemOnHost ''
          mkdir -p /var/lib/salem/workspace
          chown salem:salem /var/lib/salem /var/lib/salem/workspace
          chmod 2770 /var/lib/salem /var/lib/salem/workspace 2>/dev/null || true
        '';

        # Salem profile backups (2026-11-13). Daily sqlite dumps (~25 MB) are
        # the consistent, restorable core; full profile tars (191 MB) only
        # weekly and monthly. Retention 14/6/3. Offsite goes to poweredge under
        # the forgejo-backup key — that remote account is path-restricted to
        # /tank/backups/serenity/forgejo/, so the destination lives inside it.
        systemd.services.hermes-salem-backup = lib.mkIf salemOnHost {
          description = "Backup salem's hermes profile (daily DBs, weekly/monthly full tar)";
          wants = [ "network-online.target" ];
          after = [ "network-online.target" ];
          serviceConfig.Type = "oneshot";
          path = with pkgs; [ sqlite rsync gnutar coreutils sudo ];
          script = ''
            B=/var/backup/hermes-salem
            D=$B/daily; W=$B/weekly; M=$B/monthly
            mkdir -p "$D" "$W" "$M"
            TS=$(date +%Y%m%d-%H%M)
            H=/var/lib/salem/.hermes
            # sqlite .backup is safe against a live gateway (WAL-consistent).
            sqlite3 "$H/state.db" ".backup '$D/salem-state-$TS.db'"
            if [ -f "$H/executions.db" ]; then
              sqlite3 "$H/executions.db" ".backup '$D/salem-executions-$TS.db'"
            fi
            if [ "$(date +%u)" = "7" ]; then
              tar czf "$W/salem-profile-$TS.tar.gz" -C /var/lib/salem .hermes
            fi
            if [ "$(date +%d)" = "01" ]; then
              tar czf "$M/salem-profile-$TS.tar.gz" -C /var/lib/salem .hermes
            fi
            # Retention: keep newest 14 dailies / 6 weeklies / 3 monthlies.
            ls -t "$D" 2>/dev/null | tail -n +15 | while read -r f; do rm -f "$D/$f"; done
            ls -t "$W" 2>/dev/null | tail -n +7  | while read -r f; do rm -f "$W/$f"; done
            ls -t "$M" 2>/dev/null | tail -n +4  | while read -r f; do rm -f "$M/$f"; done
            # The offsite leg runs as forgejo (its key is 0600 forgejo-only).
            chgrp -R forgejo "$B" || true
            chmod -R g+rX "$B" || true
            R="ssh -o BatchMode=yes -o IdentitiesOnly=yes -i /var/lib/forgejo/.ssh/id_forgejo_backup"
            RHOST=forgejo-backup@poweredge.oryx-galaxy.ts.net
            RT=/tank/backups/serenity/forgejo/salem
            for pair in "$D:daily" "$W:weekly" "$M:monthly"; do
              src="''${pair%%:*}"; sub="''${pair##*:}"
              sudo -u forgejo rsync -az --delete -e "$R" "$src/" "$RHOST:$RT/$sub/" \
                || echo "offsite $sub rsync failed (local copy is intact)"
            done
          '';
        };
        systemd.timers.hermes-salem-backup = lib.mkIf salemOnHost {
          wantedBy = [ "timers.target" ];
          timerConfig = {
            OnCalendar = "*-*-* 04:30:00";
            Persistent = true;
            RandomizedDelaySec = "20min";
          };
        };

        # nix-maid ships maid-activation.service to every user manager and has no
        # per-user opt-out (verified against nix-maid 13d29ccd: the unit
        # hardcodes all-maid/nix-maid-$USER/activate; the only lever upstream
        # offers is sharedModulesForAllUsers, which applies maid to everyone).
        # A user with `maid = null` has no bundle, so the unit would exec a path
        # that was never built and exit 127. Conditions AND, so the negations
        # compose; add a user here when a new profile goes maid-less.
        systemd.user.services.maid-activation.unitConfig.ConditionUser =
          map (u: "!${u}") [ "salem" ];

        systemd.tmpfiles.rules = [
          "f /var/lib/systemd/linger/hermes 0644 root root - -"
        ];
      }
    ];
  };
}
