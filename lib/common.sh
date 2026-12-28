#!/usr/bin/env bash
# Shared helpers for the host-side scripts (run on the Proxmox VE node).
# Source this file; do not execute it. License: MIT
# shellcheck disable=SC2034  # variables here are read by the sourcing ct/*.sh scripts

HS_CONF_DIR="/etc/home-server"
HS_CONF="${HS_CONF_DIR}/home.env"      # non-secret settings only (domain, IPs, container IDs)
HS_TITLE="home-server for Proxmox VE"

RD=$'\e[31m'; GN=$'\e[32m'; YW=$'\e[33m'; BL=$'\e[34m'; CL=$'\e[0m'
msg_info() { echo -e " ${BL}…${CL} $1"; }
msg_ok()   { echo -e " ${GN}✔${CL} $1"; }
msg_warn() { echo -e " ${YW}!${CL} $1"; }
msg_err()  { echo -e " ${RD}✘${CL} $1" >&2; }
die()      { msg_err "$1"; exit 1; }

# Evaluated once: -t 1 is false inside $(...) command substitutions.
HS_INTERACTIVE=0
[[ "${HS_YES:-0}" != "1" && -t 0 && -t 1 ]] && HS_INTERACTIVE=1
interactive() { [[ "$HS_INTERACTIVE" == "1" ]]; }

HS_WORK="$(mktemp -d)"
HS_CT_CREATED=""
HS_VM_CREATED=""   # space-separated VM ids created by this run
hs_on_exit() {
  local rc=$?
  rm -rf "$HS_WORK"
  if ((rc != 0)) && [[ -n "$HS_CT_CREATED" ]]; then
    msg_err "Setup failed. Container $HS_CT_CREATED was left in place for debugging."
    echo "   Inspect:  pct enter $HS_CT_CREATED"
    echo "   Remove:   pct stop $HS_CT_CREATED; pct destroy $HS_CT_CREATED --purge"
  fi
  if ((rc != 0)) && [[ -n "${HS_VM_CREATED// /}" ]]; then
    local id
    msg_err "Setup failed. These VMs were left in place for debugging:${HS_VM_CREATED}"
    for id in $HS_VM_CREATED; do
      echo "   Remove VM $id:  qm stop $id; qm destroy $id --purge"
    done
  fi
}
trap hs_on_exit EXIT

