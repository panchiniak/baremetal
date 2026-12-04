# baremetal install-dependencies — bootstrap the host so that `baremetal up`
# works on a fresh clone, without running the legacy install.sh.
#
# Installs (only when missing): ruby, Vagrant (HashiCorp apt repo),
# VirtualBox, and small helper tools; ensures the operator has an SSH key;
# creates ansible/vagrant/.env and ansible/vagrant/data.
# Idempotent: existing .env values are never overwritten.

baremetal_idep_log() {
  printf '[baremetal-install] %s\n' "$1"
}

baremetal_idep_usage() {
  cat <<'EOF'
Usage: baremetal install-dependencies [--low-stamina|--high-stamina] [--skip-vagrant]

Installs whatever is missing so that `baremetal up <name>` can complete on a
fresh machine (Debian/Ubuntu hosts; uses sudo for apt when not root).

  --high-stamina   Global VM sizing written to .env: 1/3 RAM, 1/2 CPUs, 1/3 disk (default).
  --low-stamina    Global VM sizing written to .env: 1/6 RAM, 1/3 CPUs, 1/6 disk.
  --skip-vagrant   Do not install Vagrant / VirtualBox.
  -h, --help       Show this help.

Existing values in ansible/vagrant/.env are preserved.  The legacy
./install.sh keeps working independently.
EOF
}

# Run a command as root (directly, or through sudo).
baremetal_idep_root() {
  if [ "$(id -u)" -eq 0 ]; then
    "$@"
  else
    sudo "$@"
  fi
}

# Run a command as the target (non-root) user.
baremetal_idep_as_user() {
  if [ "$(id -u)" -eq 0 ] && [ "$IDEP_USER" != "root" ]; then
    runuser -u "$IDEP_USER" -- "$@"
  else
    "$@"
  fi
}

baremetal_idep_detect_interface() {
  local iface
  command -v ip >/dev/null 2>&1 || return 1
  iface=$(ip route show default 2>/dev/null | awk '/default/ {print $5; exit}')
  if [ -z "$iface" ]; then
    iface=$(ip -o link show up 2>/dev/null | awk -F': ' '$2 != "lo" {print $2; exit}')
  fi
  [ -n "$iface" ] && [ "$iface" != "lo" ] || return 1
  echo "$iface"
}

baremetal_idep_detect_netmask() {
  local iface=$1 prefix mask
  prefix=$(ip -o -4 addr show dev "$iface" 2>/dev/null | awk '{print $4}' | cut -d/ -f2 | head -n1)
  if [ -z "$prefix" ] || [ "$prefix" -lt 1 ] || [ "$prefix" -gt 32 ]; then
    return 1
  fi
  mask=$(( (0xFFFFFFFF << (32 - prefix)) & 0xFFFFFFFF ))
  printf '%d.%d.%d.%d\n' \
    $(( (mask >> 24) & 255 )) $(( (mask >> 16) & 255 )) \
    $(( (mask >> 8) & 255 ))  $(( mask & 255 ))
}

# Ratio helpers — same formulas as install.sh.  $1 = stamina (high|low).
baremetal_idep_vm_disk_gb() {
  local gb div=6
  gb=$(df / | awk 'NR==2 {print int($2 / 1024 / 1024)}')
  [ "$1" = "high" ] && div=3
  awk -v v="$gb" -v d="$div" 'BEGIN { printf "%.0f\n", v / d + 0.5 }'
}

baremetal_idep_vm_memory_mb() {
  local mb div=6
  mb=$(( $(awk '/MemTotal/ {print $2}' /proc/meminfo) / 1024 ))
  [ "$1" = "high" ] && div=3
  awk -v v="$mb" -v d="$div" 'BEGIN { printf "%.0f\n", v / d + 0.5 }'
}

baremetal_idep_vm_cpus() {
  local n div=3
  n=$(nproc 2>/dev/null || echo 1)
  [ "$1" = "high" ] && div=2
  awk -v v="$n" -v d="$div" 'BEGIN { printf "%.0f\n", v / d + 0.5 }'
}

# Set KEY=VALUE in the env file only when KEY is absent (or $4 == force).
baremetal_idep_env_set() {
  local file=$1 key=$2 value=$3 mode=${4:-keep}
  if grep -q "^${key}=" "$file"; then
    if [ "$mode" = "force" ]; then
      baremetal_idep_log "Updating ${key} in $file."
      sed -i "s|^${key}=.*$|${key}=${value}|" "$file"
    else
      baremetal_idep_log "${key} already set in $file. Keeping it."
    fi
  else
    baremetal_idep_log "Adding ${key}=${value} to $file."
    echo "${key}=${value}" >> "$file"
  fi
}

