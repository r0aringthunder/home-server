#!/usr/bin/env bash
# Runs INSIDE the Coolify control VM (copied there and run with sudo by ct/platform.sh).
# Installs Coolify with the admin account created up front, so the registration page is never open.
# License: MIT
set -Eeuo pipefail
export DEBIAN_FRONTEND=noninteractive
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
trap 'echo " ✘ install failed at line $LINENO" >&2' ERR

ENVF=/home/debian/.hs-install.env
# shellcheck disable=SC1090
source "$ENVF"
msg() { echo " → $*"; }
warn() { echo " ! $*" >&2; }
fail() { echo " ✘ $*" >&2; exit 1; }

: "${COOLIFY_ADMIN_NAME:?}" "${COOLIFY_ADMIN_EMAIL:?}" "${COOLIFY_ADMIN_PASS:?}"

msg "Installing base packages"
apt-get update -qq
apt-get install -y -qq qemu-guest-agent curl wget git jq openssl ca-certificates unattended-upgrades >/dev/null
systemctl enable --now qemu-guest-agent >/dev/null 2>&1 || true
cat >/etc/apt/apt.conf.d/20auto-upgrades <<'EOF'
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
EOF

# Coolify manages this machine over SSH as root, using a key it generates; the key must be allowed to log in.
install -d -m 0755 /etc/ssh/sshd_config.d
printf 'PermitRootLogin prohibit-password\n' >/etc/ssh/sshd_config.d/10-coolify-root-key.conf
sshd -t
systemctl reload ssh

msg "Downloading the Coolify installer"
curl -fsSL https://cdn.coollabs.io/coolify/install.sh -o /root/coolify-install.sh
msg "Installer SHA-256: $(sha256sum /root/coolify-install.sh | awk '{print $1}') (it changes with each Coolify release)"

msg "Installing Docker and Coolify (this downloads several images; expect 5 to 10 minutes)"
log=/root/coolify-install.out
# The installer names Coolify's SSH key after $USER, and Coolify expects the key of root. A sudo session may
# keep the login user's name, so set the root identity explicitly.
export USER=root LOGNAME=root HOME=/root
set +e
ROOT_USERNAME="$COOLIFY_ADMIN_NAME" ROOT_USER_EMAIL="$COOLIFY_ADMIN_EMAIL" ROOT_USER_PASSWORD="$COOLIFY_ADMIN_PASS" \
  bash /root/coolify-install.sh 2>&1 | tee "$log"
rc="${PIPESTATUS[0]}"
set -e
[[ "$rc" -eq 0 ]] || fail "The Coolify installer failed (exit ${rc}). Its output is in ${log}."

# The admin account must exist, otherwise the first visitor to the registration page becomes admin.
if grep -q "predefined root user was not created" "$log"; then
  fail "Coolify did not create the admin account (see the reasons above). Registration may be OPEN: re-run the installer with a valid password before anyone visits the dashboard."
fi
if ! grep -qhE "Root user created successfully|Root user already exists" "$log" /data/coolify/source/installation-*.log 2>/dev/null; then
  warn "Could not confirm that the admin account was created. Open the dashboard NOW and check that it shows a login page, not a registration form."
fi

msg "Checking the dashboard"
code="000"
for _ in $(seq 1 30); do
  code="$(curl -sS -m 5 -o /dev/null -w '%{http_code}' http://127.0.0.1:8000/login 2>/dev/null || true)"
  [[ "$code" == "200" ]] && break
  sleep 2
done
[[ "$code" == "200" ]] || fail "The Coolify dashboard did not answer on port 8000 (HTTP ${code}). Try: docker logs coolify"
# Coolify imports the key it uses for its own (localhost) server into its database and keeps it as a file
# named ssh_key@<id>. Right after the install it is the only one. Its public half must be authorized for root
# here (the installer does that), and it is what the apps VM has to trust.
mapfile -t keys < <(find /data/coolify/ssh/keys -maxdepth 1 -type f -name 'ssh_key@*' ! -name '*.lock' ! -name '*.pub' | sort)
if ((${#keys[@]} != 1)); then
  echo "--- /data/coolify/ssh/keys ---" >&2
  ls -la /data/coolify/ssh/keys >&2 || true
  fail "Expected exactly one Coolify SSH key, found ${#keys[@]}."
fi
key="${keys[0]}"
pub="$(ssh-keygen -y -f "$key" | awk '{print $1" "$2}')"
blob="$(awk '{print $2}' <<<"$pub")"
[[ -n "$blob" ]] || fail "Could not read the public key for ${key}."
grep -qF -- "$blob" /root/.ssh/authorized_keys ||
  fail "Coolify's key is not authorized for root on this VM, so Coolify could not manage it over SSH."
( umask 077
  printf '%s\n' "$key" >/root/.hs-localhost-key-path
  printf '%s\n' "$pub" >/root/.hs-localhost-key.pub )
msg "Coolify is running"
