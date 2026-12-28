# Troubleshooting

Where to look first:

```bash
pct exec <edge-id>    -- journalctl -u traefik -n 80 --no-pager
pct exec <edge-id>    -- journalctl -u cloudflared-tunnel -n 50 --no-pager
pct exec <edge-id>    -- tailscale status
pct exec <adguard-id> -- journalctl -u AdGuardHome -n 50 --no-pager
pct exec <garage-id>  -- journalctl -u garage -n 50 --no-pager
```

**An install step failed.** The container is left in place so you can inspect it. Remove it with `pct stop <id>; pct destroy <id> --purge` and run the installer again; it keeps your answers in `/etc/home-server/home.env` (no secrets) and will not ask for them again. To change an answer, edit that file.

**Browser says the certificate is invalid / `TRAEFIK DEFAULT CERT`.** Certificate issuance hasn't finished or failed. Check the Traefik journal. Usual causes: the Cloudflare token lacks *Zone:Read* or *DNS:Edit*, or is scoped to the wrong zone; the domain's DNS isn't on Cloudflare. If you set `ACME_STAGING=1`, staging certificates are intentionally untrusted. Let's Encrypt rate-limits repeated failures, so fix the cause before restarting repeatedly.

**Certificates work but a route shows `Bad Gateway` (502).** Traefik can't reach the upstream. From the edge container: `curl -kv <upstream-url>`. For HTTPS devices with self-signed certificates the line in `services.conf` needs `insecure`.

**The router says "invalid host header" / won't load.** Some routers refuse requests whose Host header isn't their own address. Add `rewrite-host` to that line in `services.conf` and run `home-sync`.

**Proxmox console (noVNC / xterm.js) doesn't connect through `home.example.com`.** Traefik normally forwards WebSockets without configuration, but this has not been verified against Proxmox. Open the browser console for the failing request and open an issue with what it shows.

**Internal names don't resolve.** Run `nslookup router.home.example.com <adguard-ip>`. If that works but your device fails, the device isn't using AdGuard (see [ROUTER-AND-DNS.md](ROUTER-AND-DNS.md)). If AdGuard doesn't answer with the edge address, the wildcard rewrite isn't being applied: add one explicit rewrite per host in the AdGuard UI.

**Port 53 already in use during the AdGuard install.** The installer disables systemd-resolved's stub listener automatically. If something else listens on 53, it stops and shows what.

**Tunnel shows "Down" in Cloudflare.** The container needs outbound access on port 7844 (TCP/UDP) to Cloudflare. Check `journalctl -u cloudflared-tunnel`. Re-enter the token with `hs-set-tunnel-token`.

**`tailscale up` fails / no `/dev/net/tun`.** See [TAILSCALE.md](TAILSCALE.md). The Proxmox host needs the `tun` module (`modprobe tun`).

**Garage: lost the access key.** The secret is only shown once. Create a new key inside the Garage container: `garage -c /etc/garage/garage.toml key create <name>` and grant it a bucket with `garage ... bucket allow --read --write --owner <bucket> --key <name>`.

**Garage data lives on the container's disk.** Grow it with `pct resize <id> rootfs +50G`. Back up the container (or at least `/var/lib/garage`) with Proxmox's backup tools; there is no replication on a single node.
