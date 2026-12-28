# home-server

A guided installer that turns a Proxmox VE node into a small, secure home server:

| LXC | Runs | Job |
|---|---|---|
| **adguard** | [AdGuard Home](https://github.com/AdguardTeam/AdGuardHome) | Network-wide DNS + ad blocking, and the *split-horizon* rewrites that send your names to the edge |
| **edge** | [Traefik](https://traefik.io), [cloudflared](https://developers.cloudflare.com/cloudflare-one/connections/connect-networks/), [Tailscale](https://tailscale.com) | Trusted HTTPS for LAN names, the public Cloudflare Tunnel, and remote access to your LAN |
| **garage** | [Garage](https://garagehq.deuxfleurs.fr) | A small S3-compatible object store |
| *(optional)* platform | [Coolify](https://coolify.io) in two Debian VMs | Run your and your friends' web apps (Heroku-style). [Details](docs/PLATFORM.md) |
| *(optional)* web UI | [garage-webui](https://github.com/khairul169/garage-webui) in the garage LXC | Manage buckets and keys from a browser, LAN only. [Details](docs/GARAGE-WEBUI.md) |

Nothing uses Docker: every service is a native binary or apt package, installed from its official source with checksums verified where the project publishes them.

```
                     ┌──────────────────────────── your LAN ────────────────────────────┐
  LAN client ──DNS──▶ adguard ──(*.home.example.com → edge)                              │
  LAN client ──443──▶ edge:Traefik ──▶ router.home.example.com  → router                 │
                                  ├──▶ home.example.com         → Proxmox :8006          │
                                  └──▶ s3.example.com           → garage :3900           │
                     │                                                                    │
  Internet ──▶ Cloudflare ══ tunnel (outbound only) ══ edge:cloudflared ──▶ garage :3900  │
  Phone/laptop away ──▶ Tailscale ══ edge:subnet router ══▶ your LAN (and AdGuard DNS)    │
                     └────────────────────────────────────────────────────────────────────┘
```

* **Inside the house**, `https://router.home.example.com`, `https://home.example.com` (Proxmox) and `https://s3.example.com` all resolve through AdGuard to the edge container and get a real Let's Encrypt wildcard certificate, with no browser warnings.
* **No public DNS records point at private addresses.** The names only exist on your LAN (and on your tailnet through Split DNS). Certificates are issued with DNS-01 through Cloudflare's API, so nothing is opened to the internet for that.
* **Only S3 is public**, through an outbound-only Cloudflare Tunnel. No port forwarding.
* **Away from home**, Tailscale gives you the same names and private services. Nothing but S3 is exposed publicly.

## Install

On the Proxmox VE host shell, as root (PVE 8.x or newer):

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/r0aringthunder/home-server/main/install.sh)"
```

Pick **Everything** for a first install. It runs AdGuard, then Garage, then the edge, asking only what each needs. Or from a clone: `git clone https://github.com/r0aringthunder/home-server && cd home-server && bash install.sh`.

### What you need first

1. A domain whose DNS is managed by **Cloudflare**.
2. A **Cloudflare API token** (Zone:Read + DNS:Edit for that zone). [How](docs/CLOUDFLARE.md)
3. Optional, can be added later: a **Cloudflare Tunnel token** (for public S3) and a **Tailscale auth key**.
4. Three free static addresses on your LAN. The wizard suggests `.53`, `.80` and `.90` and refuses any address that already answers.

Secrets are entered in hidden prompts, never put on a command line, and the temporary file that carries them into a container is deleted afterwards (even if the install fails). Your API token ends up only in the edge container, in a root-only file.

## After the install: the manual steps

Some things can only be done in dashboards. Each has a short guide:

1. **Point your router's DHCP DNS at AdGuard.** [docs/ROUTER-AND-DNS.md](docs/ROUTER-AND-DNS.md)
2. **Cloudflare tunnel: publish `s3.example.com`** to `http://<garage-ip>:3900`. [docs/CLOUDFLARE.md](docs/CLOUDFLARE.md)
3. **Tailscale: approve the subnet route and set Split DNS.** [docs/TAILSCALE.md](docs/TAILSCALE.md)

## Day to day

```bash
# add or change a published service (on the edge container)
pct exec <edge-id> -- nano /etc/home-server/services.conf
pct exec <edge-id> -- home-sync          # regenerates Traefik config; reloads automatically

pct exec <edge-id> -- hs-set-tunnel-token     # set/replace the Cloudflare Tunnel token
```

`services.conf` is one line per service: `<hostname> <upstream-url> [insecure] [rewrite-host]`. See [config/services.example.conf](config/services.example.conf).

## Things to know before you rely on it

* **S3 over Cloudflare has limits.** Cloudflare caps a single proxied request body at 100 MB on Free and Pro. Normal S3 clients use multipart uploads with much smaller parts, so this usually isn't noticed, but one huge `PutObject` will fail. Cloudflare's terms also restrict serving large non-HTML files through its CDN on non-Enterprise plans; whether that applies to Tunnel traffic is not stated in the documents I read. Details and an alternative (reach S3 only over Tailscale) are in [docs/CLOUDFLARE.md](docs/CLOUDFLARE.md).
* **Public S3 is protected only by S3 signatures.** Use strong keys, grant each key only the buckets it needs, and consider a Cloudflare WAF rule.
* **Containers are unprivileged**, but the edge container gets `/dev/net/tun` for Tailscale. AdGuard uses no special privileges.
* **Proxmox's own certificate is not verified** behind Traefik (`insecure` in `services.conf`), because Proxmox uses a self-signed one on the LAN.
* Traefik's dashboard is **off**. Telemetry is off.

## Status

Written against the current docs and release assets of each project (Traefik 3.8, AdGuard Home, Garage 2.6, cloudflared, Tailscale). The pure logic (service rendering, config generation, validation) is tested and all scripts pass ShellCheck. **The full install has not yet been run end to end on a Proxmox host.** Expect to fix small things on the first real run and please [open an issue](https://github.com/r0aringthunder/home-server/issues) with the output. See [docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md).

MIT licensed.
