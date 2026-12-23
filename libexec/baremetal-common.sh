#!/usr/bin/env bash

baremetal_init_context() {
  local common_dir
  common_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

  BAREMETAL_ROOT="$(cd "$common_dir/.." && pwd)"
  VAGRANT_DIR="$BAREMETAL_ROOT/ansible/vagrant"
  MACHINES_YML="$VAGRANT_DIR/.baremetal-machines.yml"
  CHAINS_YML="$VAGRANT_DIR/.baremetal-chains.yml"
  ENV_FILE="$VAGRANT_DIR/.env"

  # shellcheck source=libexec/baremetal-chain-format.sh
  source "$common_dir/baremetal-chain-format.sh"

  BAREMETAL_CLR_YELLOW=""
  BAREMETAL_CLR_GREEN=""
  BAREMETAL_CLR_WHITE=""
  BAREMETAL_CLR_RESET=""
}

baremetal_init_colors() {
  if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
    BAREMETAL_CLR_YELLOW=$'\033[33m'
    BAREMETAL_CLR_GREEN=$'\033[32m'
    BAREMETAL_CLR_WHITE=$'\033[37m'
    BAREMETAL_CLR_RESET=$'\033[0m'
  fi
}

baremetal_log() {
  printf '[baremetal] %s\n' "$1"
}

baremetal_detect_vagrant() {
  if command -v vagrant >/dev/null 2>&1; then
    command -v vagrant
    return 0
  fi
  return 1
}

# ─── YAML helpers (ruby-backed) ───────────────────────────────────────────────

baremetal_yaml_exists() {
  [ -f "$MACHINES_YML" ]
}

baremetal_yaml_init() {
  if ! baremetal_yaml_exists; then
    mkdir -p "$(dirname "$MACHINES_YML")"
    ruby -ryaml -e 'puts YAML.dump({"machines" => {}})' > "$MACHINES_YML"
    baremetal_log "Initialized machine registry: $MACHINES_YML"
  fi
}

# Outputs the list of machine names, one per line.
baremetal_yaml_list_names() {
  if ! baremetal_yaml_exists; then
    return 0
  fi
  ruby -ryaml -e '
    data = YAML.load_file(ARGV[0])
    machines = data["machines"] || {}
    machines.each_key { |k| puts k }
  ' "$MACHINES_YML" 2>/dev/null
}

# Check if a machine name exists. Returns 0 if it does, 1 otherwise.
baremetal_yaml_machine_exists() {
  local name="$1"
  if ! baremetal_yaml_exists; then
    return 1
  fi
  local found
  found="$(ruby -ryaml -e '
    data = YAML.load_file(ARGV[0])
    machines = data["machines"] || {}
    puts machines.key?(ARGV[1]) ? "yes" : "no"
  ' "$MACHINES_YML" "$name" 2>/dev/null)"
  [ "$found" = "yes" ]
}

# Get the fixed_ip for a machine (empty if none).
baremetal_yaml_get_fixed_ip() {
  local name="$1"
  if ! baremetal_yaml_exists; then
    return 0
  fi
  ruby -ryaml -e '
    data = YAML.load_file(ARGV[0])
    machines = data["machines"] || {}
    cfg = machines[ARGV[1]]
    if cfg && cfg["fixed_ip"]
      puts cfg["fixed_ip"]
    end
  ' "$MACHINES_YML" "$name" 2>/dev/null
}

# Get all fixed IPs used across all machines (one per line).
baremetal_yaml_all_fixed_ips() {
  if ! baremetal_yaml_exists; then
    return 0
  fi
  ruby -ryaml -e '
    data = YAML.load_file(ARGV[0])
    machines = data["machines"] || {}
    machines.each do |name, cfg|
      puts cfg["fixed_ip"] if cfg["fixed_ip"]
    end
  ' "$MACHINES_YML" 2>/dev/null
}

# Set (or clear) the fixed_ip field for a machine.
baremetal_yaml_set_fixed_ip() {
  local name="$1"
  local ip="$2"
  if ! baremetal_yaml_exists; then
    return 1
  fi
  ruby -ryaml -e '
    data = YAML.load_file(ARGV[0])
    machines = data["machines"] || {}
    cfg = machines[ARGV[1]]
    exit 1 if cfg.nil?
    if ARGV[2].to_s.empty?
      cfg.delete("fixed_ip")
    else
      cfg["fixed_ip"] = ARGV[2]
    end
    File.write(ARGV[0], YAML.dump(data))
  ' "$MACHINES_YML" "$name" "$ip" 2>/dev/null
}

# Print the machine name(s) that own a given private fixed_ip (empty if free).
baremetal_yaml_find_fixed_ip_owner() {
  local ip="$1"
  if ! baremetal_yaml_exists; then
    return 0
  fi
  ruby -ryaml -e '
    data = YAML.load_file(ARGV[0])
    machines = data["machines"] || {}
    machines.each do |name, cfg|
      puts name if cfg["fixed_ip"] == ARGV[1]
    end
  ' "$MACHINES_YML" "$ip" 2>/dev/null
}

# Get the fixed_ip_public for a machine (empty if none).
baremetal_yaml_get_fixed_ip_public() {
  local name="$1"
  if ! baremetal_yaml_exists; then
    return 0
  fi
  ruby -ryaml -e '
    data = YAML.load_file(ARGV[0])
    machines = data["machines"] || {}
    cfg = machines[ARGV[1]]
    if cfg && cfg["fixed_ip_public"]
      puts cfg["fixed_ip_public"]
    end
  ' "$MACHINES_YML" "$name" 2>/dev/null
}

# List "name ip" pairs for every machine with a static public IP
# (DHCP entries are excluded: they can never conflict).
baremetal_yaml_all_fixed_ip_publics() {
  if ! baremetal_yaml_exists; then
    return 0
  fi
  ruby -ryaml -e '
    data = YAML.load_file(ARGV[0])
    machines = data["machines"] || {}
    machines.each do |name, cfg|
      ip = cfg["fixed_ip_public"]
      puts "#{name} #{ip}" if ip && ip != "dhcp"
    end
  ' "$MACHINES_YML" 2>/dev/null
}

# Set (or clear) the fixed_ip_public field for a machine.
# The value is either "dhcp" or a static IPv4 address.
baremetal_yaml_set_fixed_ip_public() {
  local name="$1"
  local ip="$2"
  if ! baremetal_yaml_exists; then
    return 1
  fi
  ruby -ryaml -e '
    data = YAML.load_file(ARGV[0])
    machines = data["machines"] || {}
    cfg = machines[ARGV[1]]
    exit 1 if cfg.nil?
    if ARGV[2].to_s.empty?
      cfg.delete("fixed_ip_public")
    else
      cfg["fixed_ip_public"] = ARGV[2]
    end
    File.write(ARGV[0], YAML.dump(data))
  ' "$MACHINES_YML" "$name" "$ip" 2>/dev/null
}

# Get the stamina level for a machine (empty if none).
baremetal_yaml_get_stamina() {
  local name="$1"
  if ! baremetal_yaml_exists; then
    return 0
  fi
  ruby -ryaml -e '
    data = YAML.load_file(ARGV[0])
    machines = data["machines"] || {}
    cfg = machines[ARGV[1]]
    if cfg && cfg["stamina"]
      puts cfg["stamina"]
    end
  ' "$MACHINES_YML" "$name" 2>/dev/null
}

# Set (or clear) the stamina field for a machine ("high" or "low").
baremetal_yaml_set_stamina() {
  local name="$1"
  local level="$2"
  if ! baremetal_yaml_exists; then
    return 1
  fi
  ruby -ryaml -e '
    data = YAML.load_file(ARGV[0])
    machines = data["machines"] || {}
    cfg = machines[ARGV[1]]
    exit 1 if cfg.nil?
    if ARGV[2].to_s.empty?
      cfg.delete("stamina")
    else
      cfg["stamina"] = ARGV[2]
    end
    File.write(ARGV[0], YAML.dump(data))
  ' "$MACHINES_YML" "$name" "$level" 2>/dev/null
}

# Validate an IPv4 address (exactly four octets, each 0-255).
baremetal_validate_ipv4() {
  echo "$1" | awk -F. '
    NF == 4 && $0 ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ {
      ok = 1
      for (i = 1; i <= 4; i++) if ($i < 0 || $i > 255) ok = 0
      if (ok) exit 0
    }
    { exit 1 }'
}

# Get all ports used across all machines (one port per line).
baremetal_yaml_all_ports() {
  if ! baremetal_yaml_exists; then
    return 0
  fi
  ruby -ryaml -e '
    data = YAML.load_file(ARGV[0])
    machines = data["machines"] || {}
    machines.each do |name, cfg|
      cfg.each do |key, val|
        puts val if key.include?("_port")
      end
    end
  ' "$MACHINES_YML" 2>/dev/null
}

# Get a specific machine's YAML as key: value lines.
baremetal_yaml_get_machine() {
  local name="$1"
  if ! baremetal_yaml_exists; then
    return 1
  fi
  ruby -ryaml -e '
    data = YAML.load_file(ARGV[0])
    machines = data["machines"] || {}
    cfg = machines[ARGV[1]]
    if cfg.nil?
      exit 1
    end
    cfg.each { |k, v| puts "#{k}: #{v}" }
  ' "$MACHINES_YML" "$name" 2>/dev/null
}

# Add or update a machine entry in the YAML file.
baremetal_yaml_put_machine() {
  local name="$1"
  local ssh_port="$2"
  local host_port_80="$3"
  local host_port_443="$4"
  local host_port_8080="$5"
  local host_port_8081="$6"
  local host_port_9001="$7"
  local host_port_8983="$8"
  local host_port_8890="$9"
  local host_port_8585="${10}"
  local host_port_8443="${11}"
  local host_port_5000="${12}"

  baremetal_yaml_init

  ruby -ryaml -e '
    data = YAML.load_file(ARGV[0])
    data["machines"] ||= {}
    data["machines"][ARGV[1]] = {
      "ssh_port"       => ARGV[2].to_i,
      "host_port_80"   => ARGV[3].to_i,
      "host_port_443"  => ARGV[4].to_i,
      "host_port_8080" => ARGV[5].to_i,
      "host_port_8081" => ARGV[6].to_i,
      "host_port_9001" => ARGV[7].to_i,
      "host_port_8983" => ARGV[8].to_i,
      "host_port_8890" => ARGV[9].to_i,
      "host_port_8585" => ARGV[10].to_i,
      "host_port_8443" => ARGV[11].to_i,
      "host_port_5000" => ARGV[12].to_i,
    }
    File.write(ARGV[0], YAML.dump(data))
  ' "$MACHINES_YML" "$name" \
    "$ssh_port" "$host_port_80" "$host_port_443" \
    "$host_port_8080" "$host_port_8081" "$host_port_9001" \
    "$host_port_8983" "$host_port_8890" "$host_port_8585" \
    "$host_port_8443" "$host_port_5000"
}

