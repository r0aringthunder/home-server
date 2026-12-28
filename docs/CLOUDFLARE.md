# Cloudflare setup

Two separate things: an **API token** (for certificates) and a **Tunnel** (to publish S3).
Dashboard menu names change occasionally; the steps below describe the intent.

## 1. API token for certificates (required)

Traefik proves domain ownership to Let's Encrypt by creating a temporary TXT record (DNS-01). That needs a token that can edit DNS for your zone, and nothing else.

1. Cloudflare dashboard → **My Profile → API Tokens → Create Token → Create Custom Token**.
2. Permissions:
   * **Zone → Zone → Read**
   * **Zone → DNS → Edit**
3. Zone Resources: **Include → Specific zone →** your domain.
4. Create the token and paste it into the installer when asked. The installer checks it with Cloudflare before building anything.

Use a scoped token. Do not use the Global API Key.

The token is stored only in the edge container at `/etc/traefik/traefik.env` (root-only). To rotate it, edit that file and run `systemctl restart traefik`.

## 2. Tunnel to publish S3 (optional)

A tunnel is an **outbound** connection from the edge container to Cloudflare, so you open no ports.

1. **Zero Trust → Networks → Tunnels → Create a tunnel → Cloudflared.** Name it e.g. `home`.
2. Choose the Debian / 64-bit install option, and copy the **token**: the long string in the install command shown. You only need the token, not the command.
3. Give it to the installer, or later on the edge container: `hs-set-tunnel-token`.
4. In the tunnel's **public hostname / published application** settings, add:
   * Hostname: `s3.example.com` (your S3 host)
   * Service: **HTTP**, URL `<garage-ip>:3900` (for example `http://192.168.1.90:3900`)

   Cloudflare creates the proxied DNS record for you. Point it directly at Garage, not at Traefik.

Check that it is connected: `pct exec <edge-id> -- systemctl status cloudflared-tunnel`, and the tunnel shows **Healthy** in the dashboard.

Use **path-style** S3 addressing (`https://s3.example.com/bucket/key`). Virtual-hosted style (`bucket.s3.example.com`) would need a second-level wildcard certificate that Cloudflare's free certificates do not cover.

Example client config:

```ini
# ~/.aws/config
[profile home]
region = garage
endpoint_url = https://s3.example.com
s3 =
    addressing_style = path
```

## Limits and terms you should know about

* **Upload size.** Cloudflare documents a **100 MB** maximum request body on Free and Pro plans (200 MB Business, more on Enterprise) for traffic proxied through it. Its page does not say whether Tunnel traffic is treated differently; assume it is not. Multipart uploads (the default for the AWS CLI and SDKs, with 8 MB parts) stay far below this. A single huge `PutObject` will fail with HTTP 413.
* **Large files on the free CDN.** Cloudflare's Service-Specific Terms say non-Enterprise customers must use its paid developer products to serve video and other large files via the CDN, and that it may limit use that serves a disproportionate share of such content. The terms I read do not mention Tunnel or object storage, so I can't tell you whether a personal S3 behind a Tunnel falls under it. Read the current terms yourself before using this for heavy traffic.
* **No authentication layer in front.** S3 clients can't pass a Cloudflare Access login, so public S3 is protected by S3 request signatures only. Use strong keys, one key per client, minimal bucket permissions, and consider a WAF rate-limit rule.

### The alternative: no public S3 at all

If those limits are a problem, skip the tunnel. Reach S3 only over Tailscale ([TAILSCALE.md](TAILSCALE.md)): with Split DNS, `s3.example.com` resolves to the edge on your tailnet and you get TLS from Traefik with no Cloudflare in the path and no size limit.
