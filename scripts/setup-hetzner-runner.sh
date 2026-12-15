#!/usr/bin/env bash
# End-to-end setup for a static Hetzner Linux SSH CI runner (Cloud OR Dedicated Robot/Auction)
# wired directly into `runners` on the host where this script runs.
#
# Subcommands:
#   setup-hetzner-runner.sh up [--name drover-ci-1] [--alias hetzner] [--type cx53] [--location fsn1] [--slots auto] [--qualify ~/forge/repo.git ...]
#       Create a Hetzner Cloud Ubuntu 24.04 server, wait for cloud-init bootstrap,
#       update ~/.ssh/config, register with `runners`, sync needs, and optionally qualify repos.
#
#   setup-hetzner-runner.sh attach --ip <IP> [--alias hetzner] [--slots auto] [--qualify ~/forge/repo.git ...]
#       Use an EXISTING Ubuntu 24.04 Linux box (e.g. Hetzner Dedicated Robot / Server Auction):
#       updates ~/.ssh/config, runs the bootstrap over SSH, registers with `runners`, syncs, and qualifies.
#
#   setup-hetzner-runner.sh status
#       Show hcloud servers and `runners machine ls`.
#
#   setup-hetzner-runner.sh down [--name drover-ci-1] [--alias hetzner]
#       Remove from `runners` and delete the Hetzner Cloud server (stops hourly billing).
#
#   setup-hetzner-runner.sh bootstrap-script
#       Print the raw Ubuntu 24.04 bootstrap script.

set -euo pipefail

export PATH="/opt/homebrew/bin:/usr/local/bin:$HOME/.local/bin:$PATH"

DEFAULT_NAME="drover-ci-1"
DEFAULT_ALIAS="hetzner"
DEFAULT_TYPE="cpx42"
DEFAULT_LOCATION="hel1"
DEFAULT_IMAGE="ubuntu-24.04"
SSH_KEY_NAME="mini-runner"
FW_NAME="drover-ci-fw"

tmp_init=""
cleanup() { [ -z "$tmp_init" ] || rm -f "$tmp_init"; }
trap cleanup EXIT

die() { echo "error: $*" >&2; exit 1; }
log() { printf '\n==> %s\n' "$*"; }

require_hcloud() {
  command -v hcloud >/dev/null || die "hcloud not installed (run: brew install hcloud)"
  hcloud context active >/dev/null 2>&1 || die "no active hcloud context (run: hcloud context create drover-ci)"
}

print_bootstrap_script() {
  cat <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y --no-install-recommends \
  ca-certificates curl git gnupg jq unzip zip sudo tzdata locales xz-utils rsync shellcheck \
  build-essential pkg-config libssl-dev python3 ruby \
  docker.io iptables kmod pigz \
  postgresql-client skopeo poppler-utils libreoffice-calc \
  fonts-liberation xdg-utils wget libasound2t64 libatk-bridge2.0-0t64 libatk1.0-0t64 \
  libatspi2.0-0t64 libcairo2 libcups2t64 libdbus-1-3 libexpat1 libgbm1 libglib2.0-0t64 \
  libgtk-3-0t64 libnspr4 libnss3 libpango-1.0-0 libudev1 libvulkan1 libx11-6 libxcb1 \
  libxcomposite1 libxdamage1 libxext6 libxfixes3 libxkbcommon0 libxrandr2

systemctl enable --now docker

# Install mise into /usr/local/bin (always on non-interactive SSH PATH)
if ! command -v mise >/dev/null 2>&1; then
  curl -fsSL https://mise.run | MISE_INSTALL_PATH=/usr/local/bin/mise sh
  chmod 0755 /usr/local/bin/mise
fi

# Install rustup into /opt/rust and symlink /root/.{cargo,rustup} + /usr/local/bin
# so both interactive shells and non-interactive SSH (`mise` / `runners`) find it.
export RUSTUP_HOME=/opt/rust/rustup CARGO_HOME=/opt/rust/cargo
mkdir -p /opt/rust/rustup /opt/rust/cargo /root/.cache/gatekeeper

# runners' service-postgres runs initdb as the postgres user under /root/lane-builds;
# /root at 700 blocks it ("Permission denied"). 711 = traverse only, not list.
chmod 711 /root
if [ ! -x /opt/rust/cargo/bin/rustup ]; then
  curl -fsSL https://sh.rustup.rs | sh -s -- -y --no-modify-path --profile minimal --default-toolchain stable
fi
rm -rf /root/.cargo /root/.rustup
ln -s /opt/rust/cargo /root/.cargo
ln -s /opt/rust/rustup /root/.rustup
ln -sf /opt/rust/cargo/bin/rustup /usr/local/bin/rustup
ln -sf /opt/rust/cargo/bin/cargo /usr/local/bin/cargo
ln -sf /opt/rust/cargo/bin/rustc /usr/local/bin/rustc

# Install sccache into /usr/local/bin
if ! command -v sccache >/dev/null 2>&1; then
  ARCH="$(uname -m)"
  SCCACHE_VER="0.10.0"
  curl -fsSL -o /tmp/sccache.tgz \
    "https://github.com/mozilla/sccache/releases/download/v${SCCACHE_VER}/sccache-v${SCCACHE_VER}-${ARCH}-unknown-linux-musl.tar.gz"
  tar -C /usr/local/bin --strip-components=1 -xzf /tmp/sccache.tgz \
    "sccache-v${SCCACHE_VER}-${ARCH}-unknown-linux-musl/sccache"
  rm -f /tmp/sccache.tgz
fi

cat <<'ENV' >/etc/profile.d/runners.sh
export RUSTUP_HOME=/opt/rust/rustup
export CARGO_HOME=/opt/rust/cargo
export MISE_TRUSTED_CONFIG_PATHS=/
export MISE_IDIOMATIC_VERSION_FILE_ENABLE_TOOLS=node,rust
export PATH="/opt/rust/cargo/bin:/root/.local/share/mise/shims:/usr/local/bin:$PATH"
ENV

date -u +"%Y-%m-%dT%H:%M:%SZ" >/var/lib/runners-bootstrap.done
EOF
}

