#!/usr/bin/env bash
# Register the PC/SC key device and the Rutoken carriers exactly the way the
# vendor .deb postinst scripts do (cprocsp-rdr-pcsc-64, cprocsp-rdr-rutoken-64).
#
# Why this exists: CryptoPro CSP ships no PC/SC device and no Rutoken carrier
# entries in config64.ini — the .deb packages create them at install time with
# cpconfig. On NixOS the store is read-only, so the same calls have to be
# replayed on every boot against a writable copy of the config.
#
# Idempotent: `cpconfig -ini ... -add` replaces an existing value, and
# `media -add` is skipped when the nickname is already registered.
#
# usage: register-media.sh <cpconfig> <path-to-libpcsclite.so>
set -euo pipefail

CPCONFIG=${1:?usage: register-media.sh <cpconfig> <libpcsclite.so>}
PCSLITE=${2:?usage: register-media.sh <cpconfig> <libpcsclite.so>}

ini() { "$CPCONFIG" -ini "$@" >/dev/null; }

# --- PC/SC key device --------------------------------------------------------
ini '\config\apppath' -add string libpcsclite.so "$PCSLITE"
ini '\config\parameters' -add long dynamic_readers 1
ini '\config\parameters' -add long dynamic_rdr_refresh_ms 1500
ini '\config\apppath' -add string librdrpcsc.so /opt/cprocsp/lib/amd64/librdrpcsc.so
ini '\config\KeyDevices\PCSC' -add string DLL librdrpcsc.so
ini '\config\KeyDevices\PCSC' -add long Group 1
# The vendor script creates the PNP subsection name and then deletes the value:
# keeping it would overwrite the real reader names at enumeration time.
ini '\config\KeyDevices\PCSC\PNP PCSC\Default' -add string Name 'All PC/SC readers'
ini '\config\KeyDevices\PCSC\PNP PCSC\Default\Name' -delparam

# --- Rutoken carriers -------------------------------------------------------
ini '\config\apppath' -add string librdrrutoken.so /opt/cprocsp/lib/amd64/librdrrutoken.so

register_media() { # $1 = nickname, $2 = human name
  if ! "$CPCONFIG" -hardware media -view 2>/dev/null | grep -qx "Nick name: $1"; then
    "$CPCONFIG" -hardware media -add "$1" -name "$2" >/dev/null
  fi
}

# $1 = nickname, $2 = ATR hex, $3 = mask hex
configure_lite() {
  local m=$1
  ini "\\config\\KeyCarriers\\$m" -add string DLL librdrrutoken.so
  register_media "$m" 'Rutoken lite'
  "$CPCONFIG" -hardware media -configure "$m" -add hex atr "$2" >/dev/null
  "$CPCONFIG" -hardware media -configure "$m" -add hex mask "$3" >/dev/null
  # Single backslashes on purpose: this is the literal value CSP stores.
  "$CPCONFIG" -hardware media -configure "$m" -add string folders \
    '0A00\0B00\0C00\0D00\0E00\0F00\1000\1100\1200\1300\1400\1500\1600\1700\1800' >/dev/null
  local i=0
  for s in 60 70 8 60 70 300 8; do
    i=$((i + 1))
    "$CPCONFIG" -hardware media -configure "$m" -add long "size_$i" "$s" >/dev/null
  done
}

# Rutoken Lite (our token) and its dual-interface sibling, both from the vendor
# postinst; other carriers (ECP, ECP SC, FKC, ...) are irrelevant here.
configure_lite RutokenLite    3b8b015275746f6b656e6c697465c2 ffffffffffffffffffffffffffffff
configure_lite RutokenLiteSC2 3b9e96005275746f6b656e4c697465534332 ffffffffffffffffffffffffffffffffffff

# --- file-based containers ---------------------------------------------------
# cpconfig -hardware reader -add hdimage, replayed from lsb-cprocsp-kc1-64 and
# lsb-cprocsp-kc2-64 (both do it). Without the reader, \\.\HDIMAGE\... containers
# — the ones CSP keeps in /var/opt/cprocsp/keys — cannot be opened at all.
# Lives here rather than in register-libs.sh because it is a -hardware call and
# must follow the same post-pcscd ordering as the rest of this script.
#
# Non-fatal on purpose: cpconfig answers -2146435049 ("The specified reader is
# not currently available for use") because it validates the nickname against the
# readers it can actually enumerate, and hdimage is served by CSP itself rather
# than by a physical reader. The vendor postinst has exactly the same line with
# the output redirected and no error check, i.e. failing here is expected and
# tolerated on their side too. File-based (HDIMAGE) containers are not needed for
# token signing; if they ever are, this needs `cryptsrv` running, not a different
# cpconfig call.
if ! "$CPCONFIG" -hardware reader -view 2>/dev/null | grep -qx 'Nick name: hdimage'; then
  "$CPCONFIG" -hardware reader -add hdimage -name 'HDD key storage' >/dev/null 2>&1 || true
fi
