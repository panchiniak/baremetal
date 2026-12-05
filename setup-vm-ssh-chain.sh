#!/usr/bin/env bash
# setup-vm-ssh-chain.sh — Propagate SSH key auth across a chain of hosts.
#
# Given IPs:  IP1  IP2  IP3 ... IPN
# Sets up:    IP1→IP2,  IP2→IP3,  ... IP(N-1)→IPN
#
# Each hop gets an ed25519 key (if missing), its public key is authorised on
# the next hop, and known_hosts is pre-populated so no interactive prompt is
# needed.
#
# The host running this script must be able to reach IP1 directly via SSH.
# Deeper hops are reached through SSH ProxyJump chains built automatically.
#
# Usage:
#   ./setup-vm-ssh-chain.sh <IP1> <IP2> [<IP3> ...] [--sudo] [--user <name>]
#
# Options:
#   --sudo           Enable passwordless sudo on the *last* host in the chain.
#   --user <name>    SSH user for all hops (default: vagrant).
#
# Examples:
#   ./setup-vm-ssh-chain.sh 192.168.56.10 192.168.129.156 192.168.129.159
#   ./setup-vm-ssh-chain.sh 192.168.56.10 192.168.129.156 192.168.129.159 --sudo
set -euo pipefail

SSH_USER="vagrant"
SSH_BASE_OPTS="-o StrictHostKeyChecking=accept-new -o ConnectTimeout=15"
ENABLE_SUDO=false

# ── Argument parsing ──────────────────────────────────────────────────────────
usage() {
  echo "Usage: $0 <IP1> <IP2> [<IP3> ...] [--sudo] [--user <name>]"
  echo
  echo "  Propagates SSH key auth along a chain of hosts."
  echo "  IP1→IP2, IP2→IP3, ... so each hop can SSH to the next."
  echo
  echo "  --sudo         Enable passwordless sudo on the last host."
  echo "  --user <name>  SSH user for all hops (default: vagrant)."
  exit 1
}

IPS=()

while [[ $# -gt 0 ]]; do
  case "$1" in
    --sudo)       ENABLE_SUDO=true; shift ;;
    --user)       SSH_USER="${2:?--user requires a value}"; shift 2 ;;
    --help|-h)    usage ;;
    -*)           echo "Unknown option: $1"; usage ;;
    *)            IPS+=("$1"); shift ;;
  esac
done

