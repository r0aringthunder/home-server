#!/usr/bin/env bash
# Adds garage-webui (a community web UI for Garage) to the EXISTING Garage LXC and publishes it on the
# LAN only, at https://garage.<home-sub>.<domain>, through Traefik on the edge container.
# Run through install.sh (menu: webui), or directly from a clone: bash ct/garage-webui.sh
# License: MIT
set -Eeuo pipefail
HS_ROOT="${HS_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
HS_RAW="${HS_RAW:-https://raw.githubusercontent.com/r0aringthunder/home-server/${HS_REF:-main}}"
# shellcheck source=../lib/common.sh
source "$HS_ROOT/lib/common.sh"

preflight
core_config
conf_load

running() { [[ "$(pct status "$1" 2>/dev/null || true)" == *running* ]]; }

CT_ID="${ID_GARAGE:-}"
[[ -n "$CT_ID" ]] || die "No Garage container is recorded. Install Garage first (install.sh garage)."
running "$CT_ID" || die "The Garage container ($CT_ID) is not running. Start it with: pct start $CT_ID"

UI_HOST="garage.${HOME_SUB}.${DOMAIN}"
valid_domain "$UI_HOST" || die "Invalid hostname: $UI_HOST"

UI_USER="${UI_USER:-}"
UI_PASS="${UI_PASS:-}"
prompt UI_USER "Garage web UI" "Username for the Garage web UI:" "admin"
if [[ -z "$UI_PASS" ]]; then
  prompt_secret UI_PASS "Garage web UI" "Choose a password for the Garage web UI (12+ characters).
Anyone who can log in has full control of Garage, so make it strong and unique:"
  if interactive; then
    UI_PASS2=""
    prompt_secret UI_PASS2 "Garage web UI" "Repeat the password:"
    [[ "$UI_PASS" == "$UI_PASS2" ]] || die "Passwords did not match."
  fi
fi
[[ "$UI_USER" =~ ^[A-Za-z0-9._-]+$ ]] || die "Username may only contain letters, digits, . _ -"
((${#UI_PASS} >= 12)) || die "Password must be at least 12 characters (set UI_PASS or answer the prompt)."
((${#UI_PASS} <= 72)) || die "Password must be at most 72 characters (the bcrypt limit)."

envf="$HS_WORK/hs.env"
write_env "$envf" UI_USER UI_PASS EDGE_IP GARAGE_IP
lxc_run_installer garage-webui-install.sh "$envf"

# ---- Publish it through Traefik on the edge container.
echo
published=0
if [[ -n "${ID_EDGE:-}" ]] && running "$ID_EDGE"; then
  msg_info "Adding ${UI_HOST} to the edge container"
  # shellcheck disable=SC2016  # $1/$2 must expand inside the container's shell, not here
  pct exec "$ID_EDGE" -- bash -c '
    grep -qF -- "$1 " /etc/home-server/services.conf || printf "%s %s\n" "$1" "$2" >>/etc/home-server/services.conf
    /usr/local/sbin/home-sync' _ "$UI_HOST" "http://${GARAGE_IP}:3909"
  published=1
else
  msg_warn "The edge container is not installed or not running. Add this line to /etc/home-server/services.conf on it, then run home-sync:"
  echo "   ${UI_HOST} http://${GARAGE_IP}:3909"
fi

if ((published)); then
  msg_info "Checking https://${UI_HOST} (with certificate verification)"
  code="000"
  for _ in 1 2 3 4 5; do
    code="$(curl -sS -m 10 --resolve "${UI_HOST}:443:${EDGE_IP}" -o /dev/null -w '%{http_code}' "https://${UI_HOST}/" 2>/dev/null || true)"
    [[ "$code" == "200" ]] && break
    sleep 2
  done
  if [[ "$code" == "200" ]]; then
    msg_ok "https://${UI_HOST} answers with a trusted certificate"
  else
    msg_warn "https://${UI_HOST} did not answer cleanly (HTTP ${code}). Is the Let's Encrypt certificate issued? See docs/TROUBLESHOOTING.md"
  fi
fi

# Direct access to port 3909 from this host should be refused: the UI must only be used through HTTPS.
direct="$(curl -sS -m 4 -o /dev/null -w '%{http_code}' "http://${GARAGE_IP}:3909/" 2>/dev/null || true)"
if [[ "$direct" == "000" || -z "$direct" ]]; then
  msg_ok "Direct http://${GARAGE_IP}:3909 is blocked (only Traefik can reach the UI)"
else
  msg_warn "http://${GARAGE_IP}:3909 is reachable directly from the LAN (HTTP ${direct}); use the HTTPS name only."
fi

echo
msg_ok "Garage web UI is installed in container $CT_ID"
echo "   Open:     https://${UI_HOST}   (user: ${UI_USER})"
echo "   Scope:    LAN and Tailscale only; it is not on the public Cloudflare tunnel"
echo "   Remove:   pct exec $CT_ID -- systemctl disable --now garage-webui"