update_ssh_config() {
  local alias="$1" ip="$2" key_priv="$3"
  local cfg="$HOME/.ssh/config"
  mkdir -p "$HOME/.ssh"
  touch "$cfg"
  chmod 600 "$cfg"

  # Remove any previous managed block for this alias
  python3 - "$cfg" "$alias" "$ip" "$key_priv" <<'PY'
import re, sys
cfg, alias, ip, key_priv = sys.argv[1:]
text = open(cfg).read()
begin = f"# BEGIN hetzner-runner:{alias}"
end = f"# END hetzner-runner:{alias}"
pattern = re.compile(re.escape(begin) + r".*?" + re.escape(end) + r"\n?", re.S)
text = pattern.sub("", text).rstrip() + "\n"
block = f"""
{begin}
Host {alias}
  HostName {ip}
  User root
  IdentityFile {key_priv}
  ServerAliveInterval 30
  ServerAliveCountMax 6
{end}
"""
open(cfg, "w").write(text + block)
PY
  # Clear any old host key for the new IP or alias
  ssh-keygen -R "$ip" >/dev/null 2>&1 || true
  ssh-keygen -R "$alias" >/dev/null 2>&1 || true
}

wait_for_ssh() {
  local alias="$1"
  log "Waiting for SSH on $alias..."
  for _ in $(seq 1 40); do
    if ssh -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new -o BatchMode=yes "$alias" 'echo ok' >/dev/null 2>&1; then
      return 0
    fi
    sleep 3
  done
  die "SSH never became reachable on $alias"
}

wait_for_bootstrap() {
  local alias="$1"
  log "Waiting for cloud-init bootstrap to complete on $alias..."
  for i in $(seq 1 60); do
    if ssh -o BatchMode=yes "$alias" 'test -f /var/lib/runners-bootstrap.done' >/dev/null 2>&1; then
      log "Bootstrap ready on $alias:"
      ssh -o BatchMode=yes "$alias" 'docker --version; mise --version; rustup --version; sccache --version; df -h /'
      return 0
    fi
    if [ $((i % 6)) -eq 0 ]; then
      echo "  still bootstrapping (${i}0s)..."
    fi
    sleep 10
  done
  echo "Cloud-init tail:" >&2
  ssh -o BatchMode=yes "$alias" 'tail -n 30 /var/log/cloud-init-output.log' >&2 || true
  die "bootstrap timed out on $alias"
}

auto_slots_for_host() {
  local alias="$1"
  local mem_gb
  mem_gb="$(ssh -o BatchMode=yes "$alias" "awk '/MemTotal/ {print int(\$2/1024/1024)}' /proc/meminfo")"
  if [ "${mem_gb:-0}" -ge 56 ]; then
    echo 6
  elif [ "${mem_gb:-0}" -ge 28 ]; then
    echo 4
  else
    echo 2
  fi
}

wire_runners() {
  local alias="$1" slots="$2"
  shift 2
  local qualify_repos=("$@")

  if ! command -v runners >/dev/null 2>&1; then
    log "Note: 'runners' CLI not found on this machine; skipping machine add/sync."
    return 0
  fi

  if [ "$slots" = "auto" ]; then
    slots="$(auto_slots_for_host "$alias")"
    log "Auto-selected --slots $slots based on host RAM"
  fi

  log "Registering $alias with runners (--tag linux --ssh $alias --slots $slots)..."
  runners machine add "$alias" --tag linux --ssh "$alias" --slots "$slots"

  log "Syncing packages & tools on $alias..."
  runners machine sync "$alias"

  for repo in "${qualify_repos[@]}"; do
    [ -n "$repo" ] || continue
    log "Qualifying $alias for $repo..."
    runners qualify "$alias" --repo "$repo" --sha staging
  done

  log "Current runners machines:"
  runners machine ls
}