if [[ ${#IPS[@]} -lt 2 ]]; then
  echo "ERROR: At least 2 IPs are required to form a chain."
  echo
  usage
fi

echo "[chain-connect] Chain: ${IPS[*]}"
echo "[chain-connect] User:  ${SSH_USER}"
echo "[chain-connect] Sudo on last hop: ${ENABLE_SUDO}"
echo "[chain-connect] Hops to configure: $(( ${#IPS[@]} - 1 ))"
echo

# ── Helper: build SSH command to reach hop N from the host ────────────────────
# Hop 0 (IP1) is reached directly from the host.
# Hop N is reached via ProxyJump through IP1,...,IP(N-1).
ssh_cmd_for_hop() {
  local hop_index="$1"
  local target_ip="${IPS[$hop_index]}"

  if [[ $hop_index -eq 0 ]]; then
    echo "ssh ${SSH_BASE_OPTS} ${SSH_USER}@${target_ip}"
  else
    local jumps=""
    for (( j=0; j < hop_index; j++ )); do
      if [[ -n "$jumps" ]]; then
        jumps="${jumps},${SSH_USER}@${IPS[$j]}"
      else
        jumps="${SSH_USER}@${IPS[$j]}"
      fi
    done
    echo "ssh ${SSH_BASE_OPTS} -o ProxyJump=${jumps} ${SSH_USER}@${target_ip}"
  fi
}

# ── Process each consecutive pair ─────────────────────────────────────────────
#
# For each pair (IP_N → IP_{N+1}), all operations run FROM IP_N via SSH.
# The host reaches IP_N via ProxyJump through prior hops, then IP_N
# handles keygen, key-push, known_hosts, and verification to IP_{N+1}
# using its own direct network access.  This avoids requiring the host's
# key to be authorised on deeper hops.
#
# IMPORTANT: Inner ssh calls inside the heredoc use -n (no stdin) to
# prevent them from consuming the heredoc stream that bash -s is reading.

TOTAL_HOPS=$(( ${#IPS[@]} - 1 ))

for (( i=0; i < TOTAL_HOPS; i++ )); do
  ORIGIN_IP="${IPS[$i]}"
  TARGET_IP="${IPS[$((i+1))]}"
  HOP_NUM="$((i+1))/${TOTAL_HOPS}"

  echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
  echo "[chain-connect] Hop ${HOP_NUM}: ${ORIGIN_IP} → ${TARGET_IP}"
  echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
  echo

  ORIGIN_SSH="$(ssh_cmd_for_hop "$i")"

  echo "[hop ${HOP_NUM}] Running key setup on ${ORIGIN_IP} for target ${TARGET_IP}..."

  # shellcheck disable=SC2086,SC2029
  ${ORIGIN_SSH} bash -s <<HOP_SCRIPT
set -euo pipefail

TARGET_IP='${TARGET_IP}'
TARGET_USER='${SSH_USER}'
# Inner ssh must use -n to avoid consuming the heredoc stdin.
SSHOPTS="-n -o StrictHostKeyChecking=no -o ConnectTimeout=10"

# ── Keygen ──────────────────────────────────────────────────────────────────
KEY_PATH="\$HOME/.ssh/id_ed25519"
if [ ! -f "\$KEY_PATH" ]; then
  echo "  Generating ed25519 key..."
  ssh-keygen -t ed25519 -f "\$KEY_PATH" -N "" -q
  echo "  Key generated: \$KEY_PATH"
else
  echo "  Key already exists: \$KEY_PATH"
fi

PUBKEY="\$(cat "\$KEY_PATH.pub")"
echo "  Public key: \${PUBKEY:0:50}..."

# ── Known hosts ─────────────────────────────────────────────────────────────
echo "  Updating known_hosts for \${TARGET_IP}..."
KNOWN_HOSTS="\$HOME/.ssh/known_hosts"
touch "\$KNOWN_HOSTS"
ssh-keygen -R "\${TARGET_IP}" -f "\$KNOWN_HOSTS" 2>/dev/null || true
ssh-keyscan -H "\${TARGET_IP}" >> "\$KNOWN_HOSTS" 2>/dev/null
echo "  Host key for \${TARGET_IP} added to known_hosts."

# ── Authorise key on target ─────────────────────────────────────────────────
echo "  Pushing public key to \${TARGET_USER}@\${TARGET_IP}..."

# Ensure .ssh directory and authorized_keys exist with correct permissions.
ssh \${SSHOPTS} "\${TARGET_USER}@\${TARGET_IP}" \
  "mkdir -p ~/.ssh && chmod 700 ~/.ssh && touch ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys"

# Check if key is already there, and append if not.
ALREADY=\$(ssh \${SSHOPTS} "\${TARGET_USER}@\${TARGET_IP}" \
  "grep -cxF '\${PUBKEY}' ~/.ssh/authorized_keys 2>/dev/null || true")
if [ "\${ALREADY:-0}" -gt 0 ] 2>/dev/null; then
  echo "  Key already authorised on target."
else
  ssh \${SSHOPTS} "\${TARGET_USER}@\${TARGET_IP}" \
    "echo '\${PUBKEY}' >> ~/.ssh/authorized_keys"
  echo "  Key added to target's authorized_keys."
fi

# ── Verify ──────────────────────────────────────────────────────────────────
echo "  Verifying SSH → \${TARGET_IP}..."
VERIFY=\$(ssh \${SSHOPTS} "\${TARGET_USER}@\${TARGET_IP}" "echo SSH_OK" 2>&1) || true
if echo "\${VERIFY}" | grep -q "SSH_OK"; then
  echo "  ✔ SSH → \${TARGET_IP} works."
else
  echo "  ✘ SSH verification failed: \${VERIFY}"
  exit 1
fi
HOP_SCRIPT

  echo
done

# ── Optional: passwordless sudo on the last hop ──────────────────────────────
LAST_INDEX=$(( ${#IPS[@]} - 1 ))
LAST_IP="${IPS[$LAST_INDEX]}"

if [[ "$ENABLE_SUDO" = true ]]; then
  echo "[chain-connect] Enabling passwordless sudo for ${SSH_USER} on ${LAST_IP}..."

  # Reach the last hop via its predecessor.
  PENULT_INDEX=$(( LAST_INDEX - 1 ))
  PENULT_SSH="$(ssh_cmd_for_hop "$PENULT_INDEX")"

  # shellcheck disable=SC2086,SC2029
  ${PENULT_SSH} bash -s <<SUDO_SCRIPT
set -euo pipefail
TARGET_USER='${SSH_USER}'
TARGET_IP='${LAST_IP}'
SSHOPTS="-n -o StrictHostKeyChecking=no -o ConnectTimeout=10"
SUDOERS_FILE="/etc/sudoers.d/\${TARGET_USER}-nopasswd"
RULE="\${TARGET_USER} ALL=(ALL) NOPASSWD:ALL"

# Check current state.
ALREADY=\$(ssh \${SSHOPTS} "\${TARGET_USER}@\${TARGET_IP}" \
  "test -f \${SUDOERS_FILE} && sudo grep -cxF '\${RULE}' \${SUDOERS_FILE} 2>/dev/null || true")
if [ "\${ALREADY:-0}" -gt 0 ] 2>/dev/null; then
  echo "  Passwordless sudo already configured."
else
  ssh \${SSHOPTS} "\${TARGET_USER}@\${TARGET_IP}" \
    "echo '\${RULE}' | sudo tee \${SUDOERS_FILE} > /dev/null && sudo chmod 0440 \${SUDOERS_FILE} && sudo visudo -cf \${SUDOERS_FILE}"
  echo "  ✔ Passwordless sudo enabled for \${TARGET_USER}."
fi

# Verify.
SUDO_CHECK=\$(ssh \${SSHOPTS} "\${TARGET_USER}@\${TARGET_IP}" "sudo -n whoami" 2>&1) || true
if echo "\${SUDO_CHECK}" | grep -q "root"; then
  echo "  ✔ sudo -n whoami → root (passwordless sudo works)."
else
  echo "  ✘ Passwordless sudo verification failed: \${SUDO_CHECK}"
  exit 1
fi
SUDO_SCRIPT
  echo
fi

# ── Summary ──────────────────────────────────────────────────────────────────
echo "[chain-connect] Done. Chain connectivity summary:"
echo
for (( i=0; i < TOTAL_HOPS; i++ )); do
  echo "  ✔ ${IPS[$i]} → ${IPS[$((i+1))]}"
done
if [[ "$ENABLE_SUDO" = true ]]; then
  echo "  ✔ Passwordless sudo on ${LAST_IP}"
fi
echo
echo "  From inside ${IPS[0]}:"
if [[ $TOTAL_HOPS -eq 1 ]]; then
  echo "    ssh ${SSH_USER}@${IPS[1]}"
else
  echo "    ssh ${SSH_USER}@${IPS[1]}     # first hop"
  echo "  From inside ${IPS[1]}:"
  echo "    ssh ${SSH_USER}@${IPS[2]}     # second hop"
  if [[ $TOTAL_HOPS -gt 2 ]]; then
    echo "  ... and so on through the chain."
  fi
fi
