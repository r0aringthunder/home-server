#!/usr/bin/env bash
# Runs INSIDE the Garage LXC (pushed and executed by ct/garage-webui.sh).
# Installs garage-webui (a community web UI for Garage) as a LAN-only service: it listens on the
# container's LAN address, only the edge container (Traefik) may connect, and a login is mandatory.
# License: MIT
set -Eeuo pipefail
export DEBIAN_FRONTEND=noninteractive
# pct exec starts with a minimal PATH that omits /usr/local/bin and /usr/local/sbin.
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
trap 'echo " ✘ install failed at line $LINENO" >&2' ERR

# shellcheck disable=SC1091
source /root/.hs-install.env
msg() { echo " → $*"; }
warn() { echo " ! $*" >&2; }
fail() { echo " ✘ $*" >&2; exit 1; }

: "${UI_USER:?}" "${UI_PASS:?}" "${EDGE_IP:?}" "${GARAGE_IP:?}"
PORT=3909

# The project publishes no checksums, so these SHA-256 values were recorded from the v1.1.0 release assets.
WUI_VERSION="1.1.0"
case "$(uname -m)" in
  x86_64) arch=amd64; want=180b5946957928f6cef1683c484a69d3b6c4f0ec00e132402863fc8ff824e746 ;;
  aarch64) arch=arm64; want=89c2f4502c00e8edc207612234d0ddcd96147155165b5c662dd2c71849adf42f ;;
  *) fail "unsupported architecture $(uname -m)" ;;
esac

[[ -s /etc/garage/admin_token ]] || fail "/etc/garage/admin_token not found: is this the Garage container?"
systemctl is-active --quiet garage || fail "the garage service is not running"

msg "Installing prerequisites"
apt-get update -qq
apt-get install -y -qq ca-certificates curl jq apache2-utils >/dev/null

msg "Downloading garage-webui v${WUI_VERSION} (linux_${arch})"
tmp="$(mktemp -d)"
bin="garage-webui-v${WUI_VERSION}-linux-${arch}"
curl -fsSL "https://github.com/khairul169/garage-webui/releases/download/${WUI_VERSION}/${bin}" -o "$tmp/$bin"
have="$(sha256sum "$tmp/$bin" | awk '{print $1}')"
[[ "$have" == "$want" ]] || fail "checksum mismatch for $bin (got $have)"
install -m 0755 "$tmp/$bin" /usr/local/bin/garage-webui
rm -rf "$tmp"
msg "Checksum verified"

id garage-webui >/dev/null 2>&1 || useradd --system --home /nonexistent --shell /usr/sbin/nologin garage-webui

# bcrypt hash of the UI password, read from stdin so it never appears on a command line.
hash="$(printf '%s\n' "$UI_PASS" | htpasswd -niBC 10 "$UI_USER")"
# shellcheck disable=SC2016  # the \$ are regex-escaped literal dollar signs of the bcrypt format
re='^[A-Za-z0-9._-]+:\$2[aby]\$[0-9]{2}\$.{53}$'
[[ "$hash" =~ $re ]] || fail "could not create a password hash"
admin_token="$(cat /etc/garage/admin_token)"
[[ "$admin_token" =~ ^[A-Za-z0-9._~+/=-]+$ ]] || fail "the Garage admin token has unexpected characters"

# Only root (systemd) reads this file. CONFIG_PATH points nowhere on purpose: the UI would otherwise
# parse garage.toml and can exit on fields it does not understand; the settings below are enough.
install -d -m 0755 /etc/garage-webui
( umask 077
  cat >/etc/garage-webui/env <<EOF
HOST=${GARAGE_IP}
PORT=${PORT}
CONFIG_PATH=/nonexistent/garage.toml
API_BASE_URL=http://127.0.0.1:3903
API_ADMIN_KEY=${admin_token}
S3_ENDPOINT_URL=http://127.0.0.1:3900
S3_REGION=garage
AUTH_USER_PASS=${hash}
EOF
)
chown root:root /etc/garage-webui/env
chmod 600 /etc/garage-webui/env

# $$ is systemd's escape for a literal $, so the shell sees $AUTH_USER_PASS: no login set, no start.
cat >/etc/systemd/system/garage-webui.service <<'EOF'
[Unit]
Description=Garage Web UI (LAN only, published through Traefik)
After=network-online.target garage.service
Wants=network-online.target

