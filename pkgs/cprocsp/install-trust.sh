#!/usr/bin/env bash
# Seeds the CryptoPro CSP trust stores with the CA certificates the signing
# chain needs. Idempotent: certmgr -install is additive, so re-running only
# reports the certificates again.
#
#   mRoot: Russian Trusted Root CA + Russian Trusted Sub CA (GOST TLS trust for
#          chromium-gost's msspi path), and ГУЦ-2022 «Минцифры России» (the
#          self-signed root the ФНС chain ends at; NOT the same CA as the
#          Russian Trusted pair).
#   mCa:   CA_FNS_Russia_2024_01, the intermediate that issues the leaf.
#
# mRoot is also consulted for GOST TLS, so the roots there are trusted for the
# whole browser, not only for signing. The signing chain itself only needs
# ГУЦ-2022 (mRoot) and the ФНС intermediate (mCa).
#
# certmgr never deletes: a CA removed from the repo stays trusted on the host.
# Runbook: certmgr -list -store mRoot, then
#          certmgr -delete -store mRoot -thumbprint <sha1> -all
set -euo pipefail
CERTMGR="$1"
TRUST_DIR="$2"

install_one() { # <file> <store>
  local out
  if out="$("$CERTMGR" -install -file "$1" -store "$2" 2>&1)"; then
    echo "CPROCSP_TRUST_INSTALLED: $(basename "$1") -> $2"
  elif echo "$out" | grep -qiE "already|уже|exists"; then
    echo "CPROCSP_TRUST_INSTALLED: $(basename "$1") -> $2 (present)"
  else
    echo "CPROCSP_TRUST_INSTALL_FAILED: $1 -> $2"
    echo "$out" | tail -5
    return 1
  fi
}

install_one "$TRUST_DIR/RussianTrustedRootCA.crt" mRoot
install_one "$TRUST_DIR/RussianTrustedSubCA.crt"  mRoot
install_one "$TRUST_DIR/MintsifryGUC2022.crt"     mRoot
install_one "$TRUST_DIR/CA_FNS_Russia_2024_01.crt" mCa
