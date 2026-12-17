{ den, lib, ... }:

let
  addonId = "ru.cryptopro.nmcades@cryptopro.ru";
in
{
  den.aspects.cprocsp = {

    nixos = { pkgs, config, ... }: let
      cprocspPkg = pkgs.callPackage ../../../../../pkgs/cprocsp { };

      # The package ships config64.ini with @ac_default_prefix@ left
      # unsubstituted and no providers listed, so CryptAcquireContext fails with
      # 0x80090017/0x8009001d and nothing (cpconfig, csptest, the browser plugin)
      # can open a container. This is the vendor template after the prefix
      # substitution and with the GOST providers 75/80/81 baked in, so
      # `cpconfig -defprov` is never needed at runtime. Table format mirrors what
      # `cpconfig -defprov -setdef` writes: cpconfig wants `\\` between the key
      # components and a quote around any name that contains spaces.
      config64 = ../../../../../pkgs/cprocsp/config64.ini;

      # librdrpcsc dlopens the unversioned libpcsclite.so; the module must hand
      # cpconfig the store path explicitly (same trick as the package wrapper).
      libpcsclite = "${lib.getLib pkgs.pcsclite}/lib/libpcsclite.so";

      # Replays the vendor .deb postinst: registers the PC/SC key device and the
      # Rutoken Lite carriers. Without it cpconfig/csptest report "Insert
      # carrier" and the token's containers stay invisible.
      registerMedia = pkgs.writeShellScript "cprocsp-register-media" ''
        exec ${cprocspPkg}/libexec/register-media.sh ${cprocspPkg}/bin/cpconfig ${libpcsclite}
      '';

      # The ini-only half of the same postinsts (apppath for libcades /
      # libpkivalidator / librevprov / libnpcades / libcppkcs11, policy OIDs,
      # revocation provider, PKCS#11 slot). Devices stay in registerMedia.
      registerAll = pkgs.writeShellScript "cprocsp-register" ''
        set -euo pipefail
        ${cprocspPkg}/libexec/register-media.sh ${cprocspPkg}/bin/cpconfig ${libpcsclite}
        ${cprocspPkg}/libexec/register-libs.sh ${cprocspPkg}/bin/cpconfig ${
          lib.optionalString config.services.cprocsp.extraEntropy "--extra-entropy"
        }
      '';

      opensslBin = "${lib.getBin pkgs.openssl}/bin/openssl";

      # CA certificates for the signing chain (see install-trust.sh for which
      # store gets what and why the GOST TLS roots live in mRoot too).
      installTrust = pkgs.writeShellScript "cprocsp-install-trust" ''
        exec ${cprocspPkg}/libexec/install-trust.sh ${cprocspPkg}/bin/certmgr ${cprocspPkg}/share/cprocsp-trust
      '';

      # CRLs expire (8 days for the ФНС list), so the daily timer re-fetches
      # them into mCa. Offline runs skip and keep the previous copy.
      refreshCrl = pkgs.writeShellScript "cprocsp-refresh-crl" ''
        # The sandboxed unit has a minimal PATH: give the script the tools it
        # uses (awk/sed/tr/date from coreutils etc.) explicitly.
        export PATH=${lib.makeBinPath [ pkgs.coreutils pkgs.gnugrep pkgs.gnused pkgs.gawk ]}:$PATH
        exec ${cprocspPkg}/libexec/refresh-crl.sh ${cprocspPkg}/bin/certmgr /var/lib/cprocsp/crl ${opensslBin} ${pkgs.curl}/bin/curl
      '';
    in {
      options.services.cprocsp.extraEntropy = lib.mkEnableOption ''
        the CryptoPro extra entropy sensors (GTK window and text mode). They only
        add an entropy source - CSP falls back to the system RNG without them -
        and a sensor that cannot show its UI can stall key generation, so this
        stays off unless a machine genuinely needs more randomness
      '';

      options.services.cprocsp.crlRefresh = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = ''
          Daily systemd timer that re-fetches the CryptoPro CSP CRLs into the
          mCa store. The ФНС list expires every ~8 days and the chain check
          returns 0x800B010E when it is stale, so this is on by default.
        '';
      };

      config = {
        services.pcscd.enable = true;

        services.udev.extraRules = ''
          SUBSYSTEM=="usb", ATTRS{idVendor}=="0a89", TAG+="uaccess"
        '';

        # pcscd (built with polkit) rejects every non-root PC/SC client with
        # "IsClientAuthorized() ... NOT authorized for action: access_pcsc".
        # Root CLI tools keep working, so the failure only shows up in the
        # browser plugin, which runs as the desktop user.
        security.polkit.extraConfig = ''
          polkit.addRule(function (action, subject) {
            if (
              (action.id === "org.debian.pcsc-lite.access_pcsc" ||
                action.id === "org.debian.pcsc-lite.access_card") &&
              subject.isInGroup("users")
            ) {
              return polkit.Result.YES;
            }
          });
        '';

        environment.sessionVariables = {
          LD_LIBRARY_PATH = [ "/opt/cprocsp/lib/amd64" ];
        };

        environment.systemPackages = [ cprocspPkg ];

        systemd.tmpfiles.rules = [
          "L+ /opt/cprocsp - - - - ${cprocspPkg}/opt/cprocsp"
          # CSP writes its key store and per-user state here. The package ships
          # these dirs read-only inside the store, so they must be recreated
          # writable on the real filesystem. 1777 mirrors the vendor postinst:
          # each desktop user creates their own profile under users/<name>.
          "d /var/opt/cprocsp 0755 root root -"
          "d /var/opt/cprocsp/keys 1777 root root -"
          "d /var/opt/cprocsp/users 1777 root root -"
          "d /var/opt/cprocsp/tmp 1777 root root -"
          # CRL cache written by cprocsp-crl-refresh (one file per issuer).
          "d /var/lib/cprocsp 0755 root root -"
          "d /var/lib/cprocsp/crl 0755 root root -"
          # cpconfig can only register medias into a real file, never into a /etc
          # symlink into the store. C+ re-copies the asset on every boot, so
          # cprocsp-media always replays the registration from a known state.
          "C+ /etc/opt/cprocsp/config64.ini 0644 root root - ${config64}"
        ];

        systemd.services.cprocsp-media = {
          description = "Register CryptoPro media, carriers and libraries";
          wantedBy = [ "multi-user.target" ];
          after = [ "pcscd.service" "cprocsp-license.service" ];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            ExecStart = registerAll;
          };
        };

        # Seed the CSP trust stores from the pinned CA files. Additive only:
        # certmgr cannot remove, so a deleted repo asset stays trusted on an
        # already-installed host (see install-trust.sh for the delete runbook).
        systemd.services.cprocsp-trust = {
          description = "Seed CryptoPro CSP trust stores with CA certificates";
          wantedBy = [ "multi-user.target" ];
          before = [ "cprocsp-media.service" ];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            ExecStart = installTrust;
            NoNewPrivileges = true;
            PrivateTmp = true;
            ProtectSystem = "strict";
            ProtectHome = true;
            ReadWritePaths = [ "/var/opt/cprocsp" ];
          };
        };

        # CRLs expire; the daily timer keeps mCa fresh. The unit is tolerant
        # of offline runs (skip, keep old CRL, exit 0) and bound as a service
        # so `systemctl start cprocsp-crl-refresh` works for a manual refresh.
        systemd.services.cprocsp-crl-refresh = {
          description = "Refresh CryptoPro CSP CRLs in mCa";
          after = [ "network-online.target" "cprocsp-trust.service" ];
          wants = [ "network-online.target" ];
          serviceConfig = {
            Type = "oneshot";
            ExecStart = refreshCrl;
            TimeoutStartSec = 900;
            NoNewPrivileges = true;
            PrivateTmp = true;
            ProtectSystem = "strict";
            ProtectHome = true;
            ReadWritePaths = [ "/var/opt/cprocsp" "/var/lib/cprocsp" ];
            RestrictAddressFamilies = [ "AF_UNIX" "AF_INET" "AF_INET6" ];
          };
        };

        systemd.timers.cprocsp-crl-refresh = lib.mkIf config.services.cprocsp.crlRefresh {
          description = "Daily CryptoPro CSP CRL refresh";
          wantedBy = [ "timers.target" ];
          timerConfig = {
            # 10 min: a VM smoke or a slow boot must not have the 34 MB
            # download in flight while the system waits for boot jobs.
            OnBootSec = "10min";
            OnUnitActiveSec = "24h";
            Persistent = false;
          };
        };

        environment.etc = let
          nmhManifest = pkgs.writeText "ru.cryptopro.nmcades.json" (builtins.toJSON {
            name = "ru.cryptopro.nmcades";
            description = "CryptoPro CAdES Browser Plug-in";
            path = "${cprocspPkg}/bin/cprocsp-nmh";
            type = "stdio";
            # All three IDs the vendor supports or that we see in the wild:
            #   iifchhfnnmpdbibifmljnfjhpififfog - legacy (MV2) extension, still the
            #     one the .deb manifest lists first;
            #   pfhgbfnnjiafkhfdkmpiflachepdcjod - "Extension for CAdES Browser
            #     Plugin", manifest v3, the one the Chrome Web Store ships now
            #     (v1.3.17 on this host). Without it the modern extension cannot
            #     reach the host at all;
            #   epebfcehmdedogndhlcacafjaacknbcm - second origin in the vendor
            #     deb's own manifest (Opera/Yandex builds).
            allowed_origins = [
              "chrome-extension://iifchhfnnmpdbibifmljnfjhpififfog/"
              "chrome-extension://pfhgbfnnjiafkhfdkmpiflachepdcjod/"
              "chrome-extension://epebfcehmdedogndhlcacafjaacknbcm/"
            ];
          });
        in {
          # config64.ini is NOT declared here: cpconfig must be able to write to
          # it, so it is copied by tmpfiles (see the C+ rule above) instead of
          # being a symlink into the store.
          "chromium/native-messaging-hosts/ru.cryptopro.nmcades.json".source = nmhManifest;
          "opt/chrome/native-messaging-hosts/ru.cryptopro.nmcades.json".source = nmhManifest;
        };

        # The Минцифры root/sub CA are deliberately NOT installed any more, in
        # the system bundle or in Firefox's trust store. A root CA is trusted to
        # mint a certificate for *any* hostname, so adding a national root widens
        # the TLS-interception surface for every site this machine visits, in
        # exchange for a handful of government portals. Nothing on the CSP/CAdES
        # path needs it — signing uses the token and CSP stores, not the browser's
        # trust anchors. If one portal ever needs the chain, install that single
        # chain per profile instead of globally.
      };
    };

    maid = { pkgs, ... }: let
      cprocspPkg = pkgs.callPackage ../../../../../pkgs/cprocsp { };
    in {
      file.xdg_config."mozilla/firefox/gov-sign/extensions/${addonId}.xpi".source =
        "${cprocspPkg}/share/mozilla/extensions/{ec8030f7-c20a-464f-9b0e-13a3a9e97384}/${addonId}.xpi";
    };
  };
}
