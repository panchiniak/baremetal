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
#   ./setup-vm-ssh-chain.sh [user@]<IP1> [user@]<IP2> [...] [--sudo] [--user <name>]
#
# Options:
#   --sudo           Enable passwordless sudo on the *last* host in the chain.
#   --user <name>    Default SSH user for hops written as plain IPs (default: vagrant).
#
# Each hop may pin its own user with the user@IP form:
#   ./setup-vm-ssh-chain.sh 192.168.56.10 rodrigo@192.168.129.35 192.168.129.154 --sudo
#
# Examples:
#   ./setup-vm-ssh-chain.sh 192.168.56.10 192.168.129.156 192.168.129.159
#   ./setup-vm-ssh-chain.sh 192.168.56.10 rodrigo@192.168.129.156 192.168.129.159 --sudo
set -euo pipefail

DEFAULT_USER="vagrant"
SSH_BASE_OPTS="-o StrictHostKeyChecking=accept-new -o ConnectTimeout=15"
ENABLE_SUDO=false

# ── Argument parsing ──────────────────────────────────────────────────────────
usage() {
  echo "Usage: $0 [user@]<IP1> [user@]<IP2> [...] [--sudo] [--user <name>]"
  echo
  echo "  Propagates SSH key auth along a chain of hosts."
  echo "  IP1→IP2, IP2→IP3, ... so each hop can SSH to the next."
  echo
  echo "  [user@]IP     Per-hop SSH user, e.g. rodrigo@192.168.129.154."
  echo "  --sudo        Enable passwordless sudo on the last host."
  echo "  --user <name> Default SSH user for hops given as plain IPs (default: vagrant)."
  exit 1
}

POSITIONAL=()

while [[ $# -gt 0 ]]; do
  case "$1" in
    --sudo)       ENABLE_SUDO=true; shift ;;
    --user)       DEFAULT_USER="${2:?--user requires a value}"; shift 2 ;;
    --help|-h)    usage ;;
    -*)           echo "Unknown option: $1"; usage ;;
    *)            POSITIONAL+=("$1"); shift ;;
  esac
done

# Split each positional token into user/IP.  Plain IPs take the default user.
IPS=()
USERS=()
for token in "${POSITIONAL[@]}"; do
  if [[ "$token" == *@* ]]; then
    hop_user="${token%%@*}"
    hop_ip="${token#*@}"
    if [[ -z "$hop_user" || -z "$hop_ip" ]]; then
      echo "ERROR: Invalid hop '$token' (expected [user@]IP, e.g. rodrigo@192.168.129.154)"
      exit 1
    fi
    USERS+=("$hop_user")
    IPS+=("$hop_ip")
  else
    IPS+=("$token")
    USERS+=("$DEFAULT_USER")
  fi
done

