#!/usr/bin/env bash
# Downloads the CRLs the signing chain needs and installs them into the CSP CA
# store (mCa), where the chain engine looks for revocation data. A CRL that
# cannot be fetched, does not parse, comes from the wrong issuer/key, is
# expired, or is older than the copy already installed is skipped: the previous
# copy stays in the store and the unit still exits 0 (offline machines must not
# fail). Daily timer reruns it.
#
#   fns:  CRL of CA_FNS_Russia_2024_01 (leaf issuer), ~34 MB, 8-day validity
#   guc:  CRL of ГУЦ-2022 «Минцифры России» (root), 2 KB, 30-day validity
#
# plain HTTP is the only thing the issuers publish; a CRL is GOST-signed and
# installed by certmgr only after its issuer DN and AKI match the CA we trust,
# and freshness is checked here, so a replay of an old list or a captive-portal
# HTML page cannot be installed.
set -euo pipefail
CERTMGR="$1"
CACHE_DIR="$2"
OPENSSL="${3:-openssl}"
CURL="${4:-curl}"

# Overridable for tests: newline-separated "name|url".
URLS="${CRL_URLS:-fns|http://pki.tax.gov.ru/cdp/23f0da4a5de30c96e91f976a3e641689a1f8553c.crl
guc|http://reestr-pki.ru/cdp/guc2022.crl}"

issuer_for() {
  case "$1" in
    fns) echo "Федеральная налоговая служба" ;;
    guc) echo "Минцифры России" ;;
    *) echo "" ;;
  esac
}
aki_for() {
  case "$1" in
    fns) echo "23F0DA4A5DE30C96E91F976A3E641689A1F8553C" ;;
    guc) echo "C91358B14CA7623A7ED23F3CA6E7147C9D70A386" ;;
    *) echo "" ;;
  esac
}

mkdir -p "$CACHE_DIR"

while IFS='|' read -r name url; do
  [ -n "${name:-}" ] || continue
  dest="$CACHE_DIR/$name.crl"
  tmp="$dest.tmp"
  rm -f "$tmp"

  if ! "$CURL" -fsS --proto "${CRL_PROTO:-=http}" --connect-timeout 15 --max-filesize 100000000 -m 600 --retry 2 -o "$tmp" "$url"; then
    echo "CPROCSP_CRL_SKIP: $name download failed ($url)"
    rm -f "$tmp"; continue
  fi

  # An HTML error page or a truncated body must not reach the store: certmgr
  # has to parse it as a CRL.
  if ! info="$("$CERTMGR" -list -crl -file "$tmp" 2>&1)"; then
    echo "CPROCSP_CRL_SKIP: $name does not parse"
    rm -f "$tmp"; continue
  fi

  want_issuer="$(issuer_for "$name")"
  want_aki="$(aki_for "$name")"
  if [ -z "$want_issuer" ] || ! echo "$info" | grep -qF "$want_issuer"; then
    echo "CPROCSP_CRL_SKIP: $name issuer mismatch"
    rm -f "$tmp"; continue
  fi

  # openssl prints the key id as the line after the header, either bare hex
  # (ФНС) or prefixed with "keyid:" (ГУЦ).
  aki="$("$OPENSSL" crl -in "$tmp" -noout -text 2>/dev/null \
          | grep -A1 'Authority Key Identifier' | tail -1 \
          | sed 's/.*keyid://' | tr -d ' :' | tr 'a-z' 'A-Z')"
  if [ -z "$want_aki" ] || [ "$aki" != "$want_aki" ]; then
    echo "CPROCSP_CRL_SKIP: $name AKI mismatch"
    rm -f "$tmp"; continue
  fi

  next="$("$OPENSSL" crl -in "$tmp" -noout -nextupdate 2>/dev/null | sed 's/^nextUpdate=//')"
  next_epoch="$(date -u -d "$next" +%s 2>/dev/null || echo 0)"
  now_epoch="$(date -u +%s)"
  if [ "$next_epoch" -le "$now_epoch" ]; then
    echo "CPROCSP_CRL_SKIP: $name already expired ($next)"
    rm -f "$tmp"; continue
  fi
  if [ -f "$dest" ]; then
    old="$("$OPENSSL" crl -in "$dest" -noout -nextupdate 2>/dev/null | sed 's/^nextUpdate=//')"
    old_epoch="$(date -u -d "$old" +%s 2>/dev/null || echo 0)"
    if [ "$next_epoch" -le "$old_epoch" ]; then
      echo "CPROCSP_CRL_SKIP: $name not newer than installed copy"
      rm -f "$tmp"; continue
    fi
  fi

  if out="$("$CERTMGR" -install -crl -file "$tmp" -store mCa 2>&1)"; then
    mv -f "$tmp" "$dest"
    echo "CPROCSP_CRL_OK: $name installed (nextUpdate $next)"
  elif echo "$out" | grep -q '0x80092005'; then
    # CRL_ALREADY_IN_STORE: the same list is already there (re-install on a
    # host that was set up by hand). Count it as success so the cache advances.
    mv -f "$tmp" "$dest"
    echo "CPROCSP_CRL_OK: $name already in store (nextUpdate $next)"
  else
    echo "CPROCSP_CRL_SKIP: $name install failed"
    echo "$out" | tail -3
    rm -f "$tmp"
  fi
done <<< "$URLS"

exit 0