# Remove a machine from the YAML file.
baremetal_yaml_remove_machine() {
  local name="$1"
  if ! baremetal_yaml_exists; then
    return 1
  fi
  ruby -ryaml -e '
    data = YAML.load_file(ARGV[0])
    machines = data["machines"] || {}
    if machines.delete(ARGV[1]).nil?
      exit 1
    end
    File.write(ARGV[0], YAML.dump(data))
  ' "$MACHINES_YML" "$name" 2>/dev/null
}

# ─── Port allocation ──────────────────────────────────────────────────────────

# Base ports mirror the Vagrantfile defaults.
baremetal_base_ports() {
  local web_std="${1:-true}"
  if [ "$web_std" = "true" ]; then
    echo "2222 80 443 8282 8383 9004 9191 8890 8585 9443 5000"
  else
    echo "2222 8080 8443 8282 8383 9004 9191 8890 8585 9443 5000"
  fi
}

# Check if a port is already used by any machine.
baremetal_port_used() {
  local port="$1"
  if baremetal_yaml_all_ports | grep -qx "$port"; then
    return 0
  fi
  return 1
}

# Second gate on top of the registry: check whether a TCP port is currently
# listened on by anything on the host (another baremetal installation's VMs,
# unrelated services, ...). The registry only knows this installation's
# machines, so ports held by foreign listeners would otherwise be allocated
# again and make 'vagrant up' fail with a forwarded-port collision.
# Returns 0 (in use) when a listener is found, 1 otherwise. Degrades to 1
# (assume free, registry-only behaviour) when 'ss' is not available.
baremetal_port_listening() {
  local port="$1"
  if ! command -v ss >/dev/null 2>&1; then
    return 1
  fi
  # ss -ltnH prints e.g. '0.0.0.0:2222' or '[::]:2222' in the Local
  # Address:Port column (field 4). Strip a leading '[' and match the
  # trailing ':port' so both IPv4 and IPv6 listeners are caught.
  ss -ltnH 2>/dev/null | awk '{print $4}' | sed 's/^\[//' | grep -qx ".*:${port}$"
}

# A port is unavailable when this registry already uses it or something on
# the host is currently listening on it.
baremetal_port_unavailable() {
  baremetal_port_used "$1" || baremetal_port_listening "$1"
}

# Allocate the next free host port starting from candidate, skipping ports
# already used by this registry and ports currently listened on by anything
# on the host. If the upward search hits the 65535 ceiling it wraps and
# searches downward from 65534.
baremetal_next_free_port() {
  local candidate="$1"
  local port="$candidate"

  while [ "$port" -le 65535 ] && baremetal_port_unavailable "$port"; do
    port=$((port + 1))
  done

  if [ "$port" -le 65535 ]; then
    echo "$port"
    return 0
  fi

  # Wrapped past the ceiling: search downward from 65534.
  port=65534
  while [ "$port" -ge 1024 ] && baremetal_port_unavailable "$port"; do
    port=$((port - 1))
  done
  if [ "$port" -lt 1024 ]; then
    baremetal_log "ERROR: No free ports available (searched 1024–65535)"
    return 1
  fi
  echo "$port"
  return 0
}

# Allocate all ports for a new machine.
# Outputs 10 space-separated port numbers.
baremetal_allocate_ports() {
  local web_std="${1:-true}"

  # If no machines exist yet, start from the base ports. The candidates
  # still go through baremetal_next_free_port so the second gate (live
  # listening sockets) applies to the very first machine too: another
  # baremetal installation or an unrelated service on the same host may
  # already hold the base ports.
  if ! baremetal_yaml_exists || [ -z "$(baremetal_yaml_list_names)" ]; then
    local bases b_ssh b_80 b_443 b_8080 b_8081 b_9001 b_8983 b_8890 b_8585 b_8443 b_5000
    bases="$(baremetal_base_ports "$web_std")"
    # shellcheck disable=SC2086
    read -r b_ssh b_80 b_443 b_8080 b_8081 b_9001 b_8983 b_8890 b_8585 b_8443 b_5000 <<< "$bases"
    echo "$(baremetal_next_free_port "$b_ssh") $(baremetal_next_free_port "$b_80") $(baremetal_next_free_port "$b_443") $(baremetal_next_free_port "$b_8080") $(baremetal_next_free_port "$b_8081") $(baremetal_next_free_port "$b_9001") $(baremetal_next_free_port "$b_8983") $(baremetal_next_free_port "$b_8890") $(baremetal_next_free_port "$b_8585") $(baremetal_next_free_port "$b_8443") $(baremetal_next_free_port "$b_5000")"
    return
  fi

  # Find the max used port for each port type and add 1.
  local max_ssh max_80 max_443 max_8080 max_8081 max_9001 max_8983 max_8890 max_8585 max_8443 max_5000
  max_ssh=2222; max_80=80; max_443=443; max_8080=8282; max_8081=8383
  max_9001=9004; max_8983=9191; max_8890=8890; max_8585=8585; max_8443=9443
  max_5000=5000

  # Read all existing ports to find max per guest-port mapping.
  # Since we store them with semantic keys, we can iterate machines.
  if baremetal_yaml_exists; then
    while IFS= read -r name; do
      [ -z "$name" ] && continue
      local cfg
      cfg="$(baremetal_yaml_get_machine "$name")"
      local ssh_p; ssh_p=$(echo "$cfg" | grep '^ssh_port:' | awk '{print $2}')
      local p80; p80=$(echo "$cfg" | grep '^host_port_80:' | awk '{print $2}')
      local p443; p443=$(echo "$cfg" | grep '^host_port_443:' | awk '{print $2}')
      local p8080; p8080=$(echo "$cfg" | grep '^host_port_8080:' | awk '{print $2}')
      local p8081; p8081=$(echo "$cfg" | grep '^host_port_8081:' | awk '{print $2}')
      local p9001; p9001=$(echo "$cfg" | grep '^host_port_9001:' | awk '{print $2}')
      local p8983; p8983=$(echo "$cfg" | grep '^host_port_8983:' | awk '{print $2}')
      local p8890; p8890=$(echo "$cfg" | grep '^host_port_8890:' | awk '{print $2}')
      local p8585; p8585=$(echo "$cfg" | grep '^host_port_8585:' | awk '{print $2}')
      local p8443; p8443=$(echo "$cfg" | grep '^host_port_8443:' | awk '{print $2}')
      local p5000; p5000=$(echo "$cfg" | grep '^host_port_5000:' | awk '{print $2}')
      [ -n "$ssh_p" ] && [ "$ssh_p" -gt "$max_ssh" ] && max_ssh="$ssh_p"
      [ -n "$p80" ] && [ "$p80" -gt "$max_80" ] && max_80="$p80"
      [ -n "$p443" ] && [ "$p443" -gt "$max_443" ] && max_443="$p443"
      [ -n "$p8080" ] && [ "$p8080" -gt "$max_8080" ] && max_8080="$p8080"
      [ -n "$p8081" ] && [ "$p8081" -gt "$max_8081" ] && max_8081="$p8081"
      [ -n "$p9001" ] && [ "$p9001" -gt "$max_9001" ] && max_9001="$p9001"
      [ -n "$p8983" ] && [ "$p8983" -gt "$max_8983" ] && max_8983="$p8983"
      [ -n "$p8890" ] && [ "$p8890" -gt "$max_8890" ] && max_8890="$p8890"
      [ -n "$p8585" ] && [ "$p8585" -gt "$max_8585" ] && max_8585="$p8585"
      [ -n "$p8443" ] && [ "$p8443" -gt "$max_8443" ] && max_8443="$p8443"
      [ -n "$p5000" ] && [ "$p5000" -gt "$max_5000" ] && max_5000="$p5000"
    done <<< "$(baremetal_yaml_list_names)"
  fi

  local n_ssh n_80 n_443 n_8080 n_8081 n_9001 n_8983 n_8890 n_8585 n_8443 n_5000
  n_ssh=$(baremetal_next_free_port "$((max_ssh + 1))")
  n_80=$(baremetal_next_free_port "$((max_80 + 1))")
  n_443=$(baremetal_next_free_port "$((max_443 + 1))")
  n_8080=$(baremetal_next_free_port "$((max_8080 + 1))")
  n_8081=$(baremetal_next_free_port "$((max_8081 + 1))")
  n_9001=$(baremetal_next_free_port "$((max_9001 + 1))")
  n_8983=$(baremetal_next_free_port "$((max_8983 + 1))")
  n_8890=$(baremetal_next_free_port "$((max_8890 + 1))")
  n_8585=$(baremetal_next_free_port "$((max_8585 + 1))")
  n_8443=$(baremetal_next_free_port "$((max_8443 + 1))")
  n_5000=$(baremetal_next_free_port "$((max_5000 + 1))")

  echo "$n_ssh $n_80 $n_443 $n_8080 $n_8081 $n_9001 $n_8983 $n_8890 $n_8585 $n_8443 $n_5000"
}

# ─── Fixed IP allocation ──────────────────────────────────────────────────────

# VirtualBox host-only adapters default to 192.168.56.0/21 (192.168.56.0 –
# 192.168.63.255).  Within each /24 the .1 address is the host adapter,
# and .0 / .255 are network/broadcast.  We allocate guest IPs starting at
# 192.168.56.10, incrementing through the entire /21 range, skipping
# addresses already in the registry.

baremetal_allocate_fixed_ip() {
  local used_ips
  used_ips="$(baremetal_yaml_all_fixed_ips)"

  # Iterate 192.168.56.10 → 192.168.63.254, skipping .0, .1, .255.
  local subnet host_part ip
  for subnet in 56 57 58 59 60 61 62 63; do
    for host_part in $(seq 10 254); do
      ip="192.168.${subnet}.${host_part}"
      if ! echo "$used_ips" | grep -qxF "$ip"; then
        echo "$ip"
        return 0
      fi
    done
  done

  baremetal_log "ERROR: No free IPs available in 192.168.56.0/21 range."
  exit 1
}

# ─── Vagrant helpers ──────────────────────────────────────────────────────────