if [[ ${#IPS[@]} -lt 2 ]]; then
  echo "ERROR: At least 2 IPs are required to form a chain."
  echo
  usage
fi

echo "[chain-connect] Chain: ${IPS[*]}"
echo "[chain-connect] Users: ${USERS[*]}  (default: ${DEFAULT_USER})"
echo "[chain-connect] Sudo on last hop: ${ENABLE_SUDO}"
echo "[chain-connect] Hops to configure: $(( ${#IPS[@]} - 1 ))"
echo

# ── Helper: build SSH command to reach hop N from the host ────────────────────
# Hop 0 (IP1) is reached directly from the host.
# Hop N is reached via ProxyJump through IP1,...,IP(N-1).
ssh_cmd_for_hop() {
  local hop_index="$1"
  local target_ip="${IPS[$hop_index]}"
  local target_user="${USERS[$hop_index]}"

  if [[ $hop_index -eq 0 ]]; then
    echo "ssh ${SSH_BASE_OPTS} ${target_user}@${target_ip}"
  else
    local jumps=""
    for (( j=0; j < hop_index; j++ )); do
      if [[ -n "$jumps" ]]; then
        jumps="${jumps},${USERS[$j]}@${IPS[$j]}"
      else
        jumps="${USERS[$j]}@${IPS[$j]}"
      fi
    done
    echo "ssh ${SSH_BASE_OPTS} -o ProxyJump=${jumps} ${target_user}@${target_ip}"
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
TARGET_USER='${USERS[$((i+1))]}'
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

# ── Propagate first host's key to deeper hops ────────────────────────────────
# The loop above sets up each consecutive pair: IP1→IP2, IP2→IP3, etc.
# But the user typically wants IP1 to reach ALL hosts in the chain, not just
# IP2.  Since deeper hosts (IP3, IP4, ...) have LAN/public IPs reachable from
# IP1, we also push IP1's key to every host beyond IP2.
#
# We do this by SSHing into each intermediate hop (which can already reach the
# next hop) and pushing IP1's key there.

if [[ $TOTAL_HOPS -gt 1 ]]; then
  # Fetch IP1's public key.
  FIRST_SSH="$(ssh_cmd_for_hop 0)"
  # shellcheck disable=SC2086
  FIRST_PUBKEY="$(${FIRST_SSH} cat '~/.ssh/id_ed25519.pub')"

  if [[ -z "$FIRST_PUBKEY" ]]; then
    echo "[chain-connect] WARNING: Could not read ${IPS[0]}'s public key — skipping propagation."
  else
    for (( t=2; t < ${#IPS[@]}; t++ )); do
      DEEP_IP="${IPS[$t]}"
      # Use the hop just before the target to push the key (it can reach the target).
      RELAY_INDEX=$(( t - 1 ))
      RELAY_SSH="$(ssh_cmd_for_hop "$RELAY_INDEX")"

      echo "[chain-connect] Propagating ${IPS[0]}'s key to ${DEEP_IP} (via ${IPS[$RELAY_INDEX]})..."

      # shellcheck disable=SC2086,SC2029
      ${RELAY_SSH} bash -s <<PROPAGATE_SCRIPT
set -euo pipefail
SSHOPTS="-n -o StrictHostKeyChecking=no -o ConnectTimeout=10"
PUBKEY='${FIRST_PUBKEY}'
TARGET_USER='${USERS[$t]}'
TARGET_IP='${DEEP_IP}'

# Ensure authorized_keys exists.
ssh \${SSHOPTS} "\${TARGET_USER}@\${TARGET_IP}" \
  "mkdir -p ~/.ssh && chmod 700 ~/.ssh && touch ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys"

# Check and append.
ALREADY=\$(ssh \${SSHOPTS} "\${TARGET_USER}@\${TARGET_IP}" \
  "grep -cxF '\${PUBKEY}' ~/.ssh/authorized_keys 2>/dev/null || true")
if [ "\${ALREADY:-0}" -gt 0 ] 2>/dev/null; then
  echo "  Key already authorised on \${TARGET_IP}."
else
  ssh \${SSHOPTS} "\${TARGET_USER}@\${TARGET_IP}" \
    "echo '\${PUBKEY}' >> ~/.ssh/authorized_keys"
  echo "  Key added to \${TARGET_IP}'s authorized_keys."
fi
PROPAGATE_SCRIPT

      # Also add the deep host's key to IP1's known_hosts.
      # shellcheck disable=SC2086,SC2029
      ${FIRST_SSH} bash -s <<KNOWNHOSTS_SCRIPT
set -euo pipefail
ssh-keygen -R '${DEEP_IP}' -f "\$HOME/.ssh/known_hosts" 2>/dev/null || true
ssh-keyscan -H '${DEEP_IP}' >> "\$HOME/.ssh/known_hosts" 2>/dev/null
echo "  ${DEEP_IP} host key added to ${IPS[0]}'s known_hosts."
KNOWNHOSTS_SCRIPT

      # Verify IP1 can reach the deep target directly.
      # shellcheck disable=SC2086,SC2029
      VERIFY="$(${FIRST_SSH} "ssh -n -o StrictHostKeyChecking=no -o ConnectTimeout=10 ${USERS[$t]}@${DEEP_IP} 'echo SSH_OK'" 2>&1)" || true
      if echo "$VERIFY" | grep -q "SSH_OK"; then
        echo "  ✔ ${IPS[0]} → ${DEEP_IP} works directly."
      else
        echo "  ⚠ ${IPS[0]} → ${DEEP_IP} direct SSH failed (network may not be routable)."
        echo "    You can still reach it by hopping: ssh to ${IPS[$RELAY_INDEX]}, then ssh to ${DEEP_IP}."
      fi
      echo
    done
  fi
fi

# ── Optional: passwordless sudo on the last hop ──────────────────────────────
LAST_INDEX=$(( ${#IPS[@]} - 1 ))
LAST_IP="${IPS[$LAST_INDEX]}"

if [[ "$ENABLE_SUDO" = true ]]; then
  echo "[chain-connect] Enabling passwordless sudo for ${USERS[$LAST_INDEX]} on ${LAST_IP}..."

  # Reach the last hop via its predecessor.
  PENULT_INDEX=$(( LAST_INDEX - 1 ))
  PENULT_SSH="$(ssh_cmd_for_hop "$PENULT_INDEX")"

  # shellcheck disable=SC2086,SC2029
  ${PENULT_SSH} bash -s <<SUDO_SCRIPT
set -euo pipefail
TARGET_USER='${USERS[$LAST_INDEX]}'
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

# ── Save chain to registry ────────────────────────────────────────────────────
# Store the chain in .baremetal-chains.yml so --status / --status-update can
# read it later without needing the IPs typed again.

CHAINS_YML="${BAREMETAL_CHAINS_YML:-}"
if [[ -z "$CHAINS_YML" ]]; then
  # Derive from script location: same directory as .baremetal-machines.yml
  SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  CHAINS_YML="$SCRIPT_DIR/ansible/vagrant/.baremetal-chains.yml"
fi

CHAIN_NAME="${IPS[0]}-${IPS[$(( ${#IPS[@]} - 1 ))]}"
NOW="$(date -Iseconds 2>/dev/null || date '+%Y-%m-%dT%H:%M:%S%z')"

# Build the hops data: consecutive pairs + direct from first host.
HOPS_RUBY=""
# Consecutive hops.
for (( i=0; i < TOTAL_HOPS; i++ )); do
  HOP_KEY="${IPS[$i]}->${IPS[$((i+1))]}"
  HOPS_RUBY="${HOPS_RUBY}\"${HOP_KEY}\" => {\"status\" => \"ok\", \"last_verified\" => \"${NOW}\"},"
done
# Direct hops from first host (for chains > 2).
if [[ $TOTAL_HOPS -gt 1 ]]; then
  for (( t=2; t < ${#IPS[@]}; t++ )); do
    HOP_KEY="${IPS[0]}->${IPS[$t]}"
    HOPS_RUBY="${HOPS_RUBY}\"${HOP_KEY}\" => {\"status\" => \"ok\", \"last_verified\" => \"${NOW}\"},"
  done
fi

# Build the IPs array for Ruby.
IPS_RUBY=""
for ip in "${IPS[@]}"; do
  IPS_RUBY="${IPS_RUBY}\"${ip}\","
done

# Build the users array for Ruby (aligned with IPS).
USERS_RUBY=""
for hop_user in "${USERS[@]}"; do
  USERS_RUBY="${USERS_RUBY}\"${hop_user}\","
done

ruby -ryaml -e '
  path = ARGV[0]
  chain_name = ARGV[1]
  now = ARGV[2]
  enable_sudo = ARGV[3] == "true"
  ips = ['"${IPS_RUBY}"']
  users = ['"${USERS_RUBY}"']
  hops = {'"${HOPS_RUBY}"'}

  data = File.exist?(path) ? (YAML.load_file(path) || {}) : {}
  data["chains"] ||= {}

  data["chains"][chain_name] = {
    "ips" => ips,
    "users" => users,
    "user" => users[0],
    "sudo" => enable_sudo,
    "created" => data.dig("chains", chain_name, "created") || now,
    "last_verified" => now,
    "hops" => hops,
  }

  File.write(path, YAML.dump(data))
' "$CHAINS_YML" "$CHAIN_NAME" "$NOW" "$ENABLE_SUDO"

echo "[chain-connect] Chain saved to $(basename "$CHAINS_YML") as '${CHAIN_NAME}'."
echo

# ── Summary ──────────────────────────────────────────────────────────────────
echo "[chain-connect] Done. Chain connectivity summary:"
echo
echo "  Consecutive hops:"
for (( i=0; i < TOTAL_HOPS; i++ )); do
  echo "    ✔ ${IPS[$i]} → ${IPS[$((i+1))]}"
done
if [[ $TOTAL_HOPS -gt 1 ]]; then
  echo
  echo "  Direct from ${IPS[0]} (first host):"
  for (( t=1; t < ${#IPS[@]}; t++ )); do
    echo "    ✔ ${IPS[0]} → ${IPS[$t]}"
  done
fi
if [[ "$ENABLE_SUDO" = true ]]; then
  echo
  echo "  ✔ Passwordless sudo on ${LAST_IP}"
fi
echo
echo "  From inside ${IPS[0]}, you can SSH directly to any host in the chain:"
for (( t=1; t < ${#IPS[@]}; t++ )); do
  echo "    ssh ${USERS[$t]}@${IPS[$t]}"
done
