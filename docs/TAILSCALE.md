# Tailscale setup

The edge container is a **subnet router**: it advertises your LAN to your tailnet so your phone and laptop can reach the router, Proxmox, Garage and AdGuard while away.

## 1. Auth key (optional at install time)

Admin console → **Settings → Keys → Generate auth key.** A one-off key is enough. Paste it into the installer. Without a key, log in manually inside the edge container:

```bash
pct enter <edge-id>
tailscale up --advertise-routes=<your-lan-cidr> --accept-dns=false --hostname=home-edge
```

It prints a login URL to open in a browser.

`--accept-dns=false` keeps the container's own DNS independent of AdGuard, so the edge does not depend on the DNS container to start up.

## 2. Approve the route (manual, required)

Advertising a route does nothing until you approve it: admin console → **Machines → home-edge → Edit route settings →** enable the LAN subnet.

Also on that machine, **disable key expiry**, otherwise the route silently stops working when the node key expires (180 days by default).

Make sure your access rules allow your devices to reach that subnet.

## 3. Split DNS so your names work away from home (manual)

Admin console → **DNS → Nameservers → Add nameserver → Custom:**

* Nameserver: the AdGuard address (for example `192.168.1.53`)
* **Restrict to domain:** `home.example.com`

Add `s3.example.com` as another restricted domain if you want S3 over Tailscale instead of the public tunnel.

Then, on each device, make sure **Use Tailscale DNS settings** is enabled. AdGuard's address is private, so this only works once the subnet route in step 2 is approved.

Test from a device away from home:

```powershell
Resolve-DnsName router.home.example.com      # Windows: nslookup ignores Tailscale's DNS rules
```

```bash
dig router.home.example.com                  # Linux / macOS
```

## If the container has no `/dev/net/tun`

The installer falls back to Tailscale's userspace networking and prints a warning. Subnet routing still works in that mode, but it is slower. To use the real device, the container needs these lines in `/etc/pve/lxc/<id>.conf` (the installer adds them) and a restart:

```
lxc.cgroup2.devices.allow: c 10:200 rwm
lxc.mount.entry: /dev/net/tun dev/net/tun none bind,create=file
```
