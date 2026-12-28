#!/usr/bin/env bash
# Creates the AdGuard Home LXC (network-wide DNS + split-horizon rewrites).
# Run through install.sh, or directly from a clone: bash ct/adguard.sh
# License: MIT
# shellcheck disable=SC2034  # CT_* variables are consumed by lib/common.sh (lxc_create)
set -Eeuo pipefail
HS_ROOT="${HS_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
HS_RAW="${HS_RAW:-https://raw.githubusercontent.com/r0aringthunder/home-server/${HS_REF:-main}}"
# shellcheck source=../lib/common.sh
source "$HS_ROOT/lib/common.sh"

preflight
core_config

CT_ID="${HS_ID_ADGUARD:-$(next_id)}"
CT_HOST="adguard"; CT_CPU=1; CT_RAM=512; CT_DISK=4
CT_IP="$ADGUARD_IP"; CT_TAGS="home-server;dns"; CT_TUN=0
check_ip_free "$CT_IP"

AG_USER="${AG_USER:-}"
AG_PASS="${AG_PASS:-}"
prompt AG_USER "AdGuard admin" "Username for the AdGuard Home web UI:" "admin"
if [[ -z "$AG_PASS" ]]; then
  prompt_secret AG_PASS "AdGuard admin" "Choose an AdGuard Home admin password (12+ characters):"
  if interactive; then
    AG_PASS2=""
    prompt_secret AG_PASS2 "AdGuard admin" "Repeat the password:"
    [[ "$AG_PASS" == "$AG_PASS2" ]] || die "Passwords did not match."
  fi
fi
[[ "$AG_USER" =~ ^[A-Za-z0-9._-]+$ ]] || die "Username may only contain letters, digits, . _ -"
((${#AG_PASS} >= 12)) || die "Password must be at least 12 characters (set AG_PASS or answer the prompt)."
# Reject characters that would break the JSON/curl handling in the installer.
[[ "$AG_PASS" != *[\"\\\'\`\$]* ]] || die "Password must not contain quotes, backslashes, backticks or \$."

AG_UPSTREAMS="${AG_UPSTREAMS:-https://dns.cloudflare.com/dns-query https://dns.quad9.net/dns-query}"
AG_BOOTSTRAP="${AG_BOOTSTRAP:-1.1.1.1 9.9.9.9}"

lxc_create
envf="$HS_WORK/hs.env"
write_env "$envf" AG_USER AG_PASS DOMAIN HOME_SUB EDGE_IP S3_HOST AG_UPSTREAMS AG_BOOTSTRAP
lxc_run_installer adguard-install.sh "$envf"
conf_set ID_ADGUARD "$CT_ID"

echo
msg_ok "AdGuard Home is running in container $CT_ID"
echo "   Web UI:   http://${ADGUARD_IP}/   (user: ${AG_USER})"
echo "   DNS:      ${ADGUARD_IP}:53"
echo "   Next:     set your router's DHCP DNS server to ${ADGUARD_IP} (see docs/ROUTER-AND-DNS.md)"