cmd_up() {
  require_hcloud

  local name="$DEFAULT_NAME"
  local alias="$DEFAULT_ALIAS"
  local stype="$DEFAULT_TYPE"
  local location="$DEFAULT_LOCATION"
  local slots="auto"
  local ssh_key_priv="$HOME/.ssh/id_ed25519"
  local qualify_repos=()

  while [ $# -gt 0 ]; do
    case "$1" in
      --name) name="$2"; shift 2 ;;
      --alias) alias="$2"; shift 2 ;;
      --type) stype="$2"; shift 2 ;;
      --location) location="$2"; shift 2 ;;
      --slots) slots="$2"; shift 2 ;;
      --ssh-key) ssh_key_priv="$2"; shift 2 ;;
      --qualify) qualify_repos+=("$2"); shift 2 ;;
      *) die "unknown option: $1" ;;
    esac
  done

  local ssh_key_pub="${ssh_key_priv}.pub"
  if ! hcloud ssh-key describe "$SSH_KEY_NAME" >/dev/null 2>&1; then
    [ -f "$ssh_key_pub" ] || die "SSH public key not found: $ssh_key_pub"
    log "Uploading SSH key $SSH_KEY_NAME..."
    hcloud ssh-key create --name "$SSH_KEY_NAME" --public-key-from-file "$ssh_key_pub"
  fi

  if ! hcloud firewall describe "$FW_NAME" >/dev/null 2>&1; then
    log "Creating SSH-only firewall $FW_NAME..."
    hcloud firewall create --name "$FW_NAME"
    hcloud firewall add-rule "$FW_NAME" \
      --direction in --protocol tcp --port 22 \
      --source-ips 0.0.0.0/0 --source-ips ::/0
  fi

  tmp_init="$(mktemp)"
  print_bootstrap_script >"$tmp_init"

  log "Creating Hetzner Cloud server $name ($stype in $location)..."
  hcloud server create \
    --name "$name" \
    --type "$stype" \
    --image "$DEFAULT_IMAGE" \
    --location "$location" \
    --ssh-key "$SSH_KEY_NAME" \
    --firewall "$FW_NAME" \
    --user-data-from-file "$tmp_init"

  local ip
  ip="$(hcloud server ip "$name")"
  log "Server $name created at IPv4: $ip"

  update_ssh_config "$alias" "$ip" "$ssh_key_priv"
  wait_for_ssh "$alias"
  wait_for_bootstrap "$alias"
  wire_runners "$alias" "$slots" "${qualify_repos[@]}"
}

cmd_attach() {
  local ip=""
  local alias="$DEFAULT_ALIAS"
  local slots="auto"
  local ssh_key_priv="$HOME/.ssh/id_ed25519"
  local qualify_repos=()

  while [ $# -gt 0 ]; do
    case "$1" in
      --ip) ip="$2"; shift 2 ;;
      --alias) alias="$2"; shift 2 ;;
      --slots) slots="$2"; shift 2 ;;
      --ssh-key) ssh_key_priv="$2"; shift 2 ;;
      --qualify) qualify_repos+=("$2"); shift 2 ;;
      *) die "unknown option: $1" ;;
    esac
  done
  [ -n "$ip" ] || die "--ip <IP> is required"

  update_ssh_config "$alias" "$ip" "$ssh_key_priv"
  wait_for_ssh "$alias"

  log "Running bootstrap script over SSH on $alias ($ip)..."
  print_bootstrap_script | ssh -o BatchMode=yes "$alias" 'bash -s'
  wire_runners "$alias" "$slots" "${qualify_repos[@]}"
}

cmd_down() {
  require_hcloud
  local name="$DEFAULT_NAME"
  local alias="$DEFAULT_ALIAS"
  while [ $# -gt 0 ]; do
    case "$1" in
      --name) name="$2"; shift 2 ;;
      --alias) alias="$2"; shift 2 ;;
      *) die "unknown option: $1" ;;
    esac
  done
  if command -v runners >/dev/null 2>&1; then
    runners machine rm "$alias" 2>/dev/null || true
  fi
  hcloud server delete "$name"
}

case "${1:-}" in
  up) shift; cmd_up "$@" ;;
  attach) shift; cmd_attach "$@" ;;
  down) shift; cmd_down "$@" ;;
  status)
    command -v hcloud >/dev/null 2>&1 && { log "Hetzner Cloud servers:"; hcloud server list; } || true
    command -v runners >/dev/null 2>&1 && { log "runners machines:"; runners machine ls; } || true
    ;;
  bootstrap-script) print_bootstrap_script ;;
  *)
    cat <<USAGE
Usage:
  $(basename "$0") up     [--name $DEFAULT_NAME] [--alias $DEFAULT_ALIAS] [--type $DEFAULT_TYPE] [--location $DEFAULT_LOCATION] [--slots auto] [--qualify <repo> ...]
  $(basename "$0") attach --ip <IP> [--alias $DEFAULT_ALIAS] [--slots auto] [--qualify <repo> ...]
  $(basename "$0") down   [--name $DEFAULT_NAME] [--alias $DEFAULT_ALIAS]
  $(basename "$0") status
  $(basename "$0") bootstrap-script
USAGE
    exit 64
    ;;
esac
