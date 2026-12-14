#!/usr/bin/env bash
# Register the libraries and services the vendor .deb postinsts point cpconfig at
# (cprocsp-pki-cades-64, cprocsp-pki-plugin-64, lsb-cprocsp-kc2-64,
# lsb-cprocsp-pkcs11-64, lsb-cprocsp-rdr-64).
#
# Why this exists: the Nix package unpacks every .deb, so libcades.so.2,
# libpkivalidator.so.2, librevprov.so.2, libnpcades.so.2 and libcppkcs11.so are
# all in the closure — but the CAdES object model and the PKCS#11 module find
# each other by *bare name* through `\config\apppath`, and nothing registers
# that on NixOS. Files present, not registered: every call that needs them fails
# at load time.
#
# Devices and carriers are NOT here: `-hardware ... -add` races with pcscd and
# belongs to register-media.sh. This script only writes ini entries (plus the
# two opt-in rndm sensors), so it is safe to run at any point after the config
# copy exists.
#
# Idempotent: `cpconfig -ini ... -add string|long` replaces an existing value.
#
# usage: register-libs.sh <cpconfig> [--extra-entropy]
set -euo pipefail

CPCONFIG=${1:?usage: register-libs.sh <cpconfig> [--extra-entropy]}
EXTRA_ENTROPY=0
[ "${2:-}" = "--extra-entropy" ] && EXTRA_ENTROPY=1

LIB=/opt/cprocsp/lib/amd64

ini() { "$CPCONFIG" -ini "$@" >/dev/null; }
app() { ini '\config\apppath' -add string "$1" "$2"; }

# --- CAdES / PKI libraries (cprocsp-pki-cades-64, cprocsp-pki-plugin-64) ------
app libcades.so "$LIB/libcades.so.2"
app libpkivalidator.so "$LIB/libpkivalidator.so.2"
app librevprov.so "$LIB/librevprov.so.2"
app libnpcades.so "$LIB/libnpcades.so.2"

# Certificate-chain policies and the revocation provider, verbatim from the
# vendor script. The GUIDs are the CAdES policy OIDs CSP asks for by name.
ini '\config\policy\OIDs' -add string '{A4CC781E-04E9-425C-AAFD-1D74DA8DFAF6}' \
  'libpkivalidator.so CertDllVerifyOCSPSigningCertificateChainPolicy'
ini '\config\policy\OIDs' -add string '{AF74EE92-A059-492F-9B4B-EAD239B22A1B}' \
  'libpkivalidator.so CertDllVerifyTimestampSigningCertificateChainPolicy'
ini '\config\policy\OIDs' -add string '{B52FF66F-13A5-402C-B958-A3A6B5300FB6}' \
  'libpkivalidator.so CertDllVerifySignatureCertificateChainPolicy'
ini '\config\policy\OIDs' -add string '5' \
  'libpkivalidator.so BasicConstraintsImpl'
ini '\cryptography\OID\EncodingType 1\CertDllVerifyRevocation\DEFAULT' \
  -add string 'DLL' 'librevprov.so'

# --- PKCS#11 (lsb-cprocsp-pkcs11-64) -----------------------------------------
app libcppkcs11.so "$LIB/libcppkcs11.so"
# Guarded exactly like the vendor script: the section either exists with all
# three keys or is created once. The values are empty strings on purpose — the
# slot exists, the provider is chosen at runtime.
if ! "$CPCONFIG" -ini '\config\PKCS11' -enum section 2>/dev/null | grep -qx 'slot0'; then
  ini '\config\PKCS11\slot0' -add string 'ProvGOST' ''
  ini '\config\PKCS11\slot0' -add string 'Firefox' ''
  ini '\config\PKCS11\slot0' -add string 'reader' ''
fi

# --- KC2 service name (lsb-cprocsp-kc2-64) -----------------------------------
# Only the name is registered. Nothing starts `cryptsrv` on NixOS, so this does
# not by itself give KC2 file-key support — it stops CSP from reporting the
# service as unconfigured.
ini '\config\Services\CryptSrvKC2' -add string StartService cryptsrv

# --- providers / readers that are pure ini entries ---------------------------
app libcsp.so "$LIB/libcsp.so"
app libcspr.so "$LIB/libcspr.so"
app libcapi10.so "$LIB/libcapi10.so"
app librdrfat12.so "$LIB/librdrfat12.so"
app librdrdsrf.so "$LIB/librdrdsrf.so"
app libcpui.so "$LIB/libcpui.so"

# --- optional entropy sensors -------------------------------------------------
# Both sensors only *add* an entropy source; CSP works without them from the
# system RNG and timing jitter. They are opt-in because a sensor that cannot
# show its UI (headless, no keyboard) can stall key generation waiting for
# input — the same risk for the GTK window and for the text one.
register_rndm() { # $1 = nickname, $2 = human name, $3 = level
  if ! "$CPCONFIG" -hardware rndm -view 2>/dev/null | grep -qx "Nick name: $1"; then
    "$CPCONFIG" -hardware rndm -add "$1" -name "$2" -level "$3" >/dev/null
  fi
}

if [ "$EXTRA_ENTROPY" = 1 ]; then
  # cprocsp-rdr-gui-gtk-64: GTK window harvesting mouse/keyboard events (level 4)
  app librdrrndmbio_gui_fgtk.so "$LIB/librdrrndmbio_gui_fgtk.so"
  app libxcpui.so "$LIB/libfgcpui.so"
  app xcpui_app /opt/cprocsp/sbin/amd64/xcpui_app
  ini '\config\Random\Bio_gui' -add string DLL librdrrndmbio_gui_fgtk.so
  register_rndm bio_gui 'rndm GUI GTK' 4

  # lsb-cprocsp-kc1-64: text-mode sensor (level 5)
  app librdrrndmbio_tui.so "$LIB/librdrrndmbio_tui.so"
  ini '\config\Random\Bio_tui' -add string DLL librdrrndmbio_tui.so
  register_rndm bio_tui 'Text bio random' 5
fi
