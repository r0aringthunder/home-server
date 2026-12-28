#!/usr/bin/env bash
# Creates a small self-hosted platform (PaaS) with Coolify, as two Debian 12 VMs:
#   control  runs Coolify itself (dashboard, database, proxy)
#   apps     runs the containers that you and your friends deploy; Coolify manages it over SSH
# Run through install.sh (menu: platform), or directly from a clone: bash ct/platform.sh
# License: MIT
set -Eeuo pipefail
HS_ROOT="${HS_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
HS_RAW="${HS_RAW:-https://raw.githubusercontent.com/r0aringthunder/home-server/${HS_REF:-main}}"
# shellcheck source=../lib/common.sh
source "$HS_ROOT/lib/common.sh"
# shellcheck source=../lib/vm.sh
source "$HS_ROOT/lib/vm.sh"

preflight
core_config

[[ "$(uname -m)" == "x86_64" ]] || die "The platform step supports x86_64 Proxmox hosts only."
for tool in qm ssh ssh-keygen curl sha512sum; do
  command -v "$tool" >/dev/null 2>&1 || die "Required tool not found: $tool"
done

base="${LAN_GW%.*}"
PLATFORM_CONTROL_IP="${PLATFORM_CONTROL_IP:-}"
PLATFORM_APPS_IP="${PLATFORM_APPS_IP:-}"
prompt PLATFORM_CONTROL_IP "Coolify control VM" "Static address for the VM that runs Coolify:" "${base}.91"
prompt PLATFORM_APPS_IP "Apps VM" "Static address for the VM that runs your and your friends' containers:" "${base}.92"
for v in PLATFORM_CONTROL_IP PLATFORM_APPS_IP; do
  valid_ipv4 "${!v}" || die "Invalid IPv4 address for $v: '${!v}'"
done
[[ "$PLATFORM_CONTROL_IP" != "$PLATFORM_APPS_IP" ]] || die "The control and apps VMs need different addresses."
for v in LAN_GW ROUTER_IP PVE_IP ADGUARD_IP EDGE_IP GARAGE_IP; do
  [[ "${!v}" != "$PLATFORM_CONTROL_IP" && "${!v}" != "$PLATFORM_APPS_IP" ]] || die "That address is already used by $v (${!v})."
done
check_ip_free "$PLATFORM_CONTROL_IP"
check_ip_free "$PLATFORM_APPS_IP"

# Storage first, so the prompts can show what is really available.
VM_STORAGE="${HS_VM_STORAGE:-$(pick_storage images "VM disk storage")}"
free_kb="$(pvesm status -storage "$VM_STORAGE" 2>/dev/null | awk 'NR>1 {print $6}')"
free_gb=""
[[ "$free_kb" =~ ^[0-9]+$ ]] && free_gb=$((free_kb / 1024 / 1024))
avail_mb="$(awk '/MemAvailable/ {print int($2 / 1024)}' /proc/meminfo)"
total_mb="$(awk '/MemTotal/ {print int($2 / 1024)}' /proc/meminfo)"
host_cores="$(nproc)"

CONTROL_RAM="${PLATFORM_CONTROL_RAM:-}"
APPS_CPU="${PLATFORM_APPS_CPU:-}"
APPS_RAM="${PLATFORM_APPS_RAM:-}"
APPS_DISK="${PLATFORM_APPS_DISK:-}"
prompt CONTROL_RAM "Control VM memory" "Memory for the Coolify control VM, in MB (3072 = 3 GB; Coolify needs at least 2048). This host has about ${avail_mb} MB free:" "3072"
prompt APPS_CPU "Apps VM CPUs" "CPU cores for the apps VM (this host has ${host_cores}):" "4"
prompt APPS_RAM "Apps VM memory" "Memory for the apps VM, in MB (6144 = 6 GB; builds and containers run here):" "6144"
prompt APPS_DISK "Apps VM disk" "Disk size for the apps VM, in GB (80 = 80 GB; images, volumes and logs live here). Storage '${VM_STORAGE}' has about ${free_gb:-?} GB free:" "80"
for v in CONTROL_RAM APPS_CPU APPS_RAM APPS_DISK; do
  [[ "${!v}" =~ ^[0-9]+$ ]] || die "$v must be a number."
done
((CONTROL_RAM >= 2048)) || die "The control VM needs at least 2048 MB."
((APPS_CPU >= 1 && APPS_CPU <= 64)) || die "Apps CPUs must be between 1 and 64."
((APPS_RAM >= 2048)) || die "The apps VM needs at least 2048 MB."
((APPS_DISK >= 20)) || die "The apps VM needs at least 20 GB."
CONTROL_DISK="${PLATFORM_CONTROL_DISK:-30}"
CONTROL_CPU=2

