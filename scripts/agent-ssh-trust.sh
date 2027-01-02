#!/usr/bin/env bash
# agent-ssh-trust.sh — wire (or re-wire) the cross-host ssh trust for a
# freshly reinstalled / newly deployed Hermes host.
#
# Run as the `hermes` user on a host that ALREADY holds the working keys:
#   - hermes@<new-host>  (the serenity flip key is authorized on erebus)
#   - likivik@<peer>     (poweredge / traversal / afterglow)
#
# What it fixes (all idempotent):
#   1. the new host's hermes ssh client: ~/.ssh/config (Host aliases), known_hosts
#      (pinned peer ed25519 host keys) with the right permissions;
#   2. every peer's likivik authorized_keys gets the new host's hermes pubkey
#      (runtime; the declarative copy in modules/hosts/* is printed at the end);
#   3. verifies `ssh -o BatchMode=yes likivik@<peer> hostname` from the new host.
#
# Usage: scripts/agent-ssh-trust.sh <new-host-ssh-name>   e.g. erebus-3
set -euo pipefail

NEW_HOST="${1:?usage: $0 <new-host-ssh-name> (e.g. erebus-3)}"
PEERS=(serenity poweredge traversal afterglow-avia)
AGENT_USER=hermes
LOGIN_USER=likivik
SELF_HOST="$(hostname -s)"

command -v ssh >/dev/null || { echo "ssh not found" >&2; exit 1; }

echo "== 1/4 reading $AGENT_USER@$NEW_HOST ssh pubkey"
NEW_PUB="$(ssh -o BatchMode=yes "$AGENT_USER@$NEW_HOST" 'cat ~/.ssh/id_ed25519.pub')"
echo "$NEW_PUB"

if ! [[ "$NEW_PUB" =~ ^ssh-ed25519[[:space:]] ]]; then
  echo "FAIL: not an ssh-ed25519 key: $NEW_PUB" >&2
  exit 1
fi

echo "== 2/4 installing ~/.ssh/config + known_hosts on $NEW_HOST ($AGENT_USER)"
KH="$(for h in "${PEERS[@]}"; do ssh-keyscan -T 5 -t ed25519 "$h" 2>/dev/null || true; done)"
[ -n "$KH" ] || { echo "FAIL: ssh-keyscan returned no host keys" >&2; exit 1; }

CFG="$(for h in "${PEERS[@]}"; do
  printf 'Host %s\n  HostName %s\n  User %s\n  IdentityFile ~/.ssh/id_ed25519\n  IdentitiesOnly yes\n  BatchMode yes\n  StrictHostKeyChecking yes\n\n' "$h" "$h" "$LOGIN_USER"
done)"

ssh -o BatchMode=yes "$AGENT_USER@$NEW_HOST" 'umask 077; mkdir -p ~/.ssh; cat > ~/.ssh/config' <<<"$CFG"
ssh -o BatchMode=yes "$AGENT_USER@$NEW_HOST" 'cat > ~/.ssh/known_hosts' <<<"$KH"
ssh -o BatchMode=yes "$AGENT_USER@$NEW_HOST" 'chmod 700 ~/.ssh; chmod 600 ~/.ssh/config; chmod 644 ~/.ssh/known_hosts'

rc=0
echo "== 3/4 authorizing the new key for $LOGIN_USER@<peer>"
for h in "${PEERS[@]}"; do
  [ "$h" = "$NEW_HOST" ] && continue
  if [ "$h" = "$SELF_HOST" ]; then
    sudo -n sh -c "grep -qF '$NEW_PUB' /home/likivik/.ssh/authorized_keys 2>/dev/null || echo '$NEW_PUB' >> /home/likivik/.ssh/authorized_keys"
    echo "  $h (local)"
  else
    if ssh -o BatchMode=yes -o ConnectTimeout=6 "$LOGIN_USER@$h" \
      "sudo -n sh -c 'grep -qF \"$NEW_PUB\" /home/likivik/.ssh/authorized_keys 2>/dev/null || echo \"$NEW_PUB\" >> /home/likivik/.ssh/authorized_keys'"; then
      echo "  $h OK"
    else
      echo "  $h FAIL" >&2
      rc=1
    fi
  fi
done

echo "== 4/4 verifying from $NEW_HOST"
for h in "${PEERS[@]}"; do
  [ "$h" = "$NEW_HOST" ] && continue
  if out="$(ssh -o BatchMode=yes "$AGENT_USER@$NEW_HOST" "timeout 10 ssh -o BatchMode=yes -o ConnectTimeout=6 $LOGIN_USER@$h hostname 2>&1")"; then
    echo "  OK   $h -> $out"
  else
    echo "  FAIL $h -> $out" >&2
    rc=1
  fi
done

cat <<EOF
== Declarative follow-up (must land in a PR, the runtime write is not durable):
Add this pubkey to users.users.likivik.openssh.authorizedKeys.keys in
  modules/hosts/serenity/serenity.nix
  modules/hosts/poweredge/poweredge.nix
  modules/hosts/traversal/traversal.nix
  modules/hosts/afterglow-avia/afterglow-avia.nix
  modules/hosts/erebus/erebus.nix
(the per-host hermes-key blocks, not /home/likivik/.ssh/authorized_keys):
  $NEW_PUB
EOF
exit "$rc"