baremetal_vagrant_status() {
  local name="$1"
  local vagrant_cmd
  if ! vagrant_cmd="$(baremetal_detect_vagrant)"; then
    echo "unknown"
    return
  fi
  (
    cd "$VAGRANT_DIR"
    "$vagrant_cmd" status "$name" --machine-readable 2>/dev/null | \
      awk -F, -v n="$name" '$2 == n && $3 == "state" { state = $4 } END { print state }'
  )
}

baremetal_vagrant_ssh_config() {
  local name="$1"
  local vagrant_cmd
  if ! vagrant_cmd="$(baremetal_detect_vagrant)"; then
    baremetal_log "vagrant not found on PATH."
    return 1
  fi
  (
    cd "$VAGRANT_DIR"
    "$vagrant_cmd" ssh-config "$name" 2>/dev/null
  )
}

# ─── Commands ─────────────────────────────────────────────────────────────────

baremetal_run_up() {
  local name=""
  local use_fixed_ip=false
  local use_fixed_ip_public=""
  local fixed_ip_public_requested=false
  local use_stamina=""

  # Parse arguments: name and optional --fixed-ip / --fixed-ip-public / stamina flags.
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --fixed-ip)
        use_fixed_ip=true
        shift
        ;;
      --fixed-ip-public)
        use_fixed_ip_public="dhcp"
        fixed_ip_public_requested=true
        shift
        ;;
      --fixed-ip-public=*)
        use_fixed_ip_public="${1#*=}"
        fixed_ip_public_requested=true
        shift
        ;;
      --high-stamina)
        use_stamina="high"
        shift
        ;;
      --low-stamina)
        use_stamina="low"
        shift
        ;;
      -*)
        baremetal_log "Unknown option: $1"
        exit 1
        ;;
      *)
        if [ -z "$name" ]; then
          name="$1"
        else
          baremetal_log "Unexpected argument: $1"
          exit 1
        fi
        shift
        ;;
    esac
  done

  if [ -z "$name" ]; then
    baremetal_log "Usage: baremetal up <name> [--fixed-ip] [--fixed-ip-public[=<ip>]] [--high-stamina|--low-stamina]"
    baremetal_log "  <name>      Machine name (e.g. 'default', 'dev1', 'staging')"
    baremetal_log "  --fixed-ip  Assign a static private-network IP (192.168.56.0/21)"
    baremetal_log "              for direct VM-to-VM communication."
    baremetal_log "  --fixed-ip-public"
    baremetal_log "              Bridge the VM onto your LAN with an IP assigned by"
    baremetal_log "              your router's DHCP."
    baremetal_log "  --fixed-ip-public=<ip>"
    baremetal_log "              Bridge the VM onto your LAN with a static IP"
    baremetal_log "              (e.g. --fixed-ip-public=192.168.129.60)."
    baremetal_log "  --high-stamina | --low-stamina"
    baremetal_log "              Resource allocation for THIS machine (saved in the"
    baremetal_log "              registry; falls back to the global install.sh setting"
    baremetal_log "              when not set)."
    exit 1
  fi

  # Normalise and validate --fixed-ip-public.
  if [ "$fixed_ip_public_requested" = true ]; then
    case "$use_fixed_ip_public" in
      ""|dhcp|auto) use_fixed_ip_public="dhcp" ;;
      *)
        if ! baremetal_validate_ipv4 "$use_fixed_ip_public"; then
          baremetal_log "Invalid public IP: '$use_fixed_ip_public'"
          baremetal_log "Use --fixed-ip-public (DHCP from your router) or"
          baremetal_log "--fixed-ip-public=<IPv4> (e.g. --fixed-ip-public=192.168.129.60)."
          exit 1
        fi
        ;;
    esac
  fi

  if ! baremetal_detect_vagrant >/dev/null 2>&1; then
    baremetal_log "Vagrant is not installed or not in PATH."
    exit 1
  fi

  if [ ! -d "$VAGRANT_DIR" ]; then
    baremetal_log "Vagrant directory not found: $VAGRANT_DIR"
    baremetal_log "Run 'install.sh' first to set up the environment."
    exit 1
  fi

  baremetal_yaml_init

  # Static public IPs must be unique across machines.  Check this before
  # any registry writes so a rejected run leaves no half-registered machine.
  if [ "$fixed_ip_public_requested" = true ] && [ "$use_fixed_ip_public" != "dhcp" ]; then
    local public_ip_owner
    public_ip_owner="$(baremetal_yaml_all_fixed_ip_publics | awk -v ip="$use_fixed_ip_public" -v me="$name" '$2 == ip && $1 != me { print $1; exit }')"
    if [ -n "$public_ip_owner" ]; then
      baremetal_log "ERROR: Public IP $use_fixed_ip_public is already assigned to machine '$public_ip_owner'."
      exit 1
    fi
  fi

  local ssh_port host_port_80 host_port_443 host_port_8080 host_port_8081
  local host_port_9001 host_port_8983 host_port_8890 host_port_8585 host_port_8443
  local host_port_5000

  if baremetal_yaml_machine_exists "$name"; then
    baremetal_log "Machine '$name' found in registry. Loading configuration..."
    local cfg
    cfg="$(baremetal_yaml_get_machine "$name")"
    ssh_port=$(echo "$cfg" | grep '^ssh_port:' | awk '{print $2}')
    host_port_80=$(echo "$cfg" | grep '^host_port_80:' | awk '{print $2}')
    host_port_443=$(echo "$cfg" | grep '^host_port_443:' | awk '{print $2}')
    host_port_8080=$(echo "$cfg" | grep '^host_port_8080:' | awk '{print $2}')
    host_port_8081=$(echo "$cfg" | grep '^host_port_8081:' | awk '{print $2}')
    host_port_9001=$(echo "$cfg" | grep '^host_port_9001:' | awk '{print $2}')
    host_port_8983=$(echo "$cfg" | grep '^host_port_8983:' | awk '{print $2}')
    host_port_8890=$(echo "$cfg" | grep '^host_port_8890:' | awk '{print $2}')
    host_port_8585=$(echo "$cfg" | grep '^host_port_8585:' | awk '{print $2}')
    host_port_8443=$(echo "$cfg" | grep '^host_port_8443:' | awk '{print $2}')
    host_port_5000=$(echo "$cfg" | grep '^host_port_5000:' | awk '{print $2}')
  else
    baremetal_log "Machine '$name' is new. Allocating ports..."
    # Detect WEB_STANDARD_PORTS from .env for the first machine.
    local web_std=true
    if [ -f "$ENV_FILE" ] && grep -q '^WEB_STANDARD_PORTS=' "$ENV_FILE"; then
      web_std="$(grep '^WEB_STANDARD_PORTS=' "$ENV_FILE" | cut -d= -f2)"
      case "$web_std" in
        false|no|off|0) web_std=false ;;
        *) web_std=true ;;
      esac
    fi

    local ports
    ports="$(baremetal_allocate_ports "$web_std")"
    read -r ssh_port host_port_80 host_port_443 host_port_8080 host_port_8081 \
         host_port_9001 host_port_8983 host_port_8890 host_port_8585 host_port_8443 \
         host_port_5000 <<< "$ports"

    baremetal_log "  SSH port:       $ssh_port"
    baremetal_log "  HTTP (80):      $host_port_80"
    baremetal_log "  HTTPS (443):    $host_port_443"
    baremetal_log "  HTTP alt (8080): $host_port_8080"
    baremetal_log "  HTTP alt (8081): $host_port_8081"
    baremetal_log "  Xdebug (9003):  $host_port_9001"
    baremetal_log "  Solr (8983):    $host_port_8983"
    baremetal_log "  Virtuoso (8890):$host_port_8890"
    baremetal_log "  PhpMyAdmin (8585):$host_port_8585"
    baremetal_log "  GitLab (8443):  $host_port_8443"
    baremetal_log "  LibreTranslate (5000): $host_port_5000"

    baremetal_yaml_put_machine "$name" \
      "$ssh_port" "$host_port_80" "$host_port_443" \
      "$host_port_8080" "$host_port_8081" "$host_port_9001" \
      "$host_port_8983" "$host_port_8890" "$host_port_8585" \
      "$host_port_8443" "$host_port_5000"
    baremetal_log "Machine '$name' registered in $MACHINES_YML"

    # Assign a fixed IP if requested.
    if [ "$use_fixed_ip" = true ]; then
      local fixed_ip
      fixed_ip="$(baremetal_allocate_fixed_ip)"
      baremetal_yaml_set_fixed_ip "$name" "$fixed_ip"
      baremetal_log "  Fixed IP:       $fixed_ip (private_network)"
    fi
  fi

  # If --fixed-ip was passed for an existing machine that has no IP yet,
  # allocate one now.
  if [ "$use_fixed_ip" = true ]; then
    local existing_ip
    existing_ip="$(baremetal_yaml_get_fixed_ip "$name")"
    if [ -z "$existing_ip" ]; then
      local fixed_ip
      fixed_ip="$(baremetal_allocate_fixed_ip)"
      baremetal_yaml_set_fixed_ip "$name" "$fixed_ip"
      baremetal_log "Assigned fixed IP $fixed_ip to existing machine '$name'."
    else
      baremetal_log "Machine '$name' already has fixed IP: $existing_ip"
    fi
  fi

  # Handle --fixed-ip-public for new and existing machines.
  local network_changed=false
  if [ "$fixed_ip_public_requested" = true ]; then
    local existing_public_ip
    existing_public_ip="$(baremetal_yaml_get_fixed_ip_public "$name")"
    if [ "$use_fixed_ip_public" = "dhcp" ]; then
      if [ "$existing_public_ip" != "dhcp" ]; then
        baremetal_yaml_set_fixed_ip_public "$name" "dhcp"
        network_changed=true
        baremetal_log "  Public IP:      DHCP (public_network — assigned by your router)"
      else
        baremetal_log "Machine '$name' already uses DHCP for its public network."
      fi
    else
      if [ "$existing_public_ip" != "$use_fixed_ip_public" ]; then
        baremetal_yaml_set_fixed_ip_public "$name" "$use_fixed_ip_public"
        network_changed=true
        baremetal_log "  Public IP:      $use_fixed_ip_public (public_network bridge)"
        baremetal_log "                  Make sure this IP is free on your LAN and outside"
        baremetal_log "                  your router's DHCP pool."
      else
        baremetal_log "Machine '$name' already has public IP: $use_fixed_ip_public"
      fi
    fi
  fi

  # Per-machine stamina: stored in the registry, falling back to the global
  # install.sh/.env resource allocation when the machine has none.
  local stamina_changed=false
  if [ -n "$use_stamina" ]; then
    local previous_stamina
    previous_stamina="$(baremetal_yaml_get_stamina "$name")"
    if [ "$previous_stamina" != "$use_stamina" ]; then
      baremetal_yaml_set_stamina "$name" "$use_stamina"
      stamina_changed=true
      baremetal_log "  Stamina:        $use_stamina (per-machine, saved to registry)"
    else
      baremetal_log "  Stamina:        $use_stamina (already in registry)"
    fi
  else
    local current_stamina
    current_stamina="$(baremetal_yaml_get_stamina "$name")"
    if [ -n "$current_stamina" ]; then
      baremetal_log "  Stamina:        $current_stamina (per-machine, from registry)"
    else
      baremetal_log "  Stamina:        global (install.sh / .env resource values)"
    fi
  fi

  # Check if the machine is already running.
  local state
  state="$(baremetal_vagrant_status "$name")"
  if [ "$state" = "running" ]; then
    baremetal_log "Machine '$name' is already running."
    if [ "$network_changed" = true ]; then
      baremetal_log "Network settings changed: run 'vagrant reload $name' inside $VAGRANT_DIR to apply them."
    fi
    if [ "$stamina_changed" = true ]; then
      baremetal_log "Stamina changed: run 'vagrant reload $name' inside $VAGRANT_DIR to apply the new resources."
    fi
    baremetal_log "SSH: vagrant ssh $name  (or: baremetal ssh $name)"
    return 0
  fi

  baremetal_log "Starting machine '$name'..."
  (
    cd "$VAGRANT_DIR"
    vagrant up "$name"
  )

  baremetal_log "Machine '$name' is up."
  baremetal_log "SSH port: $ssh_port"
  baremetal_log "Connect:  ssh vagrant@127.0.0.1 -p $ssh_port"
  baremetal_log "Or:       baremetal ssh $name"
}

