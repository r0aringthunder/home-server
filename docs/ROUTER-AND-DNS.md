# Router and DNS

## How names resolve

AdGuard Home holds three DNS rewrites, all pointing at the **edge** container:

| Rewrite | Meaning |
|---|---|
| `*.home.example.com` | `router.home.example.com` and anything else you add under the zone |
| `home.example.com` | Proxmox (a wildcard does not cover the bare name) |
| `s3.example.com` | S3 over your LAN, so local traffic never leaves the house |

Everything else is forwarded upstream over DNS-over-HTTPS (Cloudflare and Quad9 by default; set `AG_UPSTREAMS` to change).

There are deliberately **no public DNS records** for the internal names.

## Point your network at AdGuard (manual, required)

In your router's DHCP settings, set the **DNS server** handed to clients to the AdGuard address (for example `192.168.1.53`).

* Give clients **only** AdGuard. If you also list a public resolver as a "secondary", many devices use it some of the time and your internal names will randomly fail.
* Keep the router itself able to reach the internet without AdGuard, so a problem with the DNS container can't lock you out. Many people leave one device with a fixed public DNS server for emergencies.
* Some devices ignore DHCP DNS (browsers with DNS-over-HTTPS, Android "Private DNS"). Turn those off for the home network, or the internal names won't resolve there.
* Renew the lease (or reconnect) on a client and test: `nslookup router.home.example.com` should return the edge address.

## Checking AdGuard

`http://<adguard-ip>/` with the admin user you chose. Under **Filters → DNS rewrites** you should see the three entries. If the wildcard entry isn't working in your AdGuard version, add one explicit rewrite per hostname instead.
