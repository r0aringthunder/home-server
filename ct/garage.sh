#!/usr/bin/env bash
# Creates the Garage LXC: a lightweight single-node S3-compatible object store.
# Run through install.sh, or directly from a clone: bash ct/garage.sh
# License: MIT
# shellcheck disable=SC2034  # CT_* variables are consumed by lib/common.sh (lxc_create)
set -Eeuo pipefail
HS_ROOT="${HS_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
HS_RAW="${HS_RAW:-https://raw.githubusercontent.com/r0aringthunder/home-server/${HS_REF:-main}}"
# shellcheck source=../lib/common.sh
source "$HS_ROOT/lib/common.sh"

preflight
core_config

CT_ID="${HS_ID_GARAGE:-$(next_id)}"
CT_HOST="garage"; CT_CPU=2; CT_RAM=1024
CT_IP="$GARAGE_IP"; CT_TAGS="home-server;s3"; CT_TUN=0
check_ip_free "$CT_IP"

GARAGE_DISK="${GARAGE_DISK:-}"
GARAGE_BUCKET="${GARAGE_BUCKET:-}"
GARAGE_KEY_NAME="${GARAGE_KEY_NAME:-}"
prompt GARAGE_DISK "Garage storage" "Disk size in GB for object data (grow later with pct resize):" "50"
prompt GARAGE_BUCKET "First bucket" "Name of the first bucket to create:" "main"
prompt GARAGE_KEY_NAME "Access key" "Name for the first access key:" "home"
[[ "$GARAGE_DISK" =~ ^[0-9]+$ && "$GARAGE_DISK" -ge 5 ]] || die "Disk size must be a number of GB (5 or more)."
[[ "$GARAGE_BUCKET" =~ ^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$ ]] || die "Invalid bucket name: $GARAGE_BUCKET"
[[ "$GARAGE_KEY_NAME" =~ ^[A-Za-z0-9._-]+$ ]] || die "Invalid key name: $GARAGE_KEY_NAME"
CT_DISK="$GARAGE_DISK"

lxc_create
envf="$HS_WORK/hs.env"
write_env "$envf" GARAGE_BUCKET GARAGE_KEY_NAME
lxc_run_installer garage-install.sh "$envf"
conf_set ID_GARAGE "$CT_ID"

echo
msg_ok "Garage is running in container $CT_ID"
echo "   S3 endpoint (LAN):  http://${GARAGE_IP}:3900   region: garage   path-style addressing"
echo "   Via Traefik (TLS):  https://${S3_HOST}  (once the edge container is installed)"