# Give an already-registered machine a private and/or public network
# address — useful for machines that only answer on 127.0.0.1 via forwarded
# ports.  Changes are stored in the registry and apply on the next boot;
# --reload applies them immediately (vagrant reload / up).
baremetal_run_assign() {
  local name=""
  local use_fixed_ip=false
  local fixed_ip_value=""
  local use_fixed_ip_public=""
  local fixed_ip_public_requested=false
  local do_reload=false

  # Parse arguments.
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --fixed-ip)
        use_fixed_ip=true
        shift
        ;;
      --fixed-ip=*)
        use_fixed_ip=true
        fixed_ip_value="${1#*=}"
        shift
        ;;
      --fixed-ip-public)
        use_fixed_ip_public="dhcp"
        fixed_ip_public_requested=true
        shift
        ;;
      --fixed-ip-public=*)
        use_fixed_ip_public="${1#*=}"
        fixed_ip_public_requested=true
        shift
        ;;
      --reload)
        do_reload=true
        shift
        ;;
      -*)
        baremetal_log "Unknown option: $1"
        exit 1
        ;;
      *)
        if [ -z "$name" ]; then
          name="$1"
        else
          baremetal_log "Unexpected argument: $1"
          exit 1
        fi
        shift
        ;;
    esac
  done

  if [ -z "$name" ]; then
    baremetal_log "Usage: baremetal assign <name> [--fixed-ip[=<ip>]] [--fixed-ip-public[=<ip>]] [--reload]"
    baremetal_log "  <name>       Machine name (e.g. 'default', 'dev1')"
    baremetal_log "  --fixed-ip   Allocate a static private-network IP (192.168.56.0/21)"
    baremetal_log "  --fixed-ip=<ip>"
    baremetal_log "               Use this exact private-network IP instead of allocating one"
    baremetal_log "  --fixed-ip-public"
    baremetal_log "               Bridge the VM onto your LAN with a router-assigned (DHCP) IP"
    baremetal_log "  --fixed-ip-public=<ip>"
    baremetal_log "               Bridge the VM onto your LAN with this static IP"
    baremetal_log "  --reload     Apply the change immediately (vagrant reload / up)"
    exit 1
  fi

  if [ "$use_fixed_ip" = false ] && [ "$fixed_ip_public_requested" = false ]; then
    baremetal_log "Nothing to assign for '$name'."
    baremetal_log "Pass at least one of --fixed-ip or --fixed-ip-public."
    exit 1
  fi

  # Validate explicit values.
  if [ -n "$fixed_ip_value" ] && ! baremetal_validate_ipv4 "$fixed_ip_value"; then
    baremetal_log "Invalid private IP: '$fixed_ip_value'"
    exit 1
  fi
  if [ "$fixed_ip_public_requested" = true ]; then
    case "$use_fixed_ip_public" in
      ""|dhcp|auto) use_fixed_ip_public="dhcp" ;;
      *)
        if ! baremetal_validate_ipv4 "$use_fixed_ip_public"; then
          baremetal_log "Invalid public IP: '$use_fixed_ip_public'"
          baremetal_log "Use --fixed-ip-public (DHCP from your router) or"
          baremetal_log "--fixed-ip-public=<IPv4> (e.g. --fixed-ip-public=192.168.129.60)."
          exit 1
        fi
        ;;
    esac
  fi

  if ! baremetal_detect_vagrant >/dev/null 2>&1; then
    baremetal_log "Vagrant is not installed or not in PATH."
    exit 1
  fi

  if [ ! -d "$VAGRANT_DIR" ]; then
    baremetal_log "Vagrant directory not found: $VAGRANT_DIR"
    baremetal_log "Run 'install.sh' first to set up the environment."
    exit 1
  fi

  baremetal_yaml_init

  if ! baremetal_yaml_machine_exists "$name"; then
    baremetal_log "Machine '$name' is not registered."
    baremetal_log "Create it first with: baremetal up $name [--fixed-ip] [--fixed-ip-public[=<ip>]]"
    exit 1
  fi

  local changed=false

  # ── Private fixed IP ──────────────────────────────────────────────
  if [ "$use_fixed_ip" = true ]; then
    local existing_ip new_ip owner
    existing_ip="$(baremetal_yaml_get_fixed_ip "$name")"
    if [ -n "$fixed_ip_value" ]; then
      new_ip="$fixed_ip_value"
      owner="$(baremetal_yaml_find_fixed_ip_owner "$new_ip" | grep -vxF "$name" | head -n1)"
      if [ -n "$owner" ]; then
        baremetal_log "ERROR: Private IP $new_ip is already assigned to machine '$owner'."
        exit 1
      fi
      if ! echo "$new_ip" | grep -Eq '^192\.168\.(5[6-9]|6[0-3])\.'; then
        baremetal_log "WARNING: $new_ip is outside the default host-only range 192.168.56.0/21."
        baremetal_log "         Make sure VirtualBox has a host-only network that contains it."
      fi
      case "$new_ip" in
        *.0|*.1|*.255)
          baremetal_log "WARNING: $new_ip is a network/broadcast/host-adapter address — pick a regular host address."
          ;;
      esac
    elif [ -z "$existing_ip" ]; then
      new_ip="$(baremetal_allocate_fixed_ip)"
    fi
    if [ -n "$new_ip" ]; then
      if [ "$existing_ip" = "$new_ip" ]; then
        baremetal_log "Machine '$name' already has private IP: $existing_ip"
      else
        baremetal_yaml_set_fixed_ip "$name" "$new_ip"
        changed=true
        baremetal_log "  Private IP:     $new_ip (private_network)"
        if [ -n "$existing_ip" ]; then
          baremetal_log "                  (was $existing_ip)"
        fi
      fi
    else
      baremetal_log "Machine '$name' already has private IP: $existing_ip"
    fi
  fi

  # ── Public IP (bridged LAN adapter) ───────────────────────────────
  if [ "$fixed_ip_public_requested" = true ]; then
    local existing_public_ip public_owner
    existing_public_ip="$(baremetal_yaml_get_fixed_ip_public "$name")"
    if [ "$use_fixed_ip_public" = "dhcp" ]; then
      if [ "$existing_public_ip" != "dhcp" ]; then
        baremetal_yaml_set_fixed_ip_public "$name" "dhcp"
        changed=true
        baremetal_log "  Public IP:      DHCP (public_network — assigned by your router)"
      else
        baremetal_log "Machine '$name' already uses DHCP for its public network."
      fi
    else
      public_owner="$(baremetal_yaml_all_fixed_ip_publics | awk -v ip="$use_fixed_ip_public" -v me="$name" '$2 == ip && $1 != me { print $1; exit }')"
      if [ -n "$public_owner" ]; then
        baremetal_log "ERROR: Public IP $use_fixed_ip_public is already assigned to machine '$public_owner'."
        exit 1
      fi
      if [ "$existing_public_ip" != "$use_fixed_ip_public" ]; then
        baremetal_yaml_set_fixed_ip_public "$name" "$use_fixed_ip_public"
        changed=true
        baremetal_log "  Public IP:      $use_fixed_ip_public (public_network bridge)"
        baremetal_log "                  Make sure this IP is free on your LAN and outside"
        baremetal_log "                  your router's DHCP pool."
      else
        baremetal_log "Machine '$name' already has public IP: $use_fixed_ip_public"
      fi
    fi
  fi

  # ── Apply / advise ────────────────────────────────────────────────
  local state
  state="$(baremetal_vagrant_status "$name")"

  if [ "$changed" = true ]; then
    if [ "$do_reload" = true ]; then
      if [ "$state" = "running" ]; then
        baremetal_log "Applying changes: vagrant reload $name ..."
        ( cd "$VAGRANT_DIR" && vagrant reload "$name" )
      else
        baremetal_log "Machine '$name' is not running. Starting it to apply changes..."
        ( cd "$VAGRANT_DIR" && vagrant up "$name" )
      fi
    elif [ "$state" = "running" ]; then
      baremetal_log "Machine '$name' is running."
      baremetal_log "Apply the change now with:  baremetal assign $name --reload"
      baremetal_log "  (or: cd $VAGRANT_DIR && vagrant reload $name)"
    else
      baremetal_log "Changes stored. They apply the next time you run: baremetal up $name"
    fi
  else
    baremetal_log "No changes needed for '$name'."
  fi

  # ── Summary ───────────────────────────────────────────────────────
  local final_fixed final_public
  final_fixed="$(baremetal_yaml_get_fixed_ip "$name")"
  final_public="$(baremetal_yaml_get_fixed_ip_public "$name")"
  echo ""
  baremetal_log "Current network settings for '$name':"
  baremetal_log "  Private IP: ${final_fixed:--} (private_network)"
  if [ "$final_public" = "dhcp" ]; then
    baremetal_log "  Public IP:  DHCP (public_network)"
  else
    baremetal_log "  Public IP:  ${final_public:--} (public_network)"
  fi
}

