#!/usr/bin/env bash
# Runs INSIDE the AdGuard LXC (pushed and executed by ct/adguard.sh).
# Installs AdGuard Home from the official release, completes first-run setup through its
# HTTP API, and adds the split-horizon DNS rewrites. License: MIT
set -Eeuo pipefail
export DEBIAN_FRONTEND=noninteractive
# pct exec starts with a minimal PATH that omits /usr/local/bin and /usr/local/sbin.
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
trap 'echo " ✘ install failed at line $LINENO" >&2' ERR

# shellcheck disable=SC1091
source /root/.hs-install.env
msg() { echo " → $*"; }

INSTALL_DIR=/opt/AdGuardHome
API="http://127.0.0.1"

msg "Installing prerequisites"
apt-get update -qq
apt-get install -y -qq ca-certificates curl tar jq dnsutils iproute2 >/dev/null

# Port 53 must be free (systemd-resolved's stub listener is the usual culprit).
if systemctl is-active --quiet systemd-resolved 2>/dev/null; then
  msg "Disabling systemd-resolved's DNS stub listener (frees port 53)"
  install -d /etc/systemd/resolved.conf.d
  printf '[Resolve]\nDNS=1.1.1.1 9.9.9.9\nDNSStubListener=no\n' >/etc/systemd/resolved.conf.d/adguard.conf
  systemctl restart systemd-resolved
fi
listeners="$(ss -lntu 2>/dev/null | awk '{print $5}')"
if grep -qE '(:|\])53$' <<<"$listeners"; then
  echo " ✘ Something is already listening on port 53:" >&2
  ss -lntup | grep ':53 ' >&2 || true
  exit 1
fi

case "$(uname -m)" in
  x86_64) arch=amd64 ;;
  aarch64) arch=arm64 ;;
  *) echo " ✘ unsupported architecture $(uname -m)" >&2; exit 1 ;;
esac

msg "Downloading AdGuard Home (linux_${arch})"
tmp="$(mktemp -d)"
base="https://github.com/AdguardTeam/AdGuardHome/releases/latest/download"
curl -fsSL "$base/AdGuardHome_linux_${arch}.tar.gz" -o "$tmp/agh.tar.gz"
curl -fsSL "$base/checksums.txt" -o "$tmp/checksums.txt"
want="$(grep -F "AdGuardHome_linux_${arch}.tar.gz" "$tmp/checksums.txt" | awk '{print $1}' | head -1)"
have="$(sha256sum "$tmp/agh.tar.gz" | awk '{print $1}')"
if [[ -z "$want" || "$want" != "$have" ]]; then
  echo " ✘ checksum mismatch for AdGuardHome_linux_${arch}.tar.gz (want '${want}', got '${have}')" >&2
  exit 1
fi
msg "Checksum verified"
tar -xzf "$tmp/agh.tar.gz" -C /opt
rm -rf "$tmp"

if [[ ! -f "$INSTALL_DIR/AdGuardHome.yaml" ]]; then
  msg "Installing the systemd service"
  (cd "$INSTALL_DIR" && ./AdGuardHome -s install >/dev/null)
  systemctl start AdGuardHome 2>/dev/null || true
fi

msg "Waiting for the first-run setup endpoint (port 3000)"
for _ in $(seq 1 30); do
  curl -fsS -m 3 -o /dev/null "http://127.0.0.1:3000/" 2>/dev/null && break
  sleep 2
done

# Credentials go through files / process substitution, never on the command line.
if curl -fsS -m 3 -o /dev/null "http://127.0.0.1:3000/control/install/get_addresses" 2>/dev/null; then
  msg "Applying initial configuration through the API"
  payload="$(mktemp)"; chmod 600 "$payload"
  jq -n --arg u "$AG_USER" --arg p "$AG_PASS" \
    '{dns:{ip:"0.0.0.0",port:53}, web:{ip:"0.0.0.0",port:80}, username:$u, password:$p}' >"$payload"
  curl -fsS -m 30 -X POST -H 'Content-Type: application/json' \
    --data @"$payload" "http://127.0.0.1:3000/control/install/configure"
  rm -f "$payload"
fi

auth() { printf 'user = "%s:%s"\n' "$AG_USER" "$AG_PASS"; }
api() { # method path [json]
  if [[ -n "${3:-}" ]]; then
    curl -fsS -m 30 -K <(auth) -X "$1" -H 'Content-Type: application/json' --data "$3" "$API$2"
  else
    curl -fsS -m 30 -K <(auth) -X "$1" "$API$2"
  fi
}

msg "Waiting for the web API on port 80"
for _ in $(seq 1 30); do
  api GET /control/status >/dev/null 2>&1 && break
  sleep 2
done
api GET /control/status >/dev/null || { echo " ✘ AdGuard API did not come up on port 80" >&2; exit 1; }

msg "Setting upstream resolvers"
# Word splitting is intended: the lists are space-separated.
# shellcheck disable=SC2086
ups="$(printf '%s\n' $AG_UPSTREAMS | jq -R . | jq -s .)"
# shellcheck disable=SC2086
boot="$(printf '%s\n' $AG_BOOTSTRAP | jq -R . | jq -s .)"
api POST /control/dns_config "$(jq -n --argjson u "$ups" --argjson b "$boot" '{upstream_dns:$u, bootstrap_dns:$b}')" >/dev/null

add_rewrite() { # domain answer
  if api GET /control/rewrite/list | jq -e --arg d "$1" '.[] | select(.domain==$d)' >/dev/null; then
    msg "Rewrite $1 already present"
  else
    api POST /control/rewrite/add "$(jq -n --arg d "$1" --arg a "$2" '{domain:$d, answer:$a}')" >/dev/null
    msg "Rewrite $1 -> $2"
  fi
}
add_rewrite "*.${HOME_SUB}.${DOMAIN}" "$EDGE_IP"
add_rewrite "${HOME_SUB}.${DOMAIN}" "$EDGE_IP"
add_rewrite "${S3_HOST}" "$EDGE_IP"

msg "Verifying DNS answers"
sleep 2
fail=0
got="$(dig +short +time=3 +tries=2 @127.0.0.1 "router.${HOME_SUB}.${DOMAIN}" | head -1)"
if [[ "$got" == "$EDGE_IP" ]]; then
  msg "OK  router.${HOME_SUB}.${DOMAIN} -> $got (wildcard rewrite works)"
else
  echo " ! Wildcard rewrite did not resolve (got '${got}'). Add explicit rewrites per host in the AdGuard UI." >&2
  fail=1
fi
got="$(dig +short +time=3 +tries=2 @127.0.0.1 "${HOME_SUB}.${DOMAIN}" | head -1)"
if [[ "$got" == "$EDGE_IP" ]]; then
  msg "OK  ${HOME_SUB}.${DOMAIN} -> $got"
else
  echo " ! ${HOME_SUB}.${DOMAIN} -> '${got}'" >&2
  fail=1
fi
got="$(dig +short +time=5 +tries=2 @127.0.0.1 example.com | head -1)"
if [[ -n "$got" ]]; then
  msg "OK  upstream resolution works (example.com -> $got)"
else
  echo " ! Upstream resolution failed: check the resolvers and the container's internet access." >&2
  fail=1
fi

apt-get clean
if ((fail == 0)); then msg "Done"; else msg "Done with warnings (see above)"; fi
