{ den, inputs, ... }:

{
  # Upstream TriliumNext flake. Pinned by commit, not by tag: a tag re-resolves
  # and silently rewrites flake.lock, so hosts drift (same reason as the
  # hermes-agent input). 43a3cda3 = v0.108.0 + the flake build fix
  # ("build(nix): skip patched macOS-only packages in the flake lockfile",
  # 2026-12-01). The v0.108.0 tag itself cannot build #server: pnpm2nix drops
  # platform-incompatible packages but keeps a (patch_hash=…) snapshot ref,
  # and pnpm crashes on the missing resolution. Re-pin to a release tag
  # (>= 0.108.1) once one carries the fix.
  flake-file.inputs = {
    trilium-notes = {
      url = "github:TriliumNext/Trilium/43a3cda3b05fa128b72ee066cab23669a103bf9b";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  den.aspects.server.trilium = {
    nixos = { config, lib, pkgs, ... }: {
      services.trilium-server = {
        enable = true;
        # Build from upstream's own flake (releases land there on day one);
        # nixpkgs' repackage lags — 0.107.0 is the newest it has.
        package = inputs.trilium-notes.packages.${pkgs.system}.server;
        # Loopback only: the tailnet reaches Trilium exclusively through
        # `tailscale serve` on :8091, which terminates TLS with a real cert.
        host = "127.0.0.1";
        port = 8090;
      };

      # Frontend scripts (render-note calculators) call api.runOnBackend; it is
      # gated behind this option, which the server reads at startup. Set through
      # the environment so it survives config.ini being a store symlink.
      systemd.services.trilium-server.environment = {
        TRILIUM_SECURITY_BACKEND_SCRIPTING_ENABLED = "true";
      };

      systemd.tmpfiles.rules = [
        "d /var/lib/trilium 0750 trilium trilium - -"
      ];
    };
  };
}
