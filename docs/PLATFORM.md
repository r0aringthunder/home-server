# Platform: run your own and your friends' apps with Coolify (optional)

[Coolify](https://coolify.io) is a self-hosted platform for running web projects: push a Git repo or a Docker image, and it builds it, runs it, gives it a name and HTTPS, and lets other people deploy with limited access.

```bash
bash install.sh platform
```

This creates **two** Debian 12 virtual machines:

| VM | Default address | Runs |
|---|---|---|
| `coolify` (control) | `.91` | Coolify itself: dashboard, database, proxy. Only you log into this. |
| `coolify-apps` | `.92` | The containers you and your friends deploy. Coolify manages it over SSH. |

Why two? Coolify's own documentation says that only an instance administrator can place apps on the machine that runs Coolify. Friends can't be administrators (that would give them root on the control VM), so their apps run on a separate server. It also keeps their code off the machine that holds Coolify's keys.

It needs a Proxmox host with roughly 10 GB of free RAM and 110 GB of disk for the defaults (control: 2 CPU, 3 GB, 30 GB; apps: 4 CPU, 6 GB, 80 GB). The installer asks for the sizes and warns if the host looks too small.

## What the installer does

* Downloads the official Debian 12 cloud image and verifies it against Debian's published SHA-512 sums.
* Creates both VMs with static addresses. Only a key on this Proxmox host can log in (no passwords).
* Installs Coolify using Coolify's own installer, **with the admin account created up front**. Coolify's docs warn that whoever reaches the registration page first becomes administrator with root access, so it is never left open.
* Installs Docker on the apps VM, limits container log size, and lets **only Coolify's key, only from the control VM's address,** log into it as root.
* Turns on automatic security updates on both VMs.

## Names: `infra.home.<domain>` for you, `infra.<domain>` for friends

* **Admin (LAN only): `https://infra.home.<domain>`.** The installer adds this route to the edge container. It uses the same wildcard certificate and AdGuard rewrite as your other `*.home` names, so nothing else is needed. It is not reachable from the internet.
* **Friends (public): `https://infra.<domain>`.** This is a manual Cloudflare step. In your existing tunnel (Zero Trust → Networks → Tunnels → the edge tunnel → Published application routes) add hostname `infra.<domain>` with service `http://<control-ip>:8000`. Cloudflare creates the DNS record.

Friends log into the **same Coolify** as you, so the public name exposes the login page of a root-level admin tool. Do both of these before telling anyone the address:

1. **Put Cloudflare Access in front of it** (Zero Trust → Access → Applications → self-hosted, hostname `infra.<domain>`, policy: allow only your friends' email addresses, one-time PIN). Strangers then never see Coolify's login page. This is free for up to 50 users.
2. **Turn on two-factor authentication** for your admin account in Coolify (Profile) and ask friends to do the same.

Leave Coolify's own "Instance's Domain" setting empty. Setting it makes Coolify configure its own proxy for that name, which isn't needed here (the edge and Cloudflare already do that). Untested: whether Coolify's live updates and web terminal (ports 6001 and 6002, websockets) work through these names. Core pages should; report anything that doesn't.

If you installed before this section existed, add the LAN route by hand on the Proxmox host:

```bash
pct exec <edge-id> -- bash -c 'echo "infra.home.<domain> http://<control-ip>:8000" >> /etc/home-server/services.conf; home-sync'
```

## 1. After the install: add the apps VM as a server

Open `http://<control-ip>:8000` and sign in with the admin email and password you chose. Then, following [Coolify's "Add Server" guide](https://coolify.io/docs/core/infrastructure/servers/add-server):

1. **Servers → Add**, enter the apps VM's address, user `root`, port `22`.
2. For the private key, try the existing one that Coolify uses for its own server (it is already authorized on the apps VM by the installer). If your Coolify version doesn't list it, use the alternative below.
3. Validate the server. Docker is already installed.

**Alternative: use a key you generate in Coolify.** In **Keys & Tokens → Private Keys** generate an ED25519 key and copy its public key, then authorize it on the apps VM from the Proxmox host:

```bash
echo 'ssh-ed25519 AAAA... paste the public key here' | ssh -i /etc/home-server/ssh/platform_ed25519 debian@<apps-ip> 'sudo tee -a /root/.ssh/authorized_keys >/dev/null'
```

## 2. Give friends access

In Coolify: **Team → Members → Invite.** If email isn't configured, you can copy an invitation link instead.

What the docs say (read them before relying on this; I have not tested the exact flow):

* A **Member** can't open terminals or file browsers, add servers, or touch keys, whatever access you give them.
* The **Developer** preset gives **Write** and **Deploy** in one project. A Member can only place a new app on a server where a resource of theirs already runs, or if they have Write on the whole team (which would let them edit everyone's projects). So the safe pattern is: create a project per friend, deploy the first app for them on the apps VM, then give them Developer access to that project.
* Friends can't use the control VM (`localhost`) at all.

Don't make a friend an Admin or Owner unless you trust them with the whole platform.

## 3. Publish apps on the internet (manual, in Cloudflare)

This follows [Coolify's "All resources" Cloudflare Tunnel guide](https://coolify.io/docs/integrations/networking/cloudflare/tunnels/all-resource). Use a **new, separate tunnel** so the S3 tunnel from the edge container is untouched.

1. Cloudflare Zero Trust → Networks → Tunnels → create a tunnel; copy its token.
2. In Coolify, add the **Cloudflared** service to a project and set its token.
3. In the tunnel's routes, add a published application route: hostname `*` on your domain, service `http://localhost:80`.
4. In each app's Coolify settings, set the domain to `https://name.yourdomain.com` and **turn off "Redirect HTTP to HTTPS"** (Cloudflare provides the HTTPS; leaving it on causes a redirect loop).

Things to know:

* **Name depth.** Cloudflare's free certificate covers `name.example.com` but not `name.apps.example.com`. Use first-level names, or a separate domain for friends' projects (cleaner, and a wildcard route can't catch anything else).
* **A `*` route sends every name without its own DNS record to the platform.** Explicit records (like `s3` or `home`) still win. A separate domain avoids the question.
* **It is your tunnel and your domain.** Friends' sites are served under your account and your name. Cloudflare's terms apply to you, so only invite people you trust.
* Cloudflare Tunnels bypass any firewall rules on the VM.

## Keep it contained

Friends' code runs in containers, which share the VM's kernel. The VMs sit on your normal LAN, so a compromised app could try to reach your router, Proxmox and other devices. Real isolation needs a network change this installer does not make:

* Put the apps VM on its own VLAN, or use Proxmox's firewall, and allow it to reach only the internet and the control VM.
* Don't give friends the admin SSH key or access to the Proxmox host.
* Set CPU and memory limits on apps in Coolify.
* Docker publishes ports around host firewalls such as `ufw`, so don't rely on those.

## Use Garage for backups (untested)

Coolify can back up to any S3 storage. Garage should work (endpoint `http://<garage-ip>:3900`, region `garage`, path-style). I haven't tested this combination.

## Maintenance

* Coolify updates itself from its dashboard; the installer sets nothing beyond Coolify's defaults.
* Back up `/data/coolify/source/.env` on the control VM somewhere safe (a password manager). Coolify's installer says to; it holds the keys to Coolify's database.
* SSH into the VMs: `ssh -i /etc/home-server/ssh/platform_ed25519 debian@<ip>` (from the Proxmox host).
* Remove everything: `qm stop <id>; qm destroy <id> --purge` for each VM.