# Refuse sizes the host cannot satisfy (set HS_ALLOW_OVERCOMMIT=1 to override on purpose).
if [[ "${HS_ALLOW_OVERCOMMIT:-0}" != "1" ]]; then
  ((CONTROL_RAM + APPS_RAM + 2048 <= total_mb)) ||
    die "The VMs ask for $((CONTROL_RAM + APPS_RAM)) MB of memory, but this host has ${total_mb} MB in total and Proxmox needs about 2 GB. Memory is in MB (6144 = 6 GB)."
  ((APPS_CPU <= host_cores)) || die "The apps VM asks for ${APPS_CPU} CPUs but this host has ${host_cores}."
  if [[ -n "$free_gb" ]]; then
    ((CONTROL_DISK + APPS_DISK + 2 <= free_gb)) ||
      die "The VMs need $((CONTROL_DISK + APPS_DISK)) GB of disk, but storage '$VM_STORAGE' has only ${free_gb} GB free. Disk is in GB (80 = 80 GB)."
  fi
fi
if ((CONTROL_RAM + APPS_RAM + 1024 > avail_mb)); then
  msg_warn "The VMs ask for $((CONTROL_RAM + APPS_RAM)) MB but only about ${avail_mb} MB is free right now; other guests may be using the rest."
fi

COOLIFY_ADMIN_NAME="${COOLIFY_ADMIN_NAME:-}"
COOLIFY_ADMIN_EMAIL="${COOLIFY_ADMIN_EMAIL:-}"
COOLIFY_ADMIN_PASS="${COOLIFY_ADMIN_PASS:-}"
prompt COOLIFY_ADMIN_NAME "Coolify admin" "Name for the Coolify admin account:" "admin"
prompt COOLIFY_ADMIN_EMAIL "Coolify admin" "Email address for the Coolify admin account (used to log in; it does not need to receive mail):" ""
if [[ -z "$COOLIFY_ADMIN_PASS" ]]; then
  prompt_secret COOLIFY_ADMIN_PASS "Coolify admin" "Choose the Coolify admin password (12+ characters with upper and lower case, a digit and a symbol).
The admin has root-level control of the platform, so make it strong and unique:"
  if interactive; then
    COOLIFY_ADMIN_PASS2=""
    prompt_secret COOLIFY_ADMIN_PASS2 "Coolify admin" "Repeat the password:"
    [[ "$COOLIFY_ADMIN_PASS" == "$COOLIFY_ADMIN_PASS2" ]] || die "Passwords did not match."
  fi
fi
[[ "$COOLIFY_ADMIN_NAME" =~ ^[A-Za-z0-9_-]{3,64}$ ]] || die "Admin name: 3 to 64 letters, digits, _ or -."
valid_email "$COOLIFY_ADMIN_EMAIL" || die "A valid email address is required for the Coolify admin."
valid_coolify_password "$COOLIFY_ADMIN_PASS" ||
  die "Password must be 12 to 128 characters with upper and lower case, a digit and a symbol, and no quotes, backslashes, backticks, \$ or spaces."

conf_set PLATFORM_CONTROL_IP "$PLATFORM_CONTROL_IP"
conf_set PLATFORM_APPS_IP "$PLATFORM_APPS_IP"

ensure_ssh_key
ensure_vm_image

# ---------------------------------------------------------------- control VM (Coolify)
VM_ID="${HS_ID_PLATFORM_CONTROL:-$(next_id)}"
VM_NAME="coolify"; VM_CPU="$CONTROL_CPU"; VM_RAM="$CONTROL_RAM"; VM_DISK="$CONTROL_DISK"
VM_IP="$PLATFORM_CONTROL_IP"; VM_TAGS="home-server;platform"
CONTROL_ID="$VM_ID"
vm_create
vm_wait_ssh "$PLATFORM_CONTROL_IP"
envf="$HS_WORK/control.env"
write_env "$envf" COOLIFY_ADMIN_NAME COOLIFY_ADMIN_EMAIL COOLIFY_ADMIN_PASS
vm_run_installer "$PLATFORM_CONTROL_IP" platform-control-install.sh "$envf"
conf_set ID_PLATFORM_CONTROL "$CONTROL_ID"