baremetal_idep_install_vagrant() {
  if command -v vagrant >/dev/null 2>&1; then
    baremetal_idep_log "Vagrant already installed at $(command -v vagrant). Skipping."
    return 0
  fi

  baremetal_idep_log "Installing Vagrant via the HashiCorp apt repository."
  local codename arch
  codename=$(grep -oP '(?<=UBUNTU_CODENAME=).*' /etc/os-release 2>/dev/null || true)
  [ -n "$codename" ] || codename=$(lsb_release -cs 2>/dev/null || true)
  [ -n "$codename" ] || codename=$(grep -oP '(?<=VERSION_CODENAME=).*' /etc/os-release 2>/dev/null || true)
  if [ -z "$codename" ]; then
    baremetal_idep_log "ERROR: could not determine the distribution codename."
    return 1
  fi
  arch=$(dpkg --print-architecture)

  wget -qO- https://apt.releases.hashicorp.com/gpg | gpg --dearmor \
    | baremetal_idep_root tee /usr/share/keyrings/hashicorp-archive-keyring.gpg >/dev/null
  echo "deb [arch=${arch} signed-by=/usr/share/keyrings/hashicorp-archive-keyring.gpg] https://apt.releases.hashicorp.com ${codename} main" \
    | baremetal_idep_root tee /etc/apt/sources.list.d/hashicorp.list >/dev/null

  baremetal_idep_root apt-get update
  baremetal_idep_root apt-get install -y vagrant
  baremetal_idep_log "Vagrant installed: $(vagrant --version)"
}

baremetal_idep_install_virtualbox() {
  if command -v VBoxManage >/dev/null 2>&1; then
    baremetal_idep_log "VirtualBox already installed ($(VBoxManage --version 2>/dev/null)). Skipping."
    return 0
  fi
  baremetal_idep_log "Installing VirtualBox."
  baremetal_idep_root apt-get install -y virtualbox
}

# The Vagrantfile uses `vm.disksize.size`, provided by the vagrant-disksize
# plugin.  Plugins are per-user, so install it as the operator, not root.
baremetal_idep_install_vagrant_plugins() {
  command -v vagrant >/dev/null 2>&1 || return 0
  if baremetal_idep_as_user vagrant plugin list 2>/dev/null | grep -q '^vagrant-disksize '; then
    baremetal_idep_log "Vagrant plugin vagrant-disksize already installed. Skipping."
    return 0
  fi
  baremetal_idep_log "Installing Vagrant plugin vagrant-disksize."
  baremetal_idep_as_user vagrant plugin install vagrant-disksize
}

