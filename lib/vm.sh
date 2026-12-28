#!/usr/bin/env bash
# VM helpers, sourced after lib/common.sh: Debian cloud image, VM creation with cloud-init, SSH provisioning.
# License: MIT
# shellcheck disable=SC2034  # variables are consumed by the callers

HS_SSH_DIR="/etc/home-server/ssh"
HS_SSH_KEY="$HS_SSH_DIR/platform_ed25519"
HS_IMG_DIR="/var/lib/home-server/images"
HS_IMG_NAME="debian-12-genericcloud-amd64.qcow2"
HS_IMG_URL="https://cloud.debian.org/images/cloud/bookworm/latest"
VM_USER="debian"
VM_SSH_OPTS=(-i "$HS_SSH_KEY" -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=8 -o LogLevel=ERROR
  -o StrictHostKeyChecking=accept-new -o "UserKnownHostsFile=$HS_SSH_DIR/known_hosts")

# Coolify's root-user rules (docs): 8+ characters with upper, lower, digit and symbol. This is stricter
# (12+) and refuses characters that are awkward in shell and .env files.
valid_coolify_password() {
  local p="$1"
  ((${#p} >= 12 && ${#p} <= 128)) || return 1
  [[ "$p" =~ [A-Z] && "$p" =~ [a-z] && "$p" =~ [0-9] && "$p" =~ [^A-Za-z0-9] ]] || return 1
  [[ "$p" != *[\"\\\'\`\$[:space:]]* ]]
}

# A dedicated key lets this host provision the VMs. It stays on this host (root-only) for later maintenance.
ensure_ssh_key() {
  install -d -m 0700 "$HS_SSH_DIR"
  [[ -f "$HS_SSH_KEY" ]] || ssh-keygen -q -t ed25519 -N "" -C "home-server-platform" -f "$HS_SSH_KEY"
}

# Downloads the Debian 12 generic cloud image once and verifies it against Debian's published SHA-512 sums.
# Sets VM_IMAGE.
ensure_vm_image() {
  install -d -m 0755 "$HS_IMG_DIR"
  VM_IMAGE="$HS_IMG_DIR/$HS_IMG_NAME"
  local sums want have=""
  sums="$(curl -fsSL -m 30 "$HS_IMG_URL/SHA512SUMS")" || die "Could not download the Debian image checksums."
  want="$(awk -v f="$HS_IMG_NAME" '$2 == f {print $1}' <<<"$sums")"
  ((${#want} == 128)) || die "Could not find the checksum for $HS_IMG_NAME."
  [[ ! -f "$VM_IMAGE" ]] || have="$(sha512sum "$VM_IMAGE" | awk '{print $1}')"
  if [[ "$have" != "$want" ]]; then
    msg_info "Downloading the Debian 12 cloud image (about 350 MB)"
    curl -fSL --progress-bar -m 1800 "$HS_IMG_URL/$HS_IMG_NAME" -o "$VM_IMAGE.part" || die "Image download failed."
    have="$(sha512sum "$VM_IMAGE.part" | awk '{print $1}')"
    [[ "$have" == "$want" ]] || { rm -f "$VM_IMAGE.part"; die "Checksum mismatch for the downloaded image; refusing to use it."; }
    mv "$VM_IMAGE.part" "$VM_IMAGE"
  fi
  msg_ok "Debian cloud image ready (checksum verified)"
}

# vm_create   uses: VM_ID VM_NAME VM_CPU VM_RAM VM_DISK VM_IP VM_TAGS VM_STORAGE VM_IMAGE
# Creates a cloud-init VM with a static address and only this host's key for the "debian" user (no password).
vm_create() {
  if pct status "$VM_ID" >/dev/null 2>&1 || qm status "$VM_ID" >/dev/null 2>&1; then
    die "ID $VM_ID is already in use."
  fi
  ssh-keygen -q -R "$VM_IP" -f "$HS_SSH_DIR/known_hosts" >/dev/null 2>&1 || true
  msg_info "Creating VM $VM_ID ($VM_NAME, $VM_IP; ${VM_CPU} CPU, ${VM_RAM} MB RAM, ${VM_DISK} GB disk)"
  qm create "$VM_ID" --name "$VM_NAME" --tags "$VM_TAGS" --ostype l26 --cores "$VM_CPU" --memory "$VM_RAM" \
    --cpu host --net0 "virtio,bridge=${LAN_BRIDGE},firewall=0" --scsihw virtio-scsi-single \
    --agent enabled=1 --onboot 1 --serial0 socket >/dev/null
  HS_VM_CREATED+=" $VM_ID"
  qm set "$VM_ID" --scsi0 "${VM_STORAGE}:0,import-from=${VM_IMAGE},discard=on" >/dev/null
  qm resize "$VM_ID" scsi0 "${VM_DISK}G" >/dev/null
  qm set "$VM_ID" --ide2 "${VM_STORAGE}:cloudinit" --boot order=scsi0 --ciuser "$VM_USER" \
    --sshkeys "${HS_SSH_KEY}.pub" --ipconfig0 "ip=${VM_IP}/${LAN_PREFIX},gw=${LAN_GW}" \
    --nameserver "1.1.1.1 9.9.9.9" >/dev/null
  qm start "$VM_ID" >/dev/null
  msg_ok "VM $VM_ID created and started"
}

vm_ssh() { # ip command...
  local ip="$1"
  shift
  # shellcheck disable=SC2029  # the command is meant to be built on this side
  LC_ALL=C.UTF-8 LANG=C.UTF-8 ssh "${VM_SSH_OPTS[@]}" "${VM_USER}@${ip}" "$@"
}

vm_wait_ssh() { # ip
  local ip="$1" _
  msg_info "Waiting for the VM to boot and accept SSH (the first boot takes a minute or two)"
  for _ in $(seq 1 60); do
    if vm_ssh "$ip" true </dev/null >/dev/null 2>&1; then
      vm_ssh "$ip" 'cloud-init status --wait >/dev/null 2>&1 || true' </dev/null || true
      msg_ok "VM is reachable over SSH"
      return 0
    fi
    sleep 5
  done
  die "VM $VM_ID did not accept SSH within 5 minutes. Look at it in the Proxmox console, or: qm terminal $VM_ID"
}

# vm_run_installer <ip> <install-script-name> <env-file>
# Copies the installer and its env file (which may hold secrets) into the VM's home with mode 600,
# runs it as root, and always removes both afterwards.
vm_run_installer() {
  local ip="$1" name="$2" envf="$3" script="$HS_WORK/$2" rc=0
  fetch_file "install/$name" "$script"
  vm_ssh "$ip" 'umask 077; cat >/home/debian/hs-install.sh' <"$script"
  vm_ssh "$ip" 'umask 077; cat >/home/debian/.hs-install.env' <"$envf"
  msg_info "Running the installer inside the VM (this can take several minutes)"
  vm_ssh "$ip" 'sudo -H env LANG=C.UTF-8 LC_ALL=C.UTF-8 bash /home/debian/hs-install.sh' </dev/null || rc=$?
  vm_ssh "$ip" 'rm -f /home/debian/hs-install.sh /home/debian/.hs-install.env' </dev/null || true
  return "$rc"
}
