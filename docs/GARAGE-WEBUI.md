# Garage web UI (optional)

Garage has no dashboard of its own. This optional step installs [garage-webui](https://github.com/khairul169/garage-webui), a community web UI, so you can manage buckets and keys and browse objects from a browser.

```bash
bash install.sh webui        # needs Garage installed; the edge container is needed to publish it
```

It asks for a username and a password (12 to 72 characters) and publishes the UI at `https://garage.<home-sub>.<domain>` (for example `https://garage.home.example.com`).

## What it is, and is not, exposed to

* **LAN and Tailscale only.** The name has no public DNS record you control and is not on the Cloudflare Tunnel. The tunnel carries only the S3 hostname, straight to Garage's S3 port, so the UI is never reachable from the internet.
* **HTTPS only in practice.** The UI itself speaks plain HTTP, so it listens on the Garage container's LAN address and a systemd rule lets only the edge container (Traefik) connect. You use it through the HTTPS name. The installer tells you if this container cannot enforce that rule.
* **A login is mandatory.** The service refuses to start without one, and the installer checks that unauthenticated requests and wrong passwords are rejected before it finishes. If that check fails, it stops and disables the UI.

## Know this before you use it

* **Anyone who can log in has full control of Garage.** The UI uses Garage's admin token for everything. Use a strong, unique password and keep the name off any public tunnel.
* **The UI project is archived.** It has been read-only since September 2025 (last release 1.1.0), so it receives no fixes. It is pinned to that release and its checksum is verified.
* **Garage compatibility is checked, not assumed.** The UI was last updated for Garage 2.0. After installing, the script asks Garage for the bucket list through the UI and warns if that fails.
* There is no brute-force protection on the login. Do not expose it to the internet.

## Remove it

```bash
pct exec <garage-id> -- systemctl disable --now garage-webui
```

Then delete the `garage.<...>` line from `/etc/home-server/services.conf` on the edge container and run `home-sync`.

## Alternative: the command line

```bash
pct exec <garage-id> -- /usr/local/bin/garage -c /etc/garage/garage.toml bucket list
pct exec <garage-id> -- /usr/local/bin/garage -c /etc/garage/garage.toml key list
```