baremetal_run_install_dependencies() {
  local stamina="high" skip_vagrant=false

  while [ "$#" -gt 0 ]; do
    case "$1" in
      --high-stamina) stamina="high" ;;
      --low-stamina)  stamina="low" ;;
      --skip-vagrant) skip_vagrant=true ;;
      -h|--help) baremetal_idep_usage; return 0 ;;
      *)
        baremetal_idep_log "Unknown option: $1"
        baremetal_idep_usage
        exit 1
        ;;
    esac
    shift
  done

  if ! command -v apt-get >/dev/null 2>&1; then
    baremetal_idep_log "ERROR: only apt-based hosts (Debian/Ubuntu) are supported by install-dependencies."
    baremetal_idep_log "Install ruby, Vagrant and VirtualBox manually, then create ansible/vagrant/.env."
    exit 1
  fi

  # Target (non-root) user that will own keys and .env.
  IDEP_USER="${SUDO_USER:-$(id -un)}"
  if [ "$IDEP_USER" = "root" ]; then
    baremetal_idep_log "ERROR: run this as your regular user (it calls sudo when needed), not as root."
    exit 1
  fi
  local user_home
  user_home=$(getent passwd "$IDEP_USER" | cut -d: -f6)
  if [ -z "$user_home" ]; then
    baremetal_idep_log "ERROR: user '$IDEP_USER' not found."
    exit 1
  fi

  if [ "$(id -u)" -ne 0 ] && ! command -v sudo >/dev/null 2>&1; then
    baremetal_idep_log "ERROR: sudo is required when not running as root."
    exit 1
  fi

  # Load config defaults (VM_BOX and optional VM_* overrides).
  local VM_BOX="ubuntu/jammy64" VM_DISK_SIZE="" VM_MEMORY="" VM_CPUS=""
  if [ -f "$BAREMETAL_ROOT/config" ]; then
    # shellcheck source=/dev/null
    source "$BAREMETAL_ROOT/config"
  fi

  # 1. Base packages (only the missing ones).
  local pkgs=() tool
  for tool in "ruby:ruby" "wget:wget" "gpg:gnupg" "ssh-keygen:openssh-client" "ip:iproute2"; do
    command -v "${tool%%:*}" >/dev/null 2>&1 || pkgs+=("${tool##*:}")
  done
  if [ "${#pkgs[@]}" -gt 0 ]; then
    baremetal_idep_log "Installing packages: ${pkgs[*]}"
    baremetal_idep_root apt-get update
    baremetal_idep_root apt-get install -y ca-certificates "${pkgs[@]}"
  else
    baremetal_idep_log "ruby and helper tools already installed. Skipping."
  fi

  # 2. Vagrant + VirtualBox.
  if [ "$skip_vagrant" = false ]; then
    baremetal_idep_install_vagrant || exit 1
    baremetal_idep_install_virtualbox || exit 1
  else
    baremetal_idep_log "Skipping Vagrant/VirtualBox installation as requested."
  fi

  baremetal_idep_install_vagrant_plugins || exit 1

  # 3. Operator SSH key (the Vagrantfile authorizes it inside every guest).
  if [ ! -f "$user_home/.ssh/id_rsa.pub" ] && [ ! -f "$user_home/.ssh/id_ed25519.pub" ]; then
    baremetal_idep_log "Generating SSH key pair for $IDEP_USER."
    baremetal_idep_as_user install -d -m 700 "$user_home/.ssh"
    if [ -f "$user_home/.ssh/id_rsa" ]; then
      baremetal_idep_as_user sh -c "ssh-keygen -y -f '$user_home/.ssh/id_rsa' > '$user_home/.ssh/id_rsa.pub'"
    else
      baremetal_idep_as_user ssh-keygen -q -t rsa -b 4096 -N "" -f "$user_home/.ssh/id_rsa"
    fi
  else
    baremetal_idep_log "SSH key already present. Skipping."
  fi

  # 4. Shared data dir and .env.
  baremetal_idep_as_user mkdir -p "$VAGRANT_DIR/data"
  baremetal_idep_as_user touch "$ENV_FILE"

  baremetal_idep_env_set "$ENV_FILE" HOST_USER_NAME "$IDEP_USER"

  local bridge netmask
  if bridge=$(baremetal_idep_detect_interface); then
    baremetal_idep_env_set "$ENV_FILE" PUBLIC_NETWORK_BRIDGE "$bridge"
    if netmask=$(baremetal_idep_detect_netmask "$bridge"); then
      baremetal_idep_env_set "$ENV_FILE" PUBLIC_NETWORK_NETMASK "$netmask"
    fi
  else
    baremetal_idep_log "WARNING: no active network interface detected; set PUBLIC_NETWORK_BRIDGE in $ENV_FILE manually."
  fi

  baremetal_idep_env_set "$ENV_FILE" VM_BOX "$VM_BOX"
  [ -n "$VM_DISK_SIZE" ] || VM_DISK_SIZE=$(baremetal_idep_vm_disk_gb "$stamina")
  [ -n "$VM_MEMORY" ]    || VM_MEMORY=$(baremetal_idep_vm_memory_mb "$stamina")
  [ -n "$VM_CPUS" ]      || VM_CPUS=$(baremetal_idep_vm_cpus "$stamina")
  # Accept both "100" and "100GB" from config.
  VM_DISK_SIZE="${VM_DISK_SIZE%GB}GB"
  baremetal_idep_env_set "$ENV_FILE" VM_DISK_SIZE "$VM_DISK_SIZE"
  baremetal_idep_env_set "$ENV_FILE" VM_MEMORY "$VM_MEMORY"
  baremetal_idep_env_set "$ENV_FILE" VM_CPUS "$VM_CPUS"

  baremetal_idep_log "Dependencies ready. Try: baremetal up <name> --fixed-ip-public"
}