# ---------- validation ----------
valid_ipv4() {
  local ip="$1" o
  [[ "$ip" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || return 1
  local IFS=.
  for o in $ip; do ((10#$o <= 255)) || return 1; done
}
valid_domain() { [[ "$1" =~ ^([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z]{2,}$ ]]; }
valid_label()  { [[ "$1" =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?$ ]]; }
valid_email()  { [[ "$1" =~ ^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$ ]]; }
valid_token()  { [[ "$1" =~ ^[A-Za-z0-9._~+/=:-]+$ ]]; }   # API tokens/keys: no quotes, spaces or shell metacharacters

ip2int() { local a b c d; IFS=. read -r a b c d <<<"$1"; echo $(((a << 24) | (b << 16) | (c << 8) | d)); }
int2ip() { echo "$((($1 >> 24) & 255)).$((($1 >> 16) & 255)).$((($1 >> 8) & 255)).$(($1 & 255))"; }
net_of() { # ip prefix -> network CIDR
  local mask=$(((0xFFFFFFFF << (32 - $2)) & 0xFFFFFFFF))
  echo "$(int2ip $(($(ip2int "$1") & mask)))/$2"
}

# ---------- prompts ----------
# prompt VAR "title" "text" "default"   (skipped when VAR is already set in the environment)
prompt() {
  local __v="$1" out
  [[ -z "${!__v:-}" ]] || return 0
  if interactive; then
    out="$(whiptail --backtitle "$HS_TITLE" --title "$2" --inputbox "$3" 13 72 "$4" 3>&1 1>&2 2>&3)" || exit 1
    printf -v "$__v" '%s' "$out"
  else
    printf -v "$__v" '%s' "$4"
  fi
}
# prompt_secret VAR "title" "text"   (hidden input; non-interactive runs must preset VAR)
prompt_secret() {
  local __v="$1" out
  [[ -z "${!__v:-}" ]] || return 0
  interactive || { printf -v "$__v" '%s' ""; return 0; }
  out="$(whiptail --backtitle "$HS_TITLE" --title "$2" --passwordbox "$3" 13 72 3>&1 1>&2 2>&3)" || exit 1
  printf -v "$__v" '%s' "$out"
}
# ask_yesno "title" "text" default(1|0) -> returns 0 for yes
ask_yesno() {
  interactive || { [[ "$3" == "1" ]]; return; }
  whiptail --backtitle "$HS_TITLE" --title "$1" --yesno "$2" 14 72
}

# ---------- persisted non-secret config ----------
# shellcheck disable=SC1090
conf_load() { if [[ -r "$HS_CONF" ]]; then source "$HS_CONF"; fi; }
conf_set() { # KEY VALUE
  install -d -m 0755 "$HS_CONF_DIR"
  touch "$HS_CONF"
  local tmp="$HS_WORK/conf.new"
  grep -v "^$1=" "$HS_CONF" >"$tmp" || true
  printf '%s=%q\n' "$1" "$2" >>"$tmp"
  install -m 0644 "$tmp" "$HS_CONF"
}

# ---------- preflight ----------
preflight() {
  [[ $EUID -eq 0 ]] || die "Run as root on the Proxmox VE host."
  command -v pveversion >/dev/null 2>&1 || die "This must run on a Proxmox VE host (pveversion not found)."
  command -v pct >/dev/null 2>&1 || die "pct not found."
  local ver
  ver="$(pveversion | sed -n 's|^pve-manager/\([0-9]*\)\..*|\1|p')"
  [[ -n "$ver" && "$ver" -ge 8 ]] || die "Proxmox VE 8.x or newer required (found: $(pveversion))."
  case "$(uname -m)" in x86_64 | aarch64) ;; *) die "Unsupported architecture $(uname -m).";; esac
  command -v whiptail >/dev/null 2>&1 || { apt-get update -qq && apt-get install -y -qq whiptail; }
  conf_load
  msg_ok "Preflight passed ($(pveversion | cut -d/ -f2))"
}

# ---------- network detection ----------
detect_net() {
  local dev cidr
  DET_GW="$(ip -4 route show default | awk '/default/{print $3; exit}')"
  dev="$(ip -4 route show default | awk '/default/{print $5; exit}')"
  cidr="$(ip -4 -o addr show dev "$dev" | awk '{print $4; exit}')"
  DET_BRIDGE="$dev"
  DET_PVE_IP="${cidr%/*}"
  DET_PREFIX="${cidr#*/}"
  [[ -n "$DET_GW" && -n "$DET_PVE_IP" ]] || die "Could not detect the host's default network."
}

# ---------- shared settings (domain, LAN, addresses) ----------
# Asks for anything missing and stores it in /etc/home-server/home.env.
core_config() {
  detect_net
  local base="${DET_GW%.*}"
  prompt DOMAIN "Your domain" "Registered domain managed in Cloudflare (e.g. example.com):" "${DOMAIN:-}"
  valid_domain "$DOMAIN" || die "Invalid domain: '$DOMAIN'"
  prompt HOME_SUB "Internal zone" "Label for the LAN zone. Services get names like router.<label>.${DOMAIN}:" "${HOME_SUB:-home}"
  valid_label "$HOME_SUB" || die "Invalid label: '$HOME_SUB'"
  prompt LAN_BRIDGE "Bridge" "Proxmox bridge the containers attach to:" "${LAN_BRIDGE:-$DET_BRIDGE}"
  prompt LAN_GW "Gateway" "LAN gateway (your router):" "${LAN_GW:-$DET_GW}"
  prompt LAN_PREFIX "Netmask" "LAN prefix length (24 = 255.255.255.0):" "${LAN_PREFIX:-$DET_PREFIX}"
  prompt ROUTER_IP "Router" "Router address (served at router.${HOME_SUB}.${DOMAIN}):" "${ROUTER_IP:-$LAN_GW}"
  prompt PVE_IP "Proxmox" "Proxmox host address (served at ${HOME_SUB}.${DOMAIN}):" "${PVE_IP:-$DET_PVE_IP}"
  prompt ADGUARD_IP "AdGuard" "Static address for the AdGuard Home container:" "${ADGUARD_IP:-${base}.53}"
  prompt EDGE_IP "Edge" "Static address for the edge container (Traefik, Tailscale, cloudflared):" "${EDGE_IP:-${base}.80}"
  prompt GARAGE_IP "Garage" "Static address for the Garage S3 container:" "${GARAGE_IP:-${base}.90}"
  prompt S3_HOST "S3 hostname" "Public + internal S3 hostname:" "${S3_HOST:-s3.${DOMAIN}}"
  local v
  for v in LAN_GW ROUTER_IP PVE_IP ADGUARD_IP EDGE_IP GARAGE_IP; do
    valid_ipv4 "${!v}" || die "Invalid IPv4 address for $v: '${!v}'"
  done
  [[ "$LAN_PREFIX" =~ ^[0-9]{1,2}$ && "$LAN_PREFIX" -ge 8 && "$LAN_PREFIX" -le 30 ]] || die "Invalid prefix: $LAN_PREFIX"
  LAN_CIDR="$(net_of "$LAN_GW" "$LAN_PREFIX")"
  for v in DOMAIN HOME_SUB LAN_BRIDGE LAN_GW LAN_PREFIX ROUTER_IP PVE_IP ADGUARD_IP EDGE_IP GARAGE_IP S3_HOST LAN_CIDR; do
    conf_set "$v" "${!v}"
  done
  msg_ok "Settings saved to $HS_CONF"
}

# Refuse an address that already answers on the LAN.
check_ip_free() {
  if ping -c1 -W1 "$1" >/dev/null 2>&1; then
    die "$1 already answers on the network. Pick another address (edit $HS_CONF or unset it)."
  fi
}

# ---------- storage / template ----------
pick_storage() { # content label -> echoes the chosen storage
  local content="$1" label="$2"
  local -a names=() menu=()
  mapfile -t names < <(pvesm status -content "$content" 2>/dev/null | awk 'NR>1{print $1}')
  ((${#names[@]} > 0)) || die "No storage supports '$content'. Enable it under Datacenter → Storage."
  if ((${#names[@]} == 1)) || ! interactive; then echo "${names[0]}"; return; fi
  local n
  for n in "${names[@]}"; do menu+=("$n" ""); done
  whiptail --backtitle "$HS_TITLE" --title "$label" --menu "Select storage:" 15 60 6 "${menu[@]}" 3>&1 1>&2 2>&3
}

ensure_template() { # sets TEMPLATE_REF
  local ver="${HS_OS_VERSION:-12}"
  [[ -n "${HS_TEMPLATE_STORAGE:-}" ]] || HS_TEMPLATE_STORAGE="$(pick_storage vztmpl "Template storage")"
  msg_info "Updating template list"
  pveam update >/dev/null 2>&1 || msg_warn "pveam update failed; using cached list"
  local tmpl
  tmpl="$(pveam available --section system | awk -v v="debian-${ver}-standard" '$2 ~ v {print $2}' | sort -V | tail -1)"
  [[ -n "$tmpl" ]] || die "No Debian ${ver} template found via pveam."
  if ! pveam list "$HS_TEMPLATE_STORAGE" | awk '{print $1}' | grep -q "/${tmpl}\$"; then
    msg_info "Downloading $tmpl"
    pveam download "$HS_TEMPLATE_STORAGE" "$tmpl" >/dev/null
  fi
  TEMPLATE_REF="${HS_TEMPLATE_STORAGE}:vztmpl/${tmpl}"
  msg_ok "Template ready: $tmpl"
}

# ---------- container lifecycle ----------
# lxc_create  uses: CT_ID CT_HOST CT_CPU CT_RAM CT_DISK CT_IP CT_TAGS CT_TUN (0/1)
lxc_create() {
  [[ -n "${HS_STORAGE:-}" ]] || HS_STORAGE="$(pick_storage rootdir "Container storage")"
  ensure_template
  if pct status "$CT_ID" >/dev/null 2>&1 || qm status "$CT_ID" >/dev/null 2>&1; then
    die "ID $CT_ID is already in use."
  fi
  local net="name=eth0,bridge=${LAN_BRIDGE},firewall=0,ip=${CT_IP}/${LAN_PREFIX},gw=${LAN_GW}"
  msg_info "Creating container $CT_ID ($CT_HOST, $CT_IP)"
  pct create "$CT_ID" "$TEMPLATE_REF" \
    --hostname "$CT_HOST" --cores "$CT_CPU" --memory "$CT_RAM" --swap 256 \
    --rootfs "${HS_STORAGE}:${CT_DISK}" --net0 "$net" \
    --nameserver "1.1.1.1 9.9.9.9" --features nesting=1 \
    --unprivileged 1 --ostype debian --onboot 1 --tags "$CT_TAGS" >/dev/null
  HS_CT_CREATED="$CT_ID"
  if [[ "${CT_TUN:-0}" == "1" ]]; then
    modprobe tun 2>/dev/null || true
    [[ -c /dev/net/tun ]] || die "/dev/net/tun is missing on the Proxmox host."
    {
      echo 'lxc.cgroup2.devices.allow: c 10:200 rwm'
      echo 'lxc.mount.entry: /dev/net/tun dev/net/tun none bind,create=file'
    } >>"/etc/pve/lxc/${CT_ID}.conf"
  fi
  msg_ok "Container created"
  msg_info "Starting container"
  pct start "$CT_ID"
  lxc_wait_online
  msg_ok "Container is online"
}

lxc_wait_online() {
  local _
  for _ in $(seq 1 60); do
    pct exec "$CT_ID" -- getent hosts deb.debian.org >/dev/null 2>&1 && return 0
    sleep 2
  done
  die "Container has no network/DNS after 120s. Check the bridge, gateway and address."
}

# lxc_run_installer <install-script-name> <env-file>
# Pushes the installer and its env file (which may hold secrets), runs it, and always removes both.
lxc_run_installer() {
  local name="$1" envf="$2" script="$HS_WORK/$1" rc=0
  fetch_file "install/$name" "$script"
  pct push "$CT_ID" "$script" /root/hs-install.sh --perms 0700
  pct push "$CT_ID" "$envf" /root/.hs-install.env --perms 0600
  msg_info "Running installer inside the container (this can take a few minutes)"
  pct exec "$CT_ID" -- env LANG=C.UTF-8 LC_ALL=C.UTF-8 bash /root/hs-install.sh || rc=$?
  pct exec "$CT_ID" -- rm -f /root/hs-install.sh /root/.hs-install.env || true
  return "$rc"
}

# fetch_file <repo-relative-path> <dest>  (local checkout first, GitHub otherwise)
fetch_file() {
  local rel="$1" dest="$2"
  if [[ -n "${HS_ROOT:-}" && -r "$HS_ROOT/$rel" ]]; then
    cp "$HS_ROOT/$rel" "$dest"
  else
    curl -fsSL "${HS_RAW}/${rel}?cb=$(date +%s)" -o "$dest" || die "Could not download $rel from $HS_RAW"
  fi
}

# write_env <file> VAR [VAR...]   -> shell-quoted KEY=VALUE lines, mode 600
write_env() {
  local f="$1" v
  shift
  ( umask 077
    : >"$f"
    for v in "$@"; do printf '%s=%q\n' "$v" "${!v:-}" >>"$f"; done )
}

next_id() { pvesh get /cluster/nextid; }