# Coolify's own SSH key for managing servers; the apps VM must trust it.
COOLIFY_KEY_PATH="$(vm_ssh "$PLATFORM_CONTROL_IP" 'sudo cat /root/.hs-localhost-key-path' </dev/null)"
COOLIFY_PUBKEY="$(vm_ssh "$PLATFORM_CONTROL_IP" 'sudo cat /root/.hs-localhost-key.pub' </dev/null)"
[[ "$COOLIFY_KEY_PATH" =~ ^/data/coolify/ssh/keys/ssh_key@[A-Za-z0-9]+$ ]] || die "Unexpected Coolify key path from the control VM: '$COOLIFY_KEY_PATH'"
[[ "$COOLIFY_PUBKEY" =~ ^ssh-ed25519\ [A-Za-z0-9+/=]+$ ]] || die "Could not read Coolify's SSH public key from the control VM."

# ---------------------------------------------------------------- apps VM
VM_ID="${HS_ID_PLATFORM_APPS:-$(next_id)}"
VM_NAME="coolify-apps"; VM_CPU="$APPS_CPU"; VM_RAM="$APPS_RAM"; VM_DISK="$APPS_DISK"
VM_IP="$PLATFORM_APPS_IP"; VM_TAGS="home-server;platform"
APPS_ID="$VM_ID"
vm_create
vm_wait_ssh "$PLATFORM_APPS_IP"
# shellcheck disable=SC2034  # read by write_env below
CONTROL_IP="$PLATFORM_CONTROL_IP"
envf="$HS_WORK/apps.env"
write_env "$envf" CONTROL_IP COOLIFY_PUBKEY
vm_run_installer "$PLATFORM_APPS_IP" platform-worker-install.sh "$envf"
conf_set ID_PLATFORM_APPS "$APPS_ID"

# ---------------------------------------------------------------- check the trust between the two
msg_info "Checking that Coolify can log into the apps VM"
probe="$(vm_ssh "$PLATFORM_CONTROL_IP" "sudo ssh -i ${COOLIFY_KEY_PATH} -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=8 -o LogLevel=ERROR root@${PLATFORM_APPS_IP} 'echo hs-ok'" </dev/null 2>&1 || true)"
if [[ "$probe" == *hs-ok* ]]; then
  msg_ok "Coolify's key can log into the apps VM as root"
else
  msg_warn "Coolify's key could not log into the apps VM yet (${probe:-no output}). See docs/TROUBLESHOOTING.md"
fi

# ---------------------------------------------------------------- LAN name for the dashboard (admin)
INFRA_HOST="infra.${HOME_SUB}.${DOMAIN}"
INFRA_URL=""
running() { [[ "$(pct status "$1" 2>/dev/null || true)" == *running* ]]; }
if [[ -n "${ID_EDGE:-}" ]] && running "$ID_EDGE"; then
  msg_info "Adding ${INFRA_HOST} to the edge container"
  # shellcheck disable=SC2016  # $1/$2 must expand inside the container's shell, not here
  if pct exec "$ID_EDGE" -- bash -c '
    grep -qF -- "$1 " /etc/home-server/services.conf || printf "%s %s\n" "$1" "$2" >>/etc/home-server/services.conf
    /usr/local/sbin/home-sync' _ "$INFRA_HOST" "http://${PLATFORM_CONTROL_IP}:8000"; then
    INFRA_URL="https://${INFRA_HOST}"
  else
    msg_warn "Could not add the route to the edge container."
  fi
else
  msg_warn "The edge container is not running, so ${INFRA_HOST} was not set up. Add this line to /etc/home-server/services.conf on it, then run home-sync:"
  echo "   ${INFRA_HOST} http://${PLATFORM_CONTROL_IP}:8000"
fi

echo
msg_ok "Platform installed: Coolify control VM $CONTROL_ID, apps VM $APPS_ID"
echo "   Dashboard:  ${INFRA_URL:-http://${PLATFORM_CONTROL_IP}:8000}   (log in with ${COOLIFY_ADMIN_EMAIL})"
echo "   Fallback:   http://${PLATFORM_CONTROL_IP}:8000"
echo "   Next:       add the apps VM as a server in Coolify (docs/PLATFORM.md, step 1)"
echo "   Admin SSH:  ssh -i ${HS_SSH_KEY} ${VM_USER}@${PLATFORM_CONTROL_IP}   (and @${PLATFORM_APPS_IP})"
echo "   Remove:     qm stop <id>; qm destroy <id> --purge   (ids ${CONTROL_ID} and ${APPS_ID})"