baremetal_run_down() {
  local name="${1:-}"

  if [ -z "$name" ]; then
    baremetal_log "Usage: baremetal down <name>"
    exit 1
  fi

  if ! baremetal_detect_vagrant >/dev/null 2>&1; then
    baremetal_log "Vagrant is not installed or not in PATH."
    exit 1
  fi

  baremetal_yaml_init

  if ! baremetal_yaml_machine_exists "$name"; then
    baremetal_log "Machine '$name' is not registered."
    baremetal_log "Use 'baremetal list' to see registered machines."
    exit 1
  fi

  local state
  state="$(baremetal_vagrant_status "$name")"
  if [ "$state" != "running" ]; then
    baremetal_log "Machine '$name' is not running (state: ${state:-unknown})."
    return 0
  fi

  baremetal_log "Halting machine '$name'..."
  (
    cd "$VAGRANT_DIR"
    vagrant halt "$name"
  )
  baremetal_log "Machine '$name' halted."
}

baremetal_run_ssh() {
  local name="${1:-}"

  if [ -z "$name" ]; then
    baremetal_log "Usage: baremetal ssh <name>"
    exit 1
  fi

  if ! baremetal_detect_vagrant >/dev/null 2>&1; then
    baremetal_log "Vagrant is not installed or not in PATH."
    exit 1
  fi

  baremetal_yaml_init

  local ssh_port
  if baremetal_yaml_machine_exists "$name"; then
    local cfg
    cfg="$(baremetal_yaml_get_machine "$name")"
    ssh_port=$(echo "$cfg" | grep '^ssh_port:' | awk '{print $2}')
  else
    baremetal_log "Machine '$name' is not registered. Trying vagrant ssh-config..."
    ssh_port=""
  fi

  local state
  state="$(baremetal_vagrant_status "$name")"
  if [ "$state" != "running" ]; then
    baremetal_log "Machine '$name' is not running (state: ${state:-unknown})."
    baremetal_log "Start it with: baremetal up $name"
    exit 1
  fi

  if [ -n "$ssh_port" ]; then
    baremetal_log "Opening SSH session to vagrant@127.0.0.1:$ssh_port"
    exec ssh vagrant@127.0.0.1 -p "$ssh_port" \
      -o StrictHostKeyChecking=accept-new \
      -o UserKnownHostsFile=/dev/null
  else
    baremetal_log "Opening SSH session via vagrant..."
    (
      cd "$VAGRANT_DIR"
      exec vagrant ssh "$name"
    )
  fi
}

baremetal_run_destroy() {
  local name="${1:-}"

  if [ -z "$name" ]; then
    baremetal_log "Usage: baremetal destroy <name>"
    baremetal_log "  This will DESTROY the VM and remove it from the registry."
    exit 1
  fi

  if ! baremetal_detect_vagrant >/dev/null 2>&1; then
    baremetal_log "Vagrant is not installed or not in PATH."
    exit 1
  fi

  baremetal_yaml_init

  baremetal_log "WARNING: This will destroy machine '$name' and all its data."
  baremetal_log "Port mappings will be removed from the registry."
  printf 'Are you sure? (type "%s" to confirm): ' "$name"
  read -r confirm
  if [ "$confirm" != "$name" ]; then
    baremetal_log "Aborted."
    exit 0
  fi

  baremetal_log "Destroying machine '$name'..."
  (
    cd "$VAGRANT_DIR"
    vagrant destroy -f "$name"
  )

  if baremetal_yaml_remove_machine "$name"; then
    baremetal_log "Removed '$name' from registry."
  fi

  baremetal_log "Machine '$name' destroyed."
}

baremetal_run_list() {
  baremetal_yaml_init

  local vagrant_cmd
  vagrant_cmd="$(baremetal_detect_vagrant 2>/dev/null || true)"

  if ! baremetal_yaml_exists || [ -z "$(baremetal_yaml_list_names)" ]; then
    echo ""
    echo "  No machines registered."
    echo ""
    echo "  Create one with:  baremetal up <name>"
    echo "  Sync a legacy VM: baremetal sync <name>"
    echo ""
    return
  fi

  printf '\n'
  printf '  %-20s %-10s %-8s %-18s %-24s %-8s %s\n' 'NAME' 'STATE' 'SSH' 'FIXED IP' 'PUBLIC IP' 'STAMINA' 'PORTS'
  printf '  %-20s %-10s %-8s %-18s %-24s %-8s %s\n' \
    '────────────────────' '──────────' '────────' '──────────────────' '────────────────────────' '────────' '─────'

  while IFS= read -r name; do
    [ -z "$name" ] && continue
    local state="unknown"
    if [ -n "$vagrant_cmd" ]; then
      state="$(baremetal_vagrant_status "$name")"
      [ -z "$state" ] && state="unknown"
    fi
    local cfg ssh_port host_port_80 host_port_443
    cfg="$(baremetal_yaml_get_machine "$name")"
    ssh_port=$(echo "$cfg" | grep '^ssh_port:' | awk '{print $2}')
    host_port_80=$(echo "$cfg" | grep '^host_port_80:' | awk '{print $2}')
    host_port_443=$(echo "$cfg" | grep '^host_port_443:' | awk '{print $2}')
    local fixed_ip
    fixed_ip="$(baremetal_yaml_get_fixed_ip "$name")"
    fixed_ip="${fixed_ip:--}"
    local fixed_ip_public public_ip_display="-"
    fixed_ip_public="$(baremetal_yaml_get_fixed_ip_public "$name")"
    if [ "$fixed_ip_public" = "dhcp" ]; then
      public_ip_display="dhcp"
      # While the machine runs, report the IPv4 its bridged adapter (NIC 3)
      # actually received from the router's DHCP.
      if [ "${state:-unknown}" = "running" ] && [ -f "$VAGRANT_DIR/.vagrant/machines/$name/virtualbox/id" ]; then
        local live_ip=""
        # Preferred: Guest Additions report per-adapter IPs (fast, host-side).
        if command -v VBoxManage >/dev/null 2>&1; then
          local vm_uuid
          vm_uuid="$(cat "$VAGRANT_DIR/.vagrant/machines/$name/virtualbox/id" 2>/dev/null || true)"
          if [ -n "$vm_uuid" ]; then
            live_ip="$(VBoxManage guestproperty enumerate "$vm_uuid" \
              --patterns '/VirtualBox/GuestInfo/Net/2/V4/IP' 2>/dev/null \
              | sed -n 's/.*value: \([0-9.]*\).*/\1/p' | head -1)" || true
          fi
        fi
        # Fallback: ask the guest over plain SSH (vagrant ssh would pollute
        # stdout with the Vagrantfile's config lines). The bridged adapter is
        # the one whose IPv4 is neither the NAT network (10.0.2.x) nor the
        # host-only network (192.168.56.x).
        if [ -z "$live_ip" ] && [ -n "${ssh_port:-}" ]; then
          live_ip="$(ssh -p "$ssh_port" \
            -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
            -o ConnectTimeout=8 -o LogLevel=ERROR \
            vagrant@127.0.0.1 'hostname -I' 2>/dev/null \
            | tr ' ' '\n' \
            | grep -vE '^(10\.0\.2\.|192\.168\.56\.)' \
            | grep -E '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' \
            | head -1)" || true
        fi
        [ -n "$live_ip" ] && public_ip_display="$live_ip (dhcp)"
      fi
    elif [ -n "$fixed_ip_public" ]; then
      public_ip_display="$fixed_ip_public (fixed)"
    fi
    local stamina
    stamina="$(baremetal_yaml_get_stamina "$name")"
    stamina="${stamina:-global}"
    local ports_info="${host_port_80}:80, ${host_port_443}:443, ..."
    printf '  %-20s %-10s %-8s %-18s %-24s %-8s %s\n' "$name" "${state:-unknown}" "${ssh_port:-?}" "$fixed_ip" "$public_ip_display" "$stamina" "$ports_info"
  done <<< "$(baremetal_yaml_list_names)"

  printf '\n'
}

baremetal_run_status() {
  baremetal_run_list
}

baremetal_run_info() {
  local name="${1:-}"

  if [ -z "$name" ]; then
    baremetal_log "Usage: baremetal info <name>"
    exit 1
  fi

  baremetal_yaml_init

  if ! baremetal_yaml_machine_exists "$name"; then
    baremetal_log "Machine '$name' is not registered."
    baremetal_log "Use 'baremetal list' to see registered machines."
    exit 1
  fi

  local cfg
  cfg="$(baremetal_yaml_get_machine "$name")"
  local state
  state="$(baremetal_vagrant_status "$name")"

  echo ""
  echo "  Machine: $name"
  echo "  State:   ${state:-unknown}"

  local fixed_ip
  fixed_ip="$(baremetal_yaml_get_fixed_ip "$name")"
  if [ -n "$fixed_ip" ]; then
    echo "  Fixed IP: $fixed_ip (private_network)"
  fi

  local fixed_ip_public
  fixed_ip_public="$(baremetal_yaml_get_fixed_ip_public "$name")"
  if [ "$fixed_ip_public" = "dhcp" ]; then
    echo "  Public IP: DHCP (public_network — assigned by your router)"
  elif [ -n "$fixed_ip_public" ]; then
    echo "  Public IP: $fixed_ip_public (public_network)"
  fi

  local stamina
  stamina="$(baremetal_yaml_get_stamina "$name")"
  if [ -n "$stamina" ]; then
    echo "  Stamina: $stamina (per-machine; set with --high-stamina/--low-stamina)"
  else
    echo "  Stamina: global (install.sh / .env resource values)"
  fi

  echo ""
  echo "  Port mappings (host → guest):"
  echo "$cfg" | while IFS=: read -r key val; do
    local guest_port
    case "$key" in
      ssh_port)       guest_port="22" ;;
      host_port_80)   guest_port="80" ;;
      host_port_443)  guest_port="443" ;;
      host_port_8080) guest_port="8080" ;;
      host_port_8081) guest_port="8081" ;;
      host_port_9001) guest_port="9003" ;;
      host_port_8983) guest_port="8983" ;;
      host_port_8890) guest_port="8890" ;;
      host_port_8585) guest_port="8585" ;;
      host_port_8443) guest_port="8443" ;;
      host_port_5000) guest_port="5000" ;;
      *) continue ;;
    esac
    printf "    %-6s → %-6s (host %s)\n" "$guest_port" "$(echo "$val" | xargs)" "$(echo "$key" | xargs)"
  done
  echo ""
}