[Service]
User=garage-webui
Group=garage-webui
EnvironmentFile=/etc/garage-webui/env
ExecStartPre=/bin/sh -c 'test -n "$$AUTH_USER_PASS"'
ExecStart=/usr/local/bin/garage-webui
NoNewPrivileges=true
ProtectSystem=full
ProtectHome=true
CapabilityBoundingSet=
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF

# Network restriction as a drop-in so it can be removed on its own if this container cannot enforce it.
install -d /etc/systemd/system/garage-webui.service.d
cat >/etc/systemd/system/garage-webui.service.d/10-ip-restrict.conf <<EOF
[Service]
IPAddressDeny=any
IPAddressAllow=localhost ${GARAGE_IP} ${EDGE_IP}
EOF

systemctl daemon-reload
systemctl enable --now garage-webui >/dev/null 2>&1 || true

base="http://${GARAGE_IP}:${PORT}"
up() { # prints the HTTP status of an unauthenticated request, or 000
  curl -sS -m 5 -o /dev/null -w '%{http_code}' "$base/api/auth/status" 2>/dev/null || true
}
msg "Waiting for the web UI to start"
code="000"
for _ in $(seq 1 15); do
  code="$(up)"
  [[ "$code" != "000" ]] && break
  sleep 2
done

if [[ "$code" == "000" ]]; then
  warn "The web UI did not start with the network restriction; retrying without it."
  rm -f /etc/systemd/system/garage-webui.service.d/10-ip-restrict.conf
  systemctl daemon-reload
  systemctl restart garage-webui || true
  for _ in $(seq 1 10); do
    code="$(up)"
    [[ "$code" != "000" ]] && break
    sleep 2
  done
  if [[ "$code" != "000" ]]; then
    warn "This container cannot enforce the IP restriction. Port ${PORT} is reachable from your whole LAN over plain HTTP."
    warn "Use the HTTPS name through Traefik only, and keep the password strong."
  fi
fi

if [[ "$code" == "000" ]]; then
  echo "--- systemctl status garage-webui ---" >&2
  systemctl status garage-webui --no-pager -n 5 2>&1 | head -12 >&2 || true
  echo "--- journalctl -u garage-webui ---" >&2
  journalctl -u garage-webui -n 30 --no-pager >&2 || true
  fail "garage-webui did not start."
fi

# ---- Checks: authentication must really be enforced, and the admin API must really work.
msg "Checking the login and the Garage admin API"
jar="$(mktemp)"
body="$(mktemp)"
trap 'rm -f "$jar" "$body"' EXIT
login() { # user password -> HTTP status; the password travels via the environment and stdin, not argv
  U="$1" P="$2" jq -n '{username: env.U, password: env.P}' |
    curl -sS -m 10 -o /dev/null -w '%{http_code}' -c "$jar" -H 'Content-Type: application/json' -d @- "$base/api/auth/login" || true
}
stop_unsafe() {
  systemctl disable --now garage-webui >/dev/null 2>&1 || true
  fail "$1 The web UI has been stopped and disabled; nothing was exposed."
}
noauth="$(curl -sS -m 10 -o /dev/null -w '%{http_code}' "$base/api/buckets" || true)"
[[ "$noauth" == "401" ]] || stop_unsafe "Unauthenticated requests were not rejected (HTTP ${noauth})."
bad="$(login "$UI_USER" "not-the-password-${RANDOM}${RANDOM}")"
[[ "$bad" == "401" ]] || stop_unsafe "A wrong password was not rejected (HTTP ${bad})."
good="$(login "$UI_USER" "$UI_PASS")"
[[ "$good" == "200" ]] || stop_unsafe "The login with the chosen password failed (HTTP ${good})."
bcode="$(curl -sS -m 15 -b "$jar" -o "$body" -w '%{http_code}' "$base/api/buckets" || true)"
if [[ "$bcode" == "200" ]]; then
  n="$(jq 'if type=="array" then length else empty end' "$body" 2>/dev/null || true)"
  msg "Login works; the UI can read Garage (${n:-?} bucket(s) listed)"
else
  warn "The UI is running and the login works, but listing buckets failed (HTTP ${bcode}): $(head -c 200 "$body")"
  warn "This UI was last updated for Garage v2.0 and may not match this Garage version. Remove it with: systemctl disable --now garage-webui"
fi
msg "Done"
