#!/usr/bin/env bash
# Creates the edge LXC: Traefik (TLS for LAN names), cloudflared (public tunnel), Tailscale (remote access).
# Run through install.sh, or directly from a clone: bash ct/edge.sh
# License: MIT
# shellcheck disable=SC2034  # CT_* variables are consumed by lib/common.sh (lxc_create)
set -Eeuo pipefail
HS_ROOT="${HS_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
HS_RAW="${HS_RAW:-https://raw.githubusercontent.com/r0aringthunder/home-server/${HS_REF:-main}}"
# shellcheck source=../lib/common.sh
source "$HS_ROOT/lib/common.sh"

preflight
core_config

CT_ID="${HS_ID_EDGE:-$(next_id)}"
CT_HOST="edge"; CT_CPU=1; CT_RAM=512; CT_DISK=4
CT_IP="$EDGE_IP"; CT_TAGS="home-server;proxy"; CT_TUN=1
check_ip_free "$CT_IP"

ACME_EMAIL="${ACME_EMAIL:-}"
CF_DNS_API_TOKEN="${CF_DNS_API_TOKEN:-}"
CF_TUNNEL_TOKEN="${CF_TUNNEL_TOKEN:-}"
TS_AUTHKEY="${TS_AUTHKEY:-}"
ACME_STAGING="${ACME_STAGING:-0}"
ROUTER_URL="${ROUTER_URL:-}"

prompt ACME_EMAIL "Let's Encrypt" "Email for Let's Encrypt expiry notices:" ""
valid_email "$ACME_EMAIL" || die "A valid email is required for Let's Encrypt."

prompt_secret CF_DNS_API_TOKEN "Cloudflare API token" \
"Paste a Cloudflare API token with:
  Zone > Zone > Read
  Zone > DNS > Edit
scoped to ${DOMAIN} only (see docs/CLOUDFLARE.md). It is used for Let's Encrypt DNS-01 certificates."
[[ -n "$CF_DNS_API_TOKEN" ]] || die "A Cloudflare API token is required (set CF_DNS_API_TOKEN for unattended runs)."
valid_token "$CF_DNS_API_TOKEN" || die "The Cloudflare token contains unexpected characters."

msg_info "Checking the Cloudflare token"
verify="$(curl -fsS -m 20 -K <(printf 'header = "Authorization: Bearer %s"\n' "$CF_DNS_API_TOKEN") \
  https://api.cloudflare.com/client/v4/user/tokens/verify 2>/dev/null || true)"
if grep -q '"status":"active"' <<<"$verify"; then
  msg_ok "Cloudflare token is active"
else
  die "Cloudflare did not accept that token. Re-create it per docs/CLOUDFLARE.md."
fi

prompt_secret CF_TUNNEL_TOKEN "Cloudflare Tunnel (optional)" \
"Paste the Cloudflare Tunnel token (Zero Trust > Networks > Tunnels) to publish ${S3_HOST} publicly.
Leave empty to skip; you can add it later with: pct exec <id> -- hs-set-tunnel-token"
[[ -z "$CF_TUNNEL_TOKEN" ]] || valid_token "$CF_TUNNEL_TOKEN" || die "The tunnel token contains unexpected characters."

prompt_secret TS_AUTHKEY "Tailscale (optional)" \
"Paste a Tailscale auth key (tskey-auth-...) so this container joins your tailnet as a subnet router for ${LAN_CIDR}.
Leave empty to skip and log in manually later (docs/TAILSCALE.md)."
[[ -z "$TS_AUTHKEY" ]] || valid_token "$TS_AUTHKEY" || die "The Tailscale key contains unexpected characters."

prompt ROUTER_URL "Router web UI" "How is the router's web UI served? (include http:// or https://):" "http://${ROUTER_IP}"
[[ "$ROUTER_URL" =~ ^https?://[A-Za-z0-9.:-]+$ ]] || die "Invalid router URL: $ROUTER_URL"
PVE_URL="https://${PVE_IP}:8006"
S3_URL="http://${GARAGE_IP}:3900"

lxc_create
envf="$HS_WORK/hs.env"
write_env "$envf" DOMAIN HOME_SUB S3_HOST LAN_CIDR ACME_EMAIL ACME_STAGING CF_DNS_API_TOKEN \
  CF_TUNNEL_TOKEN TS_AUTHKEY ROUTER_URL PVE_URL S3_URL
lxc_run_installer edge-install.sh "$envf"
conf_set ID_EDGE "$CT_ID"

echo
msg_ok "Edge container $CT_ID is installed"
echo "   Services:   https://router.${HOME_SUB}.${DOMAIN}   https://${HOME_SUB}.${DOMAIN}   https://${S3_HOST}"
echo "   Add more:   pct exec $CT_ID -- nano /etc/home-server/services.conf && pct exec $CT_ID -- home-sync"
[[ -n "$CF_TUNNEL_TOKEN" ]] || echo "   ${YW}Tunnel not configured${CL}: see docs/CLOUDFLARE.md"
[[ -n "$TS_AUTHKEY" ]] || echo "   ${YW}Tailscale not joined${CL}: see docs/TAILSCALE.md"
