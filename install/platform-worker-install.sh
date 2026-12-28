#!/usr/bin/env bash
# Runs INSIDE the apps VM (copied there and run with sudo by ct/platform.sh).
# Prepares a server for Coolify to manage: Docker, and root SSH access for Coolify's key from the control VM only.
# License: MIT
set -Eeuo pipefail
export DEBIAN_FRONTEND=noninteractive
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
trap 'echo " ✘ install failed at line $LINENO" >&2' ERR

ENVF=/home/debian/.hs-install.env
# shellcheck disable=SC1090
source "$ENVF"
msg() { echo " → $*"; }
fail() { echo " ✘ $*" >&2; exit 1; }

: "${CONTROL_IP:?}" "${COOLIFY_PUBKEY:?}"
[[ "$CONTROL_IP" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || fail "Invalid control address."
[[ "$COOLIFY_PUBKEY" =~ ^ssh-ed25519\ [A-Za-z0-9+/=]+(\ [^[:space:]]+)?$ ]] || fail "Unexpected SSH public key format."

msg "Installing base packages"
apt-get update -qq
apt-get install -y -qq qemu-guest-agent curl wget git jq openssl ca-certificates unattended-upgrades >/dev/null
systemctl enable --now qemu-guest-agent >/dev/null 2>&1 || true
cat >/etc/apt/apt.conf.d/20auto-upgrades <<'EOF'
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
EOF

msg "Allowing Coolify's key to log in as root, from ${CONTROL_IP} only"
install -d -m 0755 /etc/ssh/sshd_config.d
printf 'PermitRootLogin prohibit-password\n' >/etc/ssh/sshd_config.d/10-coolify-root-key.conf
sshd -t
systemctl reload ssh
install -d -m 0700 /root/.ssh
touch /root/.ssh/authorized_keys
chmod 600 /root/.ssh/authorized_keys
blob="$(awk '{print $2}' <<<"$COOLIFY_PUBKEY")"
if ! grep -qF -- "$blob" /root/.ssh/authorized_keys; then
  printf 'from="%s" %s\n' "$CONTROL_IP" "$COOLIFY_PUBKEY" >>/root/.ssh/authorized_keys
fi

msg "Installing Docker Engine (Docker's official install script)"
curl -fsSL https://get.docker.com -o /root/get-docker.sh
if ! sh /root/get-docker.sh >/root/get-docker.out 2>&1; then
  tail -20 /root/get-docker.out >&2
  fail "Docker's install script failed."
fi
rm -f /root/get-docker.sh /root/get-docker.out
# Friends' containers must not be able to fill the disk with logs.
install -d -m 0755 /etc/docker
cat >/etc/docker/daemon.json <<'EOF'
{
  "log-driver": "json-file",
  "log-opts": { "max-size": "10m", "max-file": "3" }
}
EOF
systemctl enable docker >/dev/null 2>&1
systemctl restart docker
docker info >/dev/null 2>&1 || fail "Docker is not running."
msg "Docker $(docker version --format '{{.Server.Version}}') is running"
