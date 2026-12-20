{ den, inputs, lib, pkgs, ... }:

{
  den.aspects.server.flowplan = {
    nixos = { config, lib, pkgs, ... }: {
      virtualisation.podman.enable = lib.mkDefault true;

      # Flowplan's image runs as uid/gid 1000 by default (PUID/PGID below keep
      # it there), so the bind-mount target must be owned by 1000:1000 — a
      # named system user would get an unpredictable uid and the container
      # could not write /app/data.
      systemd.tmpfiles.rules = [
        "d /var/lib/flowplan 0750 1000 1000 - -"
        "d /var/lib/flowplan/data 0750 1000 1000 - -"
      ];

      # The setup token is generated ON THE HOST, not shipped from sops: no sops
      # identity for this host is reachable from the machine running the deploy,
      # and a literal secret in the Nix store is forbidden. The file is root-only
      # 0400 and survives reboots; delete it once the first account exists.
      virtualisation.oci-containers.containers.flowplan = {
        image = "ghcr.io/yannicschuller/flowplan@sha256:b3aa1314f9d7300371b964a457bca8e986f59c7229803b3135bafb211778eb4c"; # 0.15.0
        autoStart = true;
        environmentFiles = [ "/run/flowplan.env" ];
        environment = {
          FLOWPLAN_DATA_DIR = "/app/data";
          FLOWPLAN_INSTALL_METHOD = "docker-compose";
          PUID = "1000";
          PGID = "1000";
          # Host networking (below) puts the server in the host's namespace, so
          # it must not listen on every interface: the tailnet must reach it only
          # through tailscale serve, which terminates TLS.
          HOSTNAME = "127.0.0.1";
          # Two-way calendar sync with the Nextcloud on this same host. The
          # server address resolves to a tailnet (private) IP, which the CalDAV
          # client refuses by default as an SSRF guard, so private targets are
          # allowed — but only for the one host named below, so the opening stays
          # as narrow as the feature allows.
          FLOWPLAN_CALDAV_SYNC = "on";
          FLOWPLAN_CALDAV_ALLOW_PRIVATE = "true";
          FLOWPLAN_CALDAV_ALLOWED_HOSTS = "poweredge.oryx-galaxy.ts.net";
        };
        volumes = [ "/var/lib/flowplan/data:/app/data:Z" ];
        # Host networking is deliberate: on the podman bridge the container
        # cannot reach the host at all (neither the tailnet address nor the
        # bridge gateway), which makes CalDAV sync with the Nextcloud on this
        # machine impossible. Sharing the host namespace lets it dial the real
        # hostname over https, which Nextcloud already trusts — no firewall
        # opening and no plain-http credentials. The published port goes away
        # with it; tailscale serve points at the app's own port instead.
        extraOptions = [ "--pull=missing" "--network=host" ];
      };

      # preStart runs as root before the container starts: mint the token once,
      # then render the env file the unit feeds to podman as --env-file.
      systemd.services."podman-flowplan".preStart = ''
        set -eu
        token_file=/var/lib/flowplan/setup-token
        if [ ! -s "$token_file" ]; then
          (umask 077; ${pkgs.openssl}/bin/openssl rand -hex 24 > "$token_file")
        fi
        install -m 0400 /dev/null /run/flowplan.env
        printf 'APP_URL=https://poweredge.oryx-galaxy.ts.net:8092\nFLOWPLAN_SETUP_TOKEN=%s\n' \
          "$(cat "$token_file")" > /run/flowplan.env
      '';

      systemd.services."tailscale-serve-flowplan" = {
        description = "Expose Flowplan on the tailnet over HTTPS (tailscale serve)";
        after = [ "tailscaled.service" "tailscaled-autoconnect.service" "multi-user.target" ];
        wants = [ "tailscaled.service" ];
        wantedBy = [ "multi-user.target" ];
        path = with pkgs; [ tailscale coreutils config.system.path ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        script = ''
          tailscale-wait-running
          tailscale serve --bg --https=8092 http://127.0.0.1:3000
        '';
      };

      # Nightly snapshot: SQLite .backup plus a tar of the data dir, 14 days.
      # The DB filename is not fixed across versions, so the glob is deliberate
      # and a miss logs instead of failing the unit.
      systemd.services."flowplan-backup" = {
        description = "Snapshot Flowplan data to /tank/backups";
        serviceConfig.Type = "oneshot";
        path = with pkgs; [ sqlite coreutils gnutar gzip findutils ];
        script = ''
          set -eu
          dst=/tank/backups/poweredge/flowplan
          mkdir -p "$dst"
          stamp=$(${pkgs.coreutils}/bin/date +%F-%H%M)
          found=0
          # The live database is flowplan.sqlite; older/newer builds may use
          # another name, so both extensions are tried. WAL and SHM are skipped
          # because sqlite's own .backup produces a consistent copy.
          for db in /var/lib/flowplan/data/*.sqlite /var/lib/flowplan/data/*.db; do
            [ -e "$db" ] || continue
            case "$db" in *-wal|*-shm) continue ;; esac
            sqlite3 "$db" ".backup '$dst/db-$stamp.sqlite'"
            found=1
          done
          [ "$found" = 1 ] || echo "no sqlite database found" >&2
          tar -C /var/lib/flowplan/data -czf "$dst/files-$stamp.tar.gz" uploads logs 2>/dev/null || true
          find "$dst" -type f -mtime +14 -delete
        '';
      };

      systemd.timers."flowplan-backup" = {
        wantedBy = [ "timers.target" ];
        timerConfig = { OnCalendar = "*-*-* 03:20:00"; Persistent = true; };
      };
    };
  };
}
