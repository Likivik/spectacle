# miniDLNA — serves /Storage/qbittorrent/downloads to the LG TV (webOS «Медиа»).
# Confirmed working on the TV 2026-12-26 (friendly name "Serenity DLNA").
#
# The daemon runs as the unprivileged `minidlna` user; /Storage is 0770
# likivik:users, so the user needs group `users` to traverse it, and the
# downloads dir is 0755 so it can read.
{ den, ... }:

{
  den.aspects.server.minidlna = {
    nixos = { config, lib, pkgs, ... }: {
      services.minidlna = {
        enable = true;
        # The repo firewall (core/firewall.nix) forces global allowedTCPPorts
        # empty; the ports are declared + granted in the host's networkFirewall.
        openFirewall = false;
        settings = {
          friendly_name = "Serenity DLNA";
          media_dir = [ "V,/Storage/qbittorrent/downloads" ];
          port = 8200;
          db_dir = "/var/cache/minidlna";
          # SSDP announce every 15 min (module default is 25 h — the TV would
          # lose the server once its browse cache expires).
          notify_interval = 900;
          inotify = "no";
          root_container = ".";
        };
      };

      users.users.minidlna.extraGroups = [ "users" ];
    };
  };
}