baremetal_run_sync() {
  local name="${1:-}"

  if [ -z "$name" ]; then
    baremetal_log "Usage: baremetal sync <name>"
    baremetal_log "  Synchronize the metadata of a running legacy 'default' VM"
    baremetal_log "  into the registry under the given <name>."
    exit 1
  fi

  if ! baremetal_detect_vagrant >/dev/null 2>&1; then
    baremetal_log "Vagrant is not installed or not in PATH."
    exit 1
  fi

  baremetal_yaml_init

  # Check for name collision.
  if baremetal_yaml_machine_exists "$name"; then
    baremetal_log "Machine '$name' already exists in the registry."
    baremetal_log "Choose a different name or remove it first with: baremetal destroy $name"
    exit 1
  fi

  # Verify the default machine is running.
  local state
  state="$(baremetal_vagrant_status "default")"
  if [ "$state" != "running" ]; then
    baremetal_log "The 'default' machine is not running (state: ${state:-unknown})."
    baremetal_log "Start it first: cd $VAGRANT_DIR && vagrant up default"
    exit 1
  fi

  baremetal_log "Reading port mappings from running 'default' VM..."

  # Use vagrant port to get port mappings.
  local port_output
  port_output="$(cd "$VAGRANT_DIR" && vagrant port default 2>/dev/null)"

  # Parse the port output. Typical format:
  #       22 (guest) => 2222 (host)
  #       80 (guest) => 80 (host)
  #       ...
  local ssh_port host_port_80 host_port_443 host_port_8080 host_port_8081
  local host_port_9001 host_port_8983 host_port_8890 host_port_8585 host_port_8443
  local host_port_5000

  # Use leading-space-anchored patterns to avoid 80 matching 8080, etc.
  ssh_port=$(echo "$port_output" | grep -E '[[:space:]]+22 \(guest\)' | sed -n 's/.*=> \([0-9]*\).*/\1/p' | head -1)
  host_port_80=$(echo "$port_output" | grep -E '[[:space:]]+80 \(guest\)' | sed -n 's/.*=> \([0-9]*\).*/\1/p' | head -1)
  host_port_443=$(echo "$port_output" | grep -E '[[:space:]]+443 \(guest\)' | sed -n 's/.*=> \([0-9]*\).*/\1/p' | head -1)
  host_port_8080=$(echo "$port_output" | grep -E '[[:space:]]+8080 \(guest\)' | sed -n 's/.*=> \([0-9]*\).*/\1/p' | head -1)
  host_port_8081=$(echo "$port_output" | grep -E '[[:space:]]+8081 \(guest\)' | sed -n 's/.*=> \([0-9]*\).*/\1/p' | head -1)
  host_port_9001=$(echo "$port_output" | grep -E '[[:space:]]+9003 \(guest\)' | sed -n 's/.*=> \([0-9]*\).*/\1/p' | head -1)
  host_port_8983=$(echo "$port_output" | grep -E '[[:space:]]+8983 \(guest\)' | sed -n 's/.*=> \([0-9]*\).*/\1/p' | head -1)
  host_port_8890=$(echo "$port_output" | grep -E '[[:space:]]+8890 \(guest\)' | sed -n 's/.*=> \([0-9]*\).*/\1/p' | head -1)
  host_port_8585=$(echo "$port_output" | grep -E '[[:space:]]+8585 \(guest\)' | sed -n 's/.*=> \([0-9]*\).*/\1/p' | head -1)
  host_port_8443=$(echo "$port_output" | grep -E '[[:space:]]+8443 \(guest\)' | sed -n 's/.*=> \([0-9]*\).*/\1/p' | head -1)
  host_port_5000=$(echo "$port_output" | grep -E '[[:space:]]+5000 \(guest\)' | sed -n 's/.*=> \([0-9]*\).*/\1/p' | head -1)

  # Fall back to defaults for any missing ports.
  ssh_port="${ssh_port:-2222}"
  host_port_80="${host_port_80:-80}"
  host_port_443="${host_port_443:-443}"
  host_port_8080="${host_port_8080:-8282}"
  host_port_8081="${host_port_8081:-8383}"
  host_port_9001="${host_port_9001:-9004}"
  host_port_8983="${host_port_8983:-9191}"
  host_port_8890="${host_port_8890:-8890}"
  host_port_8585="${host_port_8585:-8585}"
  host_port_8443="${host_port_8443:-9443}"
  host_port_5000="${host_port_5000:-5000}"

  baremetal_log "Synced ports from 'default' VM:"
  baremetal_log "  SSH port:       $ssh_port"
  baremetal_log "  HTTP (80):      $host_port_80"
  baremetal_log "  HTTPS (443):    $host_port_443"
  baremetal_log "  HTTP alt (8080):$host_port_8080"
  baremetal_log "  HTTP alt (8081):$host_port_8081"
  baremetal_log "  Xdebug (9003):  $host_port_9001"
  baremetal_log "  Solr (8983):    $host_port_8983"
  baremetal_log "  Virtuoso (8890):$host_port_8890"
  baremetal_log "  PhpMyAdmin (8585): $host_port_8585"
  baremetal_log "  GitLab (8443):  $host_port_8443"
  baremetal_log "  LibreTranslate (5000): $host_port_5000"

  baremetal_yaml_put_machine "$name" \
    "$ssh_port" "$host_port_80" "$host_port_443" \
    "$host_port_8080" "$host_port_8081" "$host_port_9001" \
    "$host_port_8983" "$host_port_8890" "$host_port_8585" \
    "$host_port_8443" "$host_port_5000"

  baremetal_log "Machine '$name' synced and registered in $MACHINES_YML"
  baremetal_log "You can now manage it with: baremetal <up|down|ssh|destroy> $name"
}

baremetal_run_connect() {
  local setup_script="$BAREMETAL_ROOT/setup-vm-ssh.sh"

  if [ ! -x "$setup_script" ]; then
    baremetal_log "setup-vm-ssh.sh not found or not executable at: $setup_script"
    exit 1
  fi

  if [ "$#" -lt 2 ]; then
    baremetal_log "Usage: baremetal connect <origin-ip> <target-ip> [--sudo]"
    baremetal_log ""
    baremetal_log "  Sets up SSH key-based access from origin VM to target VM."
    baremetal_log "  Use the fixed IPs shown in 'baremetal list'."
    baremetal_log ""
    baremetal_log "  --sudo   Also enable passwordless sudo for vagrant on the target."
    baremetal_log ""
    baremetal_log "Examples:"
    baremetal_log "  baremetal connect 192.168.56.10 192.168.56.11"
    baremetal_log "  baremetal connect 192.168.56.10 192.168.56.11 --sudo"
    exit 1
  fi

  exec "$setup_script" "$@"
}

baremetal_run_chain_connect() {
  # Extract status/format options before anything else. Formatting options
  # only make sense with --status; using them in connect mode is an error.
  local mode="connect"
  local format="text"
  local format_explicit=0
  local args=()

  while [ "$#" -gt 0 ]; do
    case "$1" in
      --status)
        mode="status"
        shift
        ;;
      --status-update)
        mode="status-update"
        shift
        ;;
      --format)
        if [ "$#" -lt 2 ]; then
          baremetal_log "--format requires a value: text, diagram, json or html."
          exit 1
        fi
        format="$2"
        format_explicit=1
        shift 2
        ;;
      --format=*)
        format="${1#--format=}"
        format_explicit=1
        shift
        ;;
      --json)
        format="json"
        format_explicit=1
        shift
        ;;
      --diagram)
        format="diagram"
        format_explicit=1
        shift
        ;;
      --html)
        format="html"
        format_explicit=1
        shift
        ;;
      *)
        args+=("$1")
        shift
        ;;
    esac
  done

  case "$format" in
    text|diagram|json|html) ;;
    *)
      baremetal_log "Unknown format: $format (expected text, diagram, json or html)"
      exit 1
      ;;
  esac

  if [ "$format_explicit" -eq 1 ] && [ "$mode" != "status" ]; then
    baremetal_log "--format / --diagram / --json / --html are only valid together with --status."
    exit 1
  fi

  case "$mode" in
    status)
      baremetal_chain_status "$format"
      return
      ;;
    status-update)
      baremetal_chain_status_update "${args[@]+"${args[@]}"}"
      return
      ;;
  esac

  # Normal connect mode — delegate to setup-vm-ssh-chain.sh.
  local setup_script="$BAREMETAL_ROOT/setup-vm-ssh-chain.sh"

  if [ ! -x "$setup_script" ]; then
    baremetal_log "setup-vm-ssh-chain.sh not found or not executable at: $setup_script"
    exit 1
  fi

  if [ "${#args[@]}" -lt 2 ]; then
    baremetal_log "Usage: baremetal chain-connect [user@]<IP1> [user@]<IP2> [...] [--sudo] [--user <name>]"
    baremetal_log ""
    baremetal_log "  Propagates SSH key auth along a chain of hosts."
    baremetal_log "  Each hop gets key-based access to the next: IP1→IP2, IP2→IP3, ..."
    baremetal_log "  IP1's key is also propagated to all deeper hops."
    baremetal_log ""
    baremetal_log "  [user@]<IP>     Per-hop SSH user, e.g. rodrigo@192.168.129.154."
    baremetal_log "                  Plain IPs use the --user default (or vagrant)."
    baremetal_log "  --sudo           Enable passwordless sudo on the last host."
    baremetal_log "  --user <name>    Default SSH user for hops given as plain IPs (default: vagrant)."
    baremetal_log "  --status         Show saved chains and their last-verified status."
    baremetal_log "  --status-update  Probe each hop live and update status."
    baremetal_log "                   Pass hops to register a chain without key setup."
    baremetal_log "  --format FMT     Status format: text (default), diagram, json or html."
    baremetal_log "                   --diagram / --json / --html are shortcuts for --format."
    baremetal_log ""
    baremetal_log "Examples:"
    baremetal_log "  baremetal chain-connect 192.168.56.10 192.168.129.156 192.168.129.159"
    baremetal_log "  baremetal chain-connect 192.168.56.10 rodrigo@192.168.129.156 192.168.129.159 --sudo"
    baremetal_log "  baremetal chain-connect --status"
    baremetal_log "  baremetal chain-connect --status --format diagram"
    baremetal_log "  baremetal chain-connect --status --format json > topology.json"
    baremetal_log "  baremetal chain-connect --status --format html > topology.html"
    baremetal_log "  baremetal chain-connect --status-update"
    baremetal_log "  baremetal chain-connect --status-update 192.168.56.10 rodrigo@192.168.129.156 192.168.129.159"
    exit 1
  fi

  export BAREMETAL_CHAINS_YML="$CHAINS_YML"
  exec "$setup_script" "${args[@]}"
}

