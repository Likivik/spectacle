{ lib, stdenv, fetchurl, dpkg, autoPatchelfHook, makeWrapper, bubblewrap
, openssl, curl, glib, libxml2, nspr, nss, pcsclite, zlib
, gtk3, gdk-pixbuf, pango, cairo, at-spi2-atk
, libx11, libxxf86vm, libsm, linux-pam, libusb-compat-0_1
, ...
}:

let
  version = "5.0.13003"; # CSP + PKI plugin 2.0.15003 (unified installer)

  src = fetchurl {
    url = "https://keysystems.ru/files/web/Scripts/CryptoPro/linux-amd64c_deb.tgz";
    sha256 = "1d7sbwyjlgadmmjy8qqj1xyk5r82nd2lj9rm3nv7c3znzf3g9kx0";
  };

  addonId = "ru.cryptopro.nmcades@cryptopro.ru";

  firefoxExt = fetchurl {
    name = "cryptopro_extension_for_cades_browser_plug_in-1.1.1-an+fx.xpi";
    url = "https://www.cryptopro.ru/sites/default/files/products/cades/extensions/cryptopro_extension_for_cades_browser_plug_in-1.1.1-an+fx-windows.xpi";
    sha256 = "sha256-VZLAtKPuAC42uiJrEKyOsKEUPJ0pLC0Rsta59aA2ED0=";
  };
in
stdenv.mkDerivation {
  pname = "cprocsp";
  inherit version;

  srcs = [ src ];
  sourceRoot = ".";

  nativeBuildInputs = [ dpkg autoPatchelfHook makeWrapper ];

  buildInputs = [
    stdenv.cc.cc.lib
    glib libxml2 curl nspr nss pcsclite openssl.out zlib
    gtk3 gdk-pixbuf pango cairo at-spi2-atk
    libx11 libxxf86vm libsm
    linux-pam libusb-compat-0_1
  ];

  installPhase = ''
    runHook preInstall

    mkdir -p $out
    find . -name '*.deb' -exec dpkg-deb -x {} "$out" \;

    mkdir -p $out/bin
    for bin in "$out"/opt/cprocsp/bin/amd64/* "$out"/opt/cprocsp/sbin/amd64/*; do
      bname=$(basename "$bin")
      [ -x "$bin" ] && [ ! -d "$bin" ] || continue
      # CryptoPro's bundled curl is a Windows/schannel build that shadows
      # system curl — skip it so nixpkgs curl stays authoritative.
      [ "$bname" = "curl" ] && continue
      # librdrpcsc dlopens the unversioned "libpcsclite.so", which does not
      # exist in a NixOS library path. Without this the CSP's PC/SC client
      # cannot reach pcscd (SCardEstablishContext fails) even though plain
      # pcsclite clients see the reader.
      # cptools builds its file dialogs with Gtk, which asks GSettings for its
      # schema; with no schema dir GLib aborts the process (SIGABRT, "No
      # GSettings schemas are installed on the system"). NixOS has no global
      # schema path, so point the wrapper at the gtk3 schemas.
      makeWrapper "$bin" "$out/bin/$bname" \
        --prefix LD_LIBRARY_PATH : "$out/opt/cprocsp/lib/amd64:$out/opt/cprocsp/openssl/lib:${lib.getLib pcsclite}/lib" \
        --set GSETTINGS_SCHEMA_DIR "${glib.getSchemaPath gtk3}"
    done

    # Remove Apache SSL module (needs OpenSSL 1.0, not needed for browser signing)
    rm -f "$out/opt/cprocsp/lib/amd64/astra_se_mod_ssl.so"

    ffExtDir="$out/share/mozilla/extensions/{ec8030f7-c20a-464f-9b0e-13a3a9e97384}"
    mkdir -p "$ffExtDir"
    cp ${firefoxExt} "$ffExtDir/${addonId}.xpi"

    # Replays the vendor .deb postinst (PC/SC key device + Rutoken carriers);
    # run as a systemd oneshot by the cprocsp aspect.
    install -Dm755 ${./register-media.sh} $out/libexec/register-media.sh
    # Replays the ini-only half of the same postinsts: apppath for the CAdES and
    # PKCS#11 libraries, policy OIDs, revocation provider, PKCS#11 slot.
    install -Dm755 ${./register-libs.sh} $out/libexec/register-libs.sh

    # Trust anchors for the CPA chain and the CRL refresher. The certs were
    # fetched from HTTP-only publishers once and are pinned here: a changed
    # file must fail this build, not silently re-trust another CA.
    install -d $out/share/cprocsp-trust
    cp ${./trust}/*.crt $out/share/cprocsp-trust/
    cp ${./trust.sha256} $out/share/cprocsp-trust/trust.sha256
    (cd $out/share/cprocsp-trust && sha256sum -c trust.sha256)
    install -Dm755 ${./install-trust.sh} $out/libexec/install-trust.sh
    install -Dm755 ${./refresh-crl.sh} $out/libexec/refresh-crl.sh

    # The vendor deb ships usr/share/applications/cptools.desktop; keep the
    # wrapper path so the menu entry starts the version that has
    # LD_LIBRARY_PATH set (the raw binary in opt/ does not).
    install -d $out/share/applications
    cat > $out/share/applications/cptools.desktop <<DESKTOP
[Desktop Entry]
Type=Application
Name=CryptoPro CSP
Name[ru]=КриптоПро CSP
Comment=Control panel for CryptoPro CSP
Comment[ru]=Панель управления КриптоПро CSP
Exec=$out/bin/cptools
Terminal=false
Categories=Utility;Security;
DESKTOP

    # NMH path wrapper expects lib/mozilla, but deb extracts to usr/lib/mozilla
    mkdir -p "$out/lib/mozilla"
    ln -s "$out/usr/lib/mozilla/native-messaging-hosts" "$out/lib/mozilla/native-messaging-hosts"

    # bwrap sandbox for the NMH helper: only /opt/cprocsp, /etc, /nix/store, /run/pcscd, /dev visible
    cat > $out/bin/cprocsp-nmh << 'WRAPPER'
#!/usr/bin/env bash
exec ${bubblewrap}/bin/bwrap \
  --unshare-user-try \
  --unshare-pid \
  --die-with-parent \
  --new-session \
  --ro-bind /nix/store /nix/store \
  --ro-bind /opt/cprocsp /opt/cprocsp \
  --ro-bind /etc /etc \
  --bind-try /var/opt/cprocsp /var/opt/cprocsp \
  --dev /dev \
  --dev-bind /dev/bus/usb /dev/bus/usb \
  --bind /dev/shm /dev/shm \
  --proc /proc \
  --tmpfs /run \
  --bind /run/pcscd /run/pcscd \
  --tmpfs /home \
  --tmpfs /Storage \
  --tmpfs /tmp \
  --share-net \
  --setenv HOME /tmp \
  --setenv TMPDIR /tmp \
  --setenv LD_LIBRARY_PATH /opt/cprocsp/lib/amd64:/opt/cprocsp/openssl/lib:${lib.getLib pcsclite}/lib \
  -- \
  /opt/cprocsp/bin/amd64/nmcades "$@"
WRAPPER
    chmod +x $out/bin/cprocsp-nmh

    runHook postInstall
  '';

  passthru = { inherit addonId; };

  dontStrip = true;
}
