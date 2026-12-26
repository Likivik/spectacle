# Peripherals
{ den, inputs, ... }:

{
  flake-file.inputs = {
    torrserver.url = "github:YouROK/TorrServer";
  };

  den.aspects.torrserver = {
    # TODO: make user management dynamic instead of hardcoding likivik+watcher
    # (user block causes Den to evaluate nixos block per-user, duplicating
    #  option declarations from the torrserver flake module import)
    #
    # gst build: Lampa (webOS) plays MKV HEVC only through the /gst HLS
    # endpoints. The nixpkgs build compiled GStreamer out (built_in=false), so
    # the MatriX gst release binary is used instead (./gst-package.nix) with
    # GStreamer 1.28 plugins on the service PATH.
    nixos =
      { config, pkgs, lib, ... }:
      let
        gstPlugins = with pkgs.gst_all_1; [
          gstreamer
          gst-plugins-base
          gst-plugins-good
          gst-plugins-bad
          gst-plugins-ugly
          gst-libav
        ];
      in
      {
        imports = [ inputs.torrserver.nixosModules.default ];
        services.torrserver = {
          enable = true;
          package = pkgs.callPackage ../../../../pkgs/torrserver-gst { };
          port = 8090;
          user = "hermes";
          group = "hermes";
          dataDir = "/Storage/torrserve/ts";
          logDir = "/Storage/torrserve/log";
          maxCacheSize = "1GB";
          # NOTE: the flake module declares enableDLNA but never passes it to
          # ExecStart (checked in nixos.nix) — DLNA lives in settings.json and
          # minidlna serves the finished downloads anyway.
          enableDLNA = false;
        };

        systemd.services.torrserver = {
          # The gst binary shells out to gst-launch-1.0 (gstreamer) and
          # gst-discoverer-1.0 (gst-plugins-base) — both must be on PATH.
          # ffprobe (ffmpeg) lets it probe codecs without the gst fallback.
          path = gstPlugins ++ [ pkgs.ffmpeg ];
          environment = {
            GST_PLUGIN_SYSTEM_PATH_1_0 = lib.makeSearchPathOutput "lib" "lib/gstreamer-1.0" gstPlugins;
            # The binary dlopens gstreamer/glib at runtime; nixpkgs sets no
            # RPATH for those, so the loader must be told where they live.
            LD_LIBRARY_PATH = lib.makeLibraryPath (gstPlugins ++ [ pkgs.glib ]);
          };
          # Seed settings.json once (never clobber: TorrServe rewrites it
          # itself afterwards). tmpfiles' C rule is skipped by systemd for
          # paths under /Storage (unsafe ownership transition).
          preStart = ''
            if [ ! -e /Storage/torrserve/ts/settings.json ]; then
              install -m 0640 -o hermes -g hermes ${./settings.json} /Storage/torrserve/ts/settings.json
            fi
          '';
          # Module default is 512 — the hermes user runs the agent, browsers and
          # playwright (thousands of threads), so exec fails with EAGAIN.
          serviceConfig.LimitNPROC = lib.mkForce 8192;
        };

        systemd.tmpfiles.rules = [
          "d /Storage/torrserve 0750 hermes hermes - -"
          "d /Storage/torrserve/ts 0750 hermes hermes - -"
        ];

        # Lampa (bylampa.online) sends Referer/Origin with its own host; TorrServe's
        # WAF hard-blocks that host (defaultBlockedReferers in web/waf/referer.go,
        # not configurable) and answers 403. This proxy strips those headers so
        # Lampa reaches TorrServe on :8091.
        services.nginx = {
          enable = true;
          virtualHosts."torrserve-lampa" = {
            listen = [
              {
                addr = "0.0.0.0";
                port = 8091;
              }
            ];
            locations."/" = {
              proxyPass = "http://127.0.0.1:8090";
              extraConfig = ''
                proxy_set_header Host $host;
                proxy_set_header Referer "";
                proxy_set_header Origin "";
                proxy_set_header X-Lampa-Origin "";
                proxy_http_version 1.1;
                proxy_buffering off;
                proxy_read_timeout 600s;
                client_max_body_size 100m;
              '';
            };
          };
        };
      };
  };
}