# ── chain-connect --status ────────────────────────────────────────────────────
# Reads .baremetal-chains.yml and renders saved chains in the chosen format:
# text (default, unchanged), diagram (topology made of text), json
# (engine-neutral graph data) or html (self-contained browser viewer).

baremetal_chain_status() {
  local format="${1:-text}"

  case "$format" in
    text|diagram|json|html) ;;
    *)
      baremetal_log "Unknown status format: $format"
      return 1
      ;;
  esac

  # Handles the missing/empty registry (per-format "no chains" view) and
  # picks the ASCII glyph set for the diagram on non-UTF-8 terminals.
  baremetal_chain_format "$format" "$CHAINS_YML"
}

# ── chain-connect --status-update ─────────────────────────────────────────────
# Probes each hop in every saved chain and updates the YAML with results.

baremetal_chain_status_update() {
  local given_ips=("$@")

  # If IPs are provided, probe that specific chain and save/update it.
  # If no IPs, probe all saved chains.
  if [[ ${#given_ips[@]} -ge 2 ]]; then
    baremetal_chain_probe_and_save "${given_ips[@]}"
    return
  fi

  if [ ! -f "$CHAINS_YML" ]; then
    echo ""
    echo "  No chains registered."
    echo ""
    echo "  Create one with:  baremetal chain-connect [user@]<IP1> [user@]<IP2> [...]"
    echo "  Or register an existing chain:  baremetal chain-connect --status-update [user@]<IP1> [user@]<IP2> [...]"
    echo ""
    return
  fi

  # Read all chains and probe each one.
  local chain_names
  chain_names="$(ruby -ryaml -e '
    data = YAML.load_file(ARGV[0])
    (data["chains"] || {}).each_key { |k| puts k }
  ' "$CHAINS_YML")"

  if [ -z "$chain_names" ]; then
    echo ""
    echo "  No chains registered."
    echo ""
    return
  fi

  while IFS= read -r chain_name; do
    [ -z "$chain_name" ] && continue

    local chain_info
    chain_info="$(ruby -ryaml -e '
      data = YAML.load_file(ARGV[0])
      cfg = data["chains"][ARGV[1]]
      exit 1 unless cfg
      ips = cfg["ips"] || []
      users = cfg["users"] || Array.new(ips.length, cfg["user"] || "vagrant")
      puts ips.zip(users).map { |ip, u| "#{u}@#{ip}" }.join(" ")
    ' "$CHAINS_YML" "$chain_name")"

    # shellcheck disable=SC2206
    local chain_ips=($chain_info)
    baremetal_chain_probe_and_save "${chain_ips[@]}"
  done <<< "$chain_names"
}

# ── Probe a single chain and save/update it in the registry ───────────────────
# Usage: baremetal_chain_probe_and_save <IP1> <IP2> [<IP3> ...]
# Probes each hop (consecutive + direct from first host), writes results
# to .baremetal-chains.yml.  Creates the entry if it doesn't exist yet.

baremetal_chain_probe_and_save() {
  local raw=("$@")
  local ips=() users=()
  local default_user="vagrant"
  local sudo_arg=""

  # Split tokens: [user@]ip, --sudo, --user <name>.
  local idx=0
  while [[ $idx -lt ${#raw[@]} ]]; do
    local token="${raw[$idx]}"
    case "$token" in
      --sudo) sudo_arg="true" ;;
      --user)
        idx=$((idx + 1))
        default_user="${raw[$idx]:-vagrant}"
        ;;
      *)
        if [[ "$token" == *@* ]]; then
          local hop_user="${token%%@*}"
          local hop_ip="${token#*@}"
          if [[ -z "$hop_user" || -z "$hop_ip" ]]; then
            echo "ERROR: Invalid hop '$token' (expected [user@]IP, e.g. rodrigo@192.168.129.154)"
            return 1
          fi
          users+=("$hop_user")
          ips+=("$hop_ip")
        else
          ips+=("$token")
          users+=("")
        fi
        ;;
    esac
    idx=$((idx + 1))
  done

  if [[ ${#ips[@]} -lt 2 ]]; then
    echo "Usage: baremetal chain-connect --status-update [user@]<IP1> [user@]<IP2> [...]"
    return 1
  fi

  local total_hops=$(( ${#ips[@]} - 1 ))
  local chain_name="${ips[0]}-${ips[$(( ${#ips[@]} - 1 ))]}"
  local ssh_opts="-n -o StrictHostKeyChecking=accept-new -o ConnectTimeout=5 -o BatchMode=yes"

  # Fill unspecified users from the existing entry, then the default.
  local sudo_flag="false"
  local existing_out=""
  local existing_users=()
  if [ -f "$CHAINS_YML" ]; then
    existing_out="$(ruby -ryaml -e '
      data = YAML.load_file(ARGV[0])
      cfg = (data["chains"] || {})[ARGV[1]]
      if cfg
        ips = cfg["ips"] || []
        users = cfg["users"] || Array.new(ips.length, cfg["user"] || "vagrant")
        puts users.join(" ")
        puts cfg["sudo"] ? "true" : "false"
      end
    ' "$CHAINS_YML" "$chain_name" 2>/dev/null)" || true
    # shellcheck disable=SC2206
    existing_users=($(echo "$existing_out" | sed -n '1p'))
    sudo_flag="$(echo "$existing_out" | sed -n '2p')"
  fi
  sudo_flag="${sudo_flag:-false}"
  if [ -n "$sudo_arg" ]; then
    sudo_flag="$sudo_arg"
  fi

  for (( ui=0; ui < ${#users[@]}; ui++ )); do
    if [[ -z "${users[$ui]}" ]]; then
      if [[ $ui -lt ${#existing_users[@]} && -n "${existing_users[$ui]}" ]]; then
        users[$ui]="${existing_users[$ui]}"
      else
        users[$ui]="$default_user"
      fi
    fi
  done

  local display=""
  for (( d=0; d < ${#ips[@]}; d++ )); do
    display="${display}${users[$d]}@${ips[$d]} "
  done

  echo ""
  echo "  Probing chain: ${chain_name}  (${display})"
  echo ""

  local now
  now="$(date -Iseconds 2>/dev/null || date '+%Y-%m-%dT%H:%M:%S%z')"

  # ── Resolve hostnames for each IP ─────────────────────────────────────────
  # We collect "ip hostname" pairs to store in the YAML.
  # For the first hop we SSH directly; for deeper hops we go through the
  # first host (which has keys authorized on all chain members).
  declare -A hostnames
  echo "  Resolving hostnames..."
  local first_ssh_cmd="ssh ${ssh_opts} ${users[0]}@${ips[0]}"
  for (( h=0; h < ${#ips[@]}; h++ )); do
    local hip="${ips[$h]}"
    local hname
    if [[ $h -eq 0 ]]; then
      # First host: reach directly from this machine.
      # shellcheck disable=SC2086
      hname="$(ssh ${ssh_opts} ${users[$h]}@${hip} hostname 2>/dev/null)" || hname=""
    else
      # Deeper hosts: ask the first host to resolve (it can reach everyone).
      # shellcheck disable=SC2086
      hname="$(${first_ssh_cmd} "ssh -n -o StrictHostKeyChecking=no -o ConnectTimeout=5 ${users[$h]}@${hip} hostname" 2>/dev/null)" || hname=""
    fi
    hname="${hname:-unknown}"
    hostnames["$hip"]="$hname"
    printf '    %s → %s\n' "$hip" "$hname"
  done
  echo ""

  # Collect hop results: "hop_key status" per line.
  local hop_results=""

  # Probe consecutive hops.
  for (( i=0; i < total_hops; i++ )); do
    local origin_ip="${ips[$i]}"
    local target_ip="${ips[$((i+1))]}"
    local hop_key="${origin_ip}->${target_ip}"

    local origin_ssh
    if [[ $i -eq 0 ]]; then
      origin_ssh="ssh ${ssh_opts} ${users[$i]}@${origin_ip}"
    else
      local jumps=""
      for (( j=0; j < i; j++ )); do
        if [[ -n "$jumps" ]]; then
          jumps="${jumps},${users[$j]}@${ips[$j]}"
        else
          jumps="${users[$j]}@${ips[$j]}"
        fi
      done
      origin_ssh="ssh ${ssh_opts} -o ProxyJump=${jumps} ${users[$i]}@${origin_ip}"
    fi

    local result status
    # shellcheck disable=SC2086
    result="$(${origin_ssh} "ssh -n -o StrictHostKeyChecking=no -o ConnectTimeout=5 -o BatchMode=yes ${users[$((i+1))]}@${target_ip} 'echo SSH_OK'" 2>&1)" || true

    if echo "$result" | grep -q "SSH_OK"; then
      status="ok"
      printf '    ✔ %s (%s) → %s (%s)\n' "$origin_ip" "${hostnames[$origin_ip]}" "$target_ip" "${hostnames[$target_ip]}"
    else
      status="fail"
      printf '    ✘ %s (%s) → %s (%s)  [%s]\n' "$origin_ip" "${hostnames[$origin_ip]}" "$target_ip" "${hostnames[$target_ip]}" "$result"
    fi

    hop_results="${hop_results}${hop_key} ${status} ${now}\n"
  done

  # Probe direct hops from first host (for chains > 2).
  if [[ $total_hops -gt 1 ]]; then
    echo ""
    echo "  Direct from ${ips[0]} (${hostnames[${ips[0]}]}):"

    local first_ssh="ssh ${ssh_opts} ${users[0]}@${ips[0]}"
    for (( t=2; t < ${#ips[@]}; t++ )); do
      local deep_ip="${ips[$t]}"
      local hop_key="${ips[0]}->${deep_ip}"

      local result status
      # shellcheck disable=SC2086
      result="$(${first_ssh} "ssh -n -o StrictHostKeyChecking=no -o ConnectTimeout=5 -o BatchMode=yes ${users[$t]}@${deep_ip} 'echo SSH_OK'" 2>&1)" || true

      if echo "$result" | grep -q "SSH_OK"; then
        status="ok"
        printf '    ✔ %s (%s) → %s (%s)\n' "${ips[0]}" "${hostnames[${ips[0]}]}" "$deep_ip" "${hostnames[$deep_ip]}"
      else
        status="fail"
        printf '    ✘ %s (%s) → %s (%s)  [%s]\n' "${ips[0]}" "${hostnames[${ips[0]}]}" "$deep_ip" "${hostnames[$deep_ip]}" "$result"
      fi

      hop_results="${hop_results}${hop_key} ${status} ${now}\n"
    done
  fi

  # Write everything to YAML in one ruby call.
  local ips_ruby=""
  for ip in "${ips[@]}"; do
    ips_ruby="${ips_ruby}\"${ip}\","
  done

  # Build users data for ruby (aligned with ips).
  local users_ruby=""
  for hop_user in "${users[@]}"; do
    users_ruby="${users_ruby}\"${hop_user}\","
  done

  # Build hostnames data for ruby.
  local hostnames_ruby=""
  for ip in "${ips[@]}"; do
    hostnames_ruby="${hostnames_ruby}\"${ip}\" => \"${hostnames[$ip]}\","
  done

  # Build hop data for ruby.
  local hops_ruby=""
  while IFS= read -r line; do
    [ -z "$line" ] && continue
    local hk hs ht
    hk="$(echo "$line" | awk '{print $1}')"
    hs="$(echo "$line" | awk '{print $2}')"
    ht="$(echo "$line" | awk '{print $3}')"
    hops_ruby="${hops_ruby}\"${hk}\" => {\"status\" => \"${hs}\", \"last_verified\" => \"${ht}\"},"
  done <<< "$(echo -e "$hop_results")"

  ruby -ryaml -e '
    path = ARGV[0]
    chain_name = ARGV[1]
    now = ARGV[2]
    enable_sudo = ARGV[3] == "true"
    ips = ['"${ips_ruby}"']
    users = ['"${users_ruby}"']
    hops = {'"${hops_ruby}"'}
    hostnames = {'"${hostnames_ruby}"'}

    data = File.exist?(path) ? (YAML.load_file(path) || {}) : {}
    data["chains"] ||= {}

    existing = data["chains"][chain_name] || {}
    data["chains"][chain_name] = {
      "ips" => ips,
      "users" => users,
      "user" => users[0],
      "hostnames" => hostnames,
      "sudo" => enable_sudo,
      "created" => existing["created"] || now,
      "last_verified" => now,
      "hops" => hops,
    }

    File.write(path, YAML.dump(data))
  ' "$CHAINS_YML" "$chain_name" "$now" "$sudo_flag"

  echo ""
  echo "  Status updated in $(basename "$CHAINS_YML")."
  echo ""
}

baremetal_run_help() {
  cat <<'EOF'
baremetal — Manage multiple Vagrant VMs for with the Baremetal hypervisor.

Usage:
  baremetal <command> [options]

Commands:
  up       <name> [--fixed-ip] [--fixed-ip-public[=<ip>]]
                    Bring up a VM (creates and registers it if new).
                    --fixed-ip assigns a static IP in 192.168.56.0/21 so
                    VMs can reach each other directly over a private network.
                    --fixed-ip-public bridges the VM onto your LAN: DHCP
                    (router-assigned IP) by default, or a static LAN IP when
                    given as --fixed-ip-public=<ip>.
  assign   <name> [--fixed-ip[=<ip>]] [--fixed-ip-public[=<ip>]] [--reload]
                    Give an existing registered machine a private and/or
                    public network address (e.g. a machine that only answers
                    on 127.0.0.1 via forwarded ports).  --reload applies the
                    change immediately (vagrant reload / up).
  down     <name>   Halt a running VM.
  ssh      <name>   Open an SSH session to the VM.
  destroy  <name>   Destroy a VM and remove it from the registry.
  status            List all registered VMs and their states.
  list              Alias for status.
  info     <name>   Show detailed information about a machine.
  sync     <name>   Sync metadata from a running legacy 'default' VM
                    into the registry under <name>.
  connect  <origin-ip> <target-ip> [--sudo]
                    Set up SSH key auth from origin VM to target VM.
                    --sudo also enables passwordless sudo on the target.
  chain-connect [user@]<IP1> [user@]<IP2> [...] [--sudo] [--user <name>]
                    Propagate SSH key auth along a chain of hosts.
                    Each hop gets key-based access to the next one.
                    Each hop may pin its own user (rodrigo@192.168.129.154);
                    plain IPs use the --user default (or vagrant).
                    --sudo enables passwordless sudo on the last host.
  chain-connect --status [--format text|diagram|json|html]
                    Show all saved chains and their last-verified status.
                    --format diagram renders a topology diagram made of text;
                    --format json emits engine-neutral graph data;
                    --format html writes a self-contained browser viewer.
                    --diagram, --json and --html are shortcuts for --format.
  chain-connect --status-update
                    Probe each hop live and update the saved status.
  install-dependencies [--low-stamina|--high-stamina] [--skip-vagrant]
                    Install what 'baremetal up' needs on a fresh host
                    (ruby, Vagrant, VirtualBox, SSH key, ansible/vagrant/.env).
                    Idempotent; the legacy install.sh keeps working too.

Examples:
  baremetal install-dependencies Prepare a fresh machine, then 'baremetal up'.
  baremetal up dev1              Create and start a VM named 'dev1'.
  baremetal up dev1 --fixed-ip   Same, but with a static private IP.
  baremetal up dev1 --fixed-ip-public
                                 Bridge dev1 onto your LAN (DHCP IP).
  baremetal up dev1 --fixed-ip-public=192.168.129.60
                                 Bridge dev1 onto your LAN with a static IP.
  baremetal assign default --fixed-ip --fixed-ip-public --reload
                                 Give the port-forwarded 'default' VM a
                                 private IP plus a LAN (DHCP) IP, applied now.
  baremetal up dev1 --low-stamina
                                 Create dev1 with conservative resources
                                 (saved per-machine in the registry).
  baremetal up default           Start the default VM (legacy port mappings).
  baremetal ssh dev1             SSH into dev1.
  baremetal down dev1            Halt dev1.
  baremetal destroy dev1         Destroy dev1 permanently.
  baremetal list                 Show all registered VMs.
  baremetal sync legacy1         Import the running 'default' VM as 'legacy1'.
  baremetal connect 192.168.56.10 192.168.56.11
                                 Set up SSH from origin to target VM.
  baremetal connect 192.168.56.10 192.168.56.11 --sudo
                                 Same, plus passwordless sudo on target.
  baremetal chain-connect 192.168.56.10 192.168.129.156 192.168.129.159
                                 SSH chain: origin → macbook → libretranslate.
  baremetal chain-connect 192.168.56.10 rodrigo@192.168.129.156 192.168.129.159
                                 Same chain, hop 2 uses the rodrigo user.
  baremetal chain-connect --status
                                 Show saved chains and connectivity status.
  baremetal chain-connect --status --format diagram
                                 Show saved chains as a text diagram.
  baremetal chain-connect --status --format json > topology.json
                                 Export topology data for a browser graph.
  baremetal chain-connect --status --format html > topology.html
                                 Self-contained interactive browser diagram.
  baremetal chain-connect --status-update
                                 Probe each hop live and update the status.

Fixed IP (VM-to-VM networking):
  When --fixed-ip is used, the machine gets a static IP on a VirtualBox
  host-only network (192.168.56.0/21).  This allows direct SSH between VMs:

    baremetal up vm1 --fixed-ip      # gets e.g. 192.168.56.10
    baremetal up vm2 --fixed-ip      # gets e.g. 192.168.56.11
    # From inside vm1:
    ssh vagrant@192.168.56.11       # reaches vm2 directly

  You can also add --fixed-ip to an existing machine:

    baremetal up default --fixed-ip  # allocates IP for existing 'default'
    baremetal assign default --fixed-ip
                                      # same, without booting/starting it
                                      # (add --reload to apply immediately)

  Use 'baremetal info <name>' to see the assigned IP.

Public IP (LAN networking):
  --fixed-ip-public attaches an extra bridged (public_network) adapter,
  so the VM appears on your LAN like a physical device: it is reachable
  from every device on the LAN and shows up in your router's client list.

    baremetal up vm1 --fixed-ip-public
        # bridged adapter, IP assigned automatically by the router's DHCP
    baremetal up vm1 --fixed-ip-public=192.168.129.60
        # bridged adapter with a static LAN IP

  Add or change addresses on an existing machine without touching it:

    baremetal assign vm1 --fixed-ip-public
    baremetal assign vm1 --fixed-ip-public=192.168.129.60 --reload

  Static IPs must be free on the LAN and outside the router's DHCP pool
  (or reserved for the VM in the router).  The netmask used for static
  public IPs comes from PUBLIC_NETWORK_NETMASK in ansible/vagrant/.env
  (default 255.255.255.0).  Bridging over Wi-Fi works for outgoing traffic,
  but other LAN devices reaching into the VM can be unreliable; an
  Ethernet bridge is the most dependable setup.

  Machines without --fixed-ip-public default to DHCP on the bridge.

Stamina (per-machine resource allocation):
  --high-stamina gives the machine 1/3 of host RAM, 1/2 of host CPUs and
  1/3 of host disk; --low-stamina gives 1/6 RAM, 1/3 CPUs and 1/6 disk
  (the same ratios install.sh uses).  The level is saved per machine in
  the registry, so different VMs can have different sizes:

    baremetal up bigvm --high-stamina
    baremetal up smallvm --low-stamina
    baremetal up bigvm --low-stamina    # resizes on the next reload

  Machines without a stamina setting use the global VM_MEMORY / VM_CPUS /
  VM_DISK_SIZE values written to ansible/vagrant/.env by install.sh.

Files:
  Machine registry:  ansible/vagrant/.baremetal-machines.yml
  Chain registry:    ansible/vagrant/.baremetal-chains.yml
  Vagrant directory: ansible/vagrant/
EOF
}

baremetal_main() {
  baremetal_init_context
  baremetal_init_colors

  local command="${1:-help}"
  if [ "$#" -gt 0 ]; then
    shift
  fi

  case "$command" in
    up)
      baremetal_run_up "$@"
      ;;
    assign)
      baremetal_run_assign "$@"
      ;;
    down)
      baremetal_run_down "$@"
      ;;
    ssh)
      baremetal_run_ssh "$@"
      ;;
    destroy)
      baremetal_run_destroy "$@"
      ;;
    status|list)
      baremetal_run_list "$@"
      ;;
    info)
      baremetal_run_info "$@"
      ;;
    sync)
      baremetal_run_sync "$@"
      ;;
    connect)
      baremetal_run_connect "$@"
      ;;
    chain-connect)
      baremetal_run_chain_connect "$@"
      ;;
    install-dependencies)
      baremetal_run_install_dependencies "$@"
      ;;
    help|-h|--help)
      baremetal_run_help
      ;;
    *)
      baremetal_log "Unknown command: $command"
      baremetal_run_help
      exit 1
      ;;
  esac
}
