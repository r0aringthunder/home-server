#!/usr/bin/env bash
# Runs INSIDE the Garage LXC (pushed and executed by ct/garage.sh).
# Installs Garage as a single-node S3 store, applies its layout, and creates a bucket + key.
# License: MIT
set -Eeuo pipefail
export DEBIAN_FRONTEND=noninteractive
# pct exec starts with a minimal PATH that omits /usr/local/bin and /usr/local/sbin.
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
trap 'echo " ✘ install failed at line $LINENO" >&2' ERR

# shellcheck disable=SC1091
source /root/.hs-install.env
msg() { echo " → $*"; }

GARAGE_VERSION="v2.6.0"
# Garage publishes no checksum files, so these hashes were recorded from the official download
# (https://garagehq.deuxfleurs.fr/_releases/v2.6.0/<target>/garage) on 2026-12-28.
SHA256_X86_64="c270bd65431ca32f0b0d5df23bab71e3b64a08517fdf9037968f146ed17c51c7"
SHA256_AARCH64="529903efab83da4a0284e66891edcec6491af26e2dacca148f860245d39e7ff4"

case "$(uname -m)" in
  x86_64) target=x86_64-unknown-linux-musl; want="$SHA256_X86_64" ;;
  aarch64) target=aarch64-unknown-linux-musl; want="$SHA256_AARCH64" ;;
  *) echo " ✘ unsupported architecture $(uname -m)" >&2; exit 1 ;;
esac

msg "Installing prerequisites"
apt-get update -qq
apt-get install -y -qq ca-certificates curl openssl >/dev/null

msg "Downloading Garage ${GARAGE_VERSION}"
tmp="$(mktemp -d)"
curl -fsSL "https://garagehq.deuxfleurs.fr/_releases/${GARAGE_VERSION}/${target}/garage" -o "$tmp/garage"
have="$(sha256sum "$tmp/garage" | awk '{print $1}')"
[[ "$have" == "$want" ]] || { echo " ✘ checksum mismatch for garage (want $want, got $have)" >&2; exit 1; }
install -m 0755 "$tmp/garage" /usr/local/bin/garage
rm -rf "$tmp"
msg "Checksum verified"

id garage >/dev/null 2>&1 || useradd --system --home /var/lib/garage --shell /usr/sbin/nologin garage
install -d -o garage -g garage -m 0750 /var/lib/garage /var/lib/garage/meta /var/lib/garage/data
install -d -o root -g garage -m 0750 /etc/garage

( umask 077
  openssl rand -hex 32 >/etc/garage/rpc_secret
  openssl rand -base64 32 >/etc/garage/admin_token )
# Garage refuses secret files that are not exactly mode 0600 (group access counts as "world-readable").
# The daemon runs as the garage user and owns them; root (the CLI) can always read them.
chown garage:garage /etc/garage/rpc_secret /etc/garage/admin_token
chmod 600 /etc/garage/rpc_secret /etc/garage/admin_token

cat >/etc/garage/garage.toml <<'EOF'
metadata_dir = "/var/lib/garage/meta"
data_dir = "/var/lib/garage/data"
db_engine = "sqlite"
replication_factor = 1

rpc_bind_addr = "127.0.0.1:3901"
rpc_public_addr = "127.0.0.1:3901"
rpc_secret_file = "/etc/garage/rpc_secret"

[s3_api]
s3_region = "garage"
api_bind_addr = "0.0.0.0:3900"

[admin]
api_bind_addr = "127.0.0.1:3903"
admin_token_file = "/etc/garage/admin_token"
EOF
chmod 644 /etc/garage/garage.toml

cat >/etc/systemd/system/garage.service <<'EOF'
[Unit]
Description=Garage S3 object store
After=network-online.target
Wants=network-online.target

[Service]
User=garage
Group=garage
Environment=RUST_LOG=garage=info
ExecStart=/usr/local/bin/garage -c /etc/garage/garage.toml server
NoNewPrivileges=true
ProtectSystem=full
ReadWritePaths=/var/lib/garage
ProtectHome=true
LimitNOFILE=42000
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable --now garage >/dev/null 2>&1

G="/usr/local/bin/garage -c /etc/garage/garage.toml"
msg "Waiting for Garage to start"
for _ in $(seq 1 30); do
  $G status >/dev/null 2>&1 && break
  sleep 2
done
if ! $G status >/dev/null 2>&1; then
  echo " ✘ Garage did not start." >&2
  echo "--- systemctl status garage ---" >&2
  systemctl status garage --no-pager -n 5 2>&1 | head -12 >&2 || true
  echo "--- journalctl -u garage ---" >&2
  journalctl -u garage -n 30 --no-pager >&2 || true
  echo "--- garage status (CLI error) ---" >&2
  $G status 2>&1 | tail -5 >&2 || true
  exit 1
fi

# Portable awk (Debian's mawk has no {n} repetition): the node ID is a 16-character hex first column.
node_id="$($G status | awk 'length($1)==16 && $1 ~ /^[0-9a-f]+$/ {print $1; exit}')"
[[ -n "$node_id" ]] || { echo " ✘ could not read the node ID from 'garage status':" >&2; $G status >&2; exit 1; }

msg "Applying single-node layout (node ${node_id})"
$G layout assign -z dc1 -c 1G "$node_id" >/dev/null
$G layout apply --version 1 >/dev/null

msg "Creating bucket '${GARAGE_BUCKET}' and key '${GARAGE_KEY_NAME}'"
$G bucket create "$GARAGE_BUCKET" >/dev/null
keyout="$($G key create "$GARAGE_KEY_NAME")"
$G bucket allow --read --write --owner "$GARAGE_BUCKET" --key "$GARAGE_KEY_NAME" >/dev/null

echo
echo "================ SAVE THIS: shown only now ================"
echo "$keyout"
echo "==========================================================="
echo

msg "Checking the S3 endpoint"
code="$(curl -sS -m 10 -o /dev/null -w '%{http_code}' http://127.0.0.1:3900/ || true)"
case "$code" in
  403 | 200 | 400) msg "S3 API is answering on :3900 (HTTP ${code}; 403 is expected without credentials)" ;;
  *) echo " ! Unexpected response from :3900 (HTTP ${code})" >&2 ;;
esac

apt-get clean
msg "Done"
