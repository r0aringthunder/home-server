#!/usr/bin/env bash
# home-server: guided installer for a Proxmox VE homelab (AdGuard Home, Traefik, Tailscale, Cloudflare Tunnel, Garage S3).
# Run on the Proxmox VE host shell as root:
#   bash -c "$(curl -fsSL https://raw.githubusercontent.com/r0aringthunder/home-server/main/install.sh)"
# Or from a clone:  bash install.sh
# License: MIT
set -Eeuo pipefail

HS_REF="${HS_REF:-main}"
HS_RAW="${HS_RAW:-https://raw.githubusercontent.com/r0aringthunder/home-server/${HS_REF}}"
FILES=(
  lib/common.sh lib/vm.sh
  ct/adguard.sh ct/edge.sh ct/garage.sh ct/garage-webui.sh ct/platform.sh
  install/adguard-install.sh install/edge-install.sh install/garage-install.sh install/garage-webui-install.sh
  install/platform-control-install.sh install/platform-worker-install.sh
)

# Use the local checkout when there is one, otherwise download everything into a temp dir.
here="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" 2>/dev/null && pwd || true)"
if [[ -n "$here" && -r "$here/lib/common.sh" ]]; then
  HS_ROOT="$here"
else
  HS_ROOT="$(mktemp -d)"
  trap 'rm -rf "$HS_ROOT"' EXIT
  for f in "${FILES[@]}"; do
    mkdir -p "$HS_ROOT/$(dirname "$f")"
    # The unique query string bypasses GitHub's raw CDN cache, so a fresh push is served immediately.
    curl -fsSL "${HS_RAW}/${f}?cb=$(date +%s)" -o "$HS_ROOT/$f" || { echo "Could not download $f from $HS_RAW" >&2; exit 1; }
  done
fi
export HS_ROOT HS_RAW HS_REF

run() { bash "$HS_ROOT/ct/$1.sh"; }

choice="${1:-}"
if [[ -z "$choice" ]]; then
  if [[ -t 0 && -t 1 ]] && command -v whiptail >/dev/null 2>&1; then
    choice="$(whiptail --backtitle "home-server for Proxmox VE" --title "What to install" --menu \
"Order matters for a first install: AdGuard, then Garage, then Edge.
Each step asks only what it needs." 19 78 7 \
      all     "Everything, in order (recommended)" \
      adguard "AdGuard Home (DNS) only" \
      garage  "Garage S3 object storage only" \
      edge    "Edge only: Traefik + cloudflared + Tailscale" \
      webui   "Garage web UI (optional, LAN only; after Garage + Edge)" \
      platform "Coolify platform: 2 VMs to host your and friends' apps (optional)" \
      quit    "Exit" 3>&1 1>&2 2>&3)" || exit 0
  else
    echo "Usage: install.sh {all|adguard|garage|edge|webui|platform}" >&2
    exit 1
  fi
fi

case "$choice" in
  all) run adguard; run garage; run edge ;;
  adguard | garage | edge) run "$choice" ;;
  webui) run garage-webui ;;
  platform) run platform ;;
  quit) exit 0 ;;
  *) echo "Unknown choice: $choice (use all, adguard, garage, edge, webui or platform)" >&2; exit 1 ;;
esac
