# qBittorrent (linuxserver image) — torrent downloads to /Storage/qbittorrent.
#
# WebUI 8085 (8080/8081/8082 are taken on serenity), torrenting 6881.
# /Storage/qbittorrent/downloads is the folder minidlna serves to the TV.
{ den, ... }:

{
  den.aspects.server.qbittorrent = {
    nixos = { config, lib, pkgs, ... }: {
      virtualisation.podman.enable = lib.mkDefault true;

      # Files arrived from the rootless-podman era (uid 166511) and are rewritten
      # by the container as PUID/PGID 976/968 (hermes). One-shot ownership fix;
      # mode is left alone so downloads stay 0755 for minidlna.
      systemd.tmpfiles.rules = [
        "d /Storage/qbittorrent 0755 hermes hermes - -"
        "d /Storage/qbittorrent/config 0755 hermes hermes - -"
        "d /Storage/qbittorrent/downloads 0755 hermes hermes - -"
        "Z /Storage/qbittorrent - hermes hermes - -"
      ];

      virtualisation.oci-containers.containers.qbittorrent = {
        image = "docker.io/linuxserver/qbittorrent@sha256:9bcd82a33cb07a1e22b132f3cc68bb3ac999442da8bed17728d5cf1f4b3eb5af"; # latest 2026-12-24
        autoStart = true;
        ports = [
          "8085:8085"
          "6881:6881"
          "6881:6881/udp"
        ];
        environment = {
          PUID = "976";
          PGID = "968";
          TZ = "Europe/Moscow";
          WEBUI_PORT = "8085";
          TORRENTING_PORT = "6881";
        };
        volumes = [
          "/Storage/qbittorrent/config:/config:Z"
          "/Storage/qbittorrent/downloads:/downloads:Z"
        ];
        extraOptions = [ "--pull=missing" ];
      };
    };
  };
}
