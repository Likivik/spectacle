{ den, inputs, ... }:

{
  # Upstream TriliumNext flake. Pinned by commit, not by tag: a tag re-resolves
  # and silently rewrites flake.lock, so hosts drift (same reason as the
  # hermes-agent input). a485e883 = v0.108.0 (2026-11-29).
  flake-file.inputs = {
    trilium-notes = {
      url = "github:TriliumNext/Trilium/a485e8838530bcbd1c7e750940204255ccbae94d";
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
