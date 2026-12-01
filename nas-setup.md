# NAS Setup and Hardening (svc-master, UGREEN UGOS Pro)

This guide covers turning a UGREEN NAS running UGOS Pro (`svc-master`) into the main Docker host, with **no exposure to the internet**: access only from the home LAN and through Tailscale. It sets up Traefik with a wildcard certificate, Tailscale as the only subnet router, the UGOS firewall, SSH with keys only, and the UGOS account settings.

Config files referenced here live in [`svc-master/`](svc-master/).

## Example values used in this guide

| Placeholder | Meaning | Example |
|---|---|---|
| `<NAS_IP>` | NAS LAN IP (DHCP reservation in the router) | `192.168.4.23` |
| `<SVC01_IP>`, `<SVC02_IP>` | Other home servers | `192.168.4.21`, `192.168.4.20` |
| `<LAN_CIDR>` | Home network (check the NAS subnet mask in Control Panel > About) | `192.168.4.0/22` |
| `<YOUR_DOMAIN>` | Domain managed in Cloudflare | `example.com` |
| `<TAILNET>` | Tailnet DNS name | `tailXXXX` (`*.tailXXXX.ts.net`) |
| `<NAS_ADMIN_USER>` | UGOS admin user | `admin-user` |
| `<ROUTER_IP>` | Home router | `192.168.4.1` |

## Prerequisites

- UGOS Pro 1.21.1 or later, Docker installed from the App Center
- SSH enabled (Control Panel > Terminal) and your public key in `~/.ssh/authorized_keys` of the admin user (see [Server Setup > SSH Configuration](server-setup.md#ssh-configuration))
- A Tailscale account with 2FA, and a Cloudflare account managing `<YOUR_DOMAIN>`
- A UGOS configuration backup: Control Panel > Update & Restore > Configuration backup & restore > Local backup

## Final layout

| What | URL | Who can reach it |
|---|---|---|
| Jellyfin (via Traefik) | `https://jellyfin.local.<YOUR_DOMAIN>` | LAN + Tailscale |
| UGOS portal | `https://ugos.<TAILNET>.ts.net` (backup: `https://<NAS_IP>:9443`) | Tailscale (backup: LAN) |
| Traefik dashboard | `https://traefik.<TAILNET>.ts.net` (basic auth) | Tailscale only |
| SSH | `ssh <NAS_ADMIN_USER>@<NAS_IP>` | LAN + Tailscale, key only |

## 1. Free ports 80/443 for Traefik

UGOS uses 80/443 only to redirect to its portal (`9999` HTTP / `9443` HTTPS). The portal keeps working on those ports.

1. Bookmark `https://<NAS_IP>:9443` and confirm it opens.
2. Control Panel > Device Connection > **Portal settings**: uncheck **Redirect port 80 to HTTP port** and **Redirect port 443 to HTTPS port**. Apply.
3. Verify from another machine: `curl -I http://<NAS_IP>` must fail to connect, and `https://<NAS_IP>:9443` must still open.

UGOS Pro has no built-in configurable reverse proxy, hence Traefik in Docker.

## 2. Create a restricted Cloudflare token

Cloudflare > API Tokens > Create Token > template **Edit zone DNS**:

- Permissions: `Zone > DNS > Edit` and `Zone > Zone > Read`
- Zone Resources: `Include > Specific zone > <YOUR_DOMAIN>` (not "All zones")
- Client IP filtering: empty (a changing home IP would break renewals)
- TTL: no expiry (automatic renewals must not break on their own)

Do not paste the token anywhere. On the NAS:

```bash
mkdir -p /volume1/docker/traefik/{dynamic,letsencrypt,tailscale} && chmod 700 /volume1/docker/traefik/letsencrypt
# copy svc-master/scripts/*.sh to the NAS first
./save-cloudflare-token.sh            # writes /volume1/docker/traefik/.env (mode 600)
```

Verify it only sees one zone:

```bash
cd /volume1/docker/traefik && set -a && . ./.env && set +a
curl -s -H "Authorization: Bearer $CF_DNS_API_TOKEN" https://api.cloudflare.com/client/v4/zones | python3 -c "import json,sys;print([z['name'] for z in json.load(sys.stdin)['result']])"
```

## 3. Deploy Traefik

1. Copy [`svc-master/traefik.yml`](svc-master/traefik.yml) to `/volume1/docker/traefik/docker-compose.yml`, [`svc-master/traefik-dynamic/`](svc-master/traefik-dynamic/) to `dynamic/`, and [`svc-master/traefik-tailscale-serve.json`](svc-master/traefik-tailscale-serve.json) to `tailscale/serve.json`. Replace `<YOUR_DOMAIN>`.
   - UGOS' SFTP does not accept `scp` to `/volume1`; copy with `ssh nas 'cat > /volume1/docker/traefik/FILE' < FILE`.
2. Create the dashboard user (UGOS has no `htpasswd`): `./create-dashboard-user.sh`
3. Start only Traefik first: `docker compose up -d traefik` (the `ts` sidecar is added in step 8).
4. Watch the certificate: `docker logs -f traefik` until `Server responded with a certificate. domains=*.local.<YOUR_DOMAIN>`.
   - When testing a change to certificates, add `--certificatesresolvers.cloudflare.acme.caserver=https://acme-staging-v02.api.letsencrypt.org/directory` temporarily to avoid Let's Encrypt rate limits, then remove it and move `letsencrypt/acme.json` aside.

Adding a route later is just a new file in `dynamic/`: Traefik picks it up in 2-3 seconds, no restart. A broken YAML is logged and the previous config stays active.

## 4. Put Jellyfin behind Traefik

Use [`svc-master/jellyfin.yml`](svc-master/jellyfin.yml): Jellyfin joins the external `proxy` network so Traefik reaches it as `http://jellyfin:8096`. Port `8096` stays published as a LAN fallback.

```bash
cd /volume1/docker/jellyfin && docker compose up -d     # brief restart
curl -s --resolve jellyfin.local.<YOUR_DOMAIN>:443:<NAS_IP> https://jellyfin.local.<YOUR_DOMAIN>/health   # Healthy
```

**Hardware transcoding (Intel QuickSync):** Jellyfin > Dashboard > Playback > Transcoding:

- Hardware acceleration: **Intel QuickSync (QSV)**
- Hardware decoding: all codecs; **Prefer OS native DXVA or VA-API decoders**
- **Enable hardware encoding** + both **Intel Low-Power** encoders (disable them if playback fails: they need the i915 HuC firmware)
- **Enable Tone mapping**; optionally **Throttle transcodes** and **Delete segments**

Check: `docker exec jellyfin /usr/lib/jellyfin-ffmpeg/vainfo --display drm --device /dev/dri/renderD128` and, while playing, the newest `FFmpeg.Transcode-*.log` must show `h264_qsv`. Image-based subtitles (PGS) force a full transcode; with QSV they are burned in by `overlay_qsv`.

## 5. DNS record in Cloudflare

Keep the `*.local` wildcard pointing at the old server during the migration and add a **specific** record per migrated service (a specific record wins over the wildcard):

- Type `A`, name `jellyfin.local`, content `<NAS_IP>`, **proxy off** (grey cloud)

Back up the record list first (`GET /zones/<ZONE_ID>/dns_records`). When everything lives on the NAS, point the wildcard at `<NAS_IP>` and delete the specific records. Then remove the route from the old Traefik.

## 6. Tailscale on the NAS (single subnet router)

There is no official Tailscale app for UGOS Pro; it runs in Docker ([`svc-master/tailscale.yml`](svc-master/tailscale.yml)).

1. Tailscale admin > Keys > Generate auth key: not reusable, 1 day, not ephemeral, no tags.
2. On the NAS: `./save-tailscale-authkey.sh /volume1/docker/tailscale/.env`, then `docker compose up -d` in `/volume1/docker/tailscale`.
3. Admin console > Machines > `svc-master`: **Edit route settings** (approve the `/32` routes) and **Disable key expiry**.
4. Empty the used key: `printf 'TS_AUTHKEY=\n' > .env`.
5. Test from a phone on mobile data, then remove the old router's routes **on the old router**: `sudo tailscale set --advertise-routes=`. The router (`<ROUTER_IP>`) and other home devices must no longer load remotely.

Notes:

- Advertise only the servers as `/32`, not the whole LAN: a stolen device with an open session cannot reach the router or cameras.
- IPv4 forwarding is already on (Docker enables it): `cat /proc/sys/net/ipv4/ip_forward` returns `1`.
- `TS_ACCEPT_DNS=false` and the default `accept-routes=false` keep the NAS from changing its own DNS or routing through other subnet routers.
- Do not use Tailscale SSH (it would give root bypassing UGOS); use normal SSH over the tailnet.

## 7. Tailscale access policy

Tagged devices are not `autogroup:member`, so each tag needs its own grant. Relevant parts of the policy:

```jsonc
"tagOwners": { "tag:traefik": [], "tag:ugos": [] /* plus the existing tags */ },
"grants": [
  {"src": ["autogroup:member"], "dst": ["autogroup:member"], "ip": ["*"]},
  // Only the home servers through the subnet router, not the whole LAN
  {"src": ["autogroup:member"], "dst": ["<SVC02_IP>/32", "<SVC01_IP>/32", "<NAS_IP>/32"], "ip": ["*"]},
  {"src": ["autogroup:member"], "dst": ["tag:traefik"], "ip": ["tcp:443"]},
  {"src": ["autogroup:member"], "dst": ["tag:ugos"], "ip": ["tcp:443"]},
],
"tests": [
  {"src": "laptop", "accept": ["tag:traefik:443", "tag:ugos:443", "<NAS_IP>:443"], "deny": ["tag:traefik:22", "tag:ugos:22", "<ROUTER_IP>:443"]},
]
```

The policy editor runs the tests on save and refuses the change if any fails. A test that names a machine removed from the tailnet (its `100.x` address) fails with `want: Accept, got: Drop`: point its `hosts` entry at the LAN address that the subnet router serves instead.

## 8. Tailscale Serve: UGOS portal and Traefik dashboard

**UGOS portal** with its own device name in the tailnet: [`svc-master/ugos-portal.yml`](svc-master/ugos-portal.yml), a userspace sidecar (`tag:ugos`) that proxies to the portal on the host through `host.docker.internal:9999` (firewall rule 3 allows the Docker networks).

Do **not** serve the portal from the NAS node itself (`docker exec tailscale tailscale serve --https=443 ...`): the host-network `tailscale` container then binds `<NAS_TAILSCALE_IP>:443`, and at boot it may win the race for 443 against Traefik, which fails with `address already in use` and is not retried.

1. Add `tag:ugos` to the policy (step 7).
2. `mkdir -p /volume1/docker/ugos-portal/tailscale`, copy `ugos-portal.yml` to `docker-compose.yml` and [`svc-master/ugos-portal-tailscale-serve.json`](svc-master/ugos-portal-tailscale-serve.json) to `tailscale/serve.json`.
3. Generate an auth key with **Tags: tag:ugos** (not reusable, 1 day), `./save-tailscale-authkey.sh /volume1/docker/ugos-portal/ts.env`, `docker compose up -d`, then empty `ts.env`.
4. Open `https://ugos.<TAILNET>.ts.net`.

**Traefik dashboard** with its own device name in the tailnet: the `ts` sidecar in `traefik.yml` (userspace mode, `tag:traefik`, proxies to `http://traefik:8080`).

1. Add `tag:traefik` to the policy (step 7).
2. Generate an auth key with **Tags: tag:traefik** (not reusable, 1 day).
3. `./save-tailscale-authkey.sh /volume1/docker/traefik/ts.env`, `docker compose up -d`, then empty `ts.env`.
4. Open `https://traefik.<TAILNET>.ts.net/dashboard/` and log in with the dashboard user.

## 9. UGOS account and services

- **2FA**: user menu > Personal settings > Account security > Two-factor authentication. Store the recovery codes in your password manager and test a logout/login.
- **Auto block**: Control Panel > Security > Security: block IP after **5** failed attempts in **5** min. Block management > Settings: **Automatic unblocking after 1 day**, no whitelist (key-based SSH does not count as failed attempts). Leave **DoS protection** off (not internet-facing; it can cut streaming).
- **Remote access**: Control Panel > Device Connection > Remote access: **UGREENlink** and **DDNS** off. Do not create a UGREEN account.
- **Updates**: Control Panel > Update & Restore > More settings: download important updates automatically, install manually.
- **File services**: Control Panel > File Service: SMB, FTP/FTPS, NFS, rsync service, WebDAV, wsdd2, Bonjour and UPnP discovery **off**. Use `rsync` over SSH instead (encrypted, key-based). If SMB is enabled later, set the minimum version to SMB3.
- **Notifications**: Logs > Notification > enable the automatic policy for levels **Serious** and **Warning**. UGOS only notifies in its own bell icon without a UGREEN account.
- **Router**: no port forwarding to the NAS and no IPv6 inbound rules. UPnP on the router can stay on for game consoles: nothing on the NAS uses it to open itself (Tailscale only maps its own encrypted UDP port).

## 10. UGOS firewall

Control Panel > Security > Firewall > New profile (`home-tailscale`). Rules are evaluated top to bottom:

| # | Action | Port | Source | Why |
|---|---|---|---|---|
| 1 | Allow | All | `<LAN_CIDR>` (subnet + prefix length) | Home network |
| 2 | Allow | All | `100.64.0.0/10` | Tailscale |
| 3 | Allow | All | `172.16.0.0/12` | Docker networks (Traefik <-> containers) |
| 4 | Allow | UDP `41641` | All | Tailscale direct connections (fixed with `--port=41641`) |

1. Check **Enable** on every rule, keep **Allow access** as the default, Confirm, and turn the firewall on.
2. Verify everything still works, then edit the profile and switch the default to **Deny access**.
3. Verify again from the LAN, from Tailscale on mobile data, and that unlisted sources are blocked (e.g. `bash -c "echo > /dev/tcp/<NAS_IPV6_ULA>/22"` from another LAN host must fail).

Use only the UGOS firewall: there is no `ufw`, and manual `iptables`/`nft` rules are overwritten by UGOS. Lockout rescue: the reset button (5 s) restores admin access and disables container autostart.

## 11. SSH with keys only

Use two terminals: **A** stays logged in as a lifeline, **B** is for testing.

1. **A**: `sudo cat /etc/ssh/sshd_config.d/middle_crypt.conf` (UGOS only sets ciphers/KEX there).
2. **A**: install [`svc-master/sshd-A0-key-only.conf`](svc-master/sshd-A0-key-only.conf) as `/etc/ssh/sshd_config.d/A0-key-only.conf` (replace `<NAS_ADMIN_USER>`) with `sudo tee`.
3. **A**: `sudo sshd -t && echo OK` and `sudo sshd -T | grep -Ei '^(passwordauth|kbdinteractive|permitroot|allowusers|kexalgorithms)'`.
4. **A**: `sudo systemctl restart ssh` (the open session survives).
5. **B**: `ssh nas hostname` must work without a password; `ssh -o PubkeyAuthentication=no -o PreferredAuthentications=password nas` must fail with `Permission denied (publickey)`.

Undo (from **A**): `sudo rm /etc/ssh/sshd_config.d/A0-key-only.conf && sudo systemctl restart ssh`. The web portal keeps working with the password if SSH is lost.

## 12. Reboot test

`sudo reboot`, then confirm everything came back on its own:

```bash
ssh nas 'ls /etc/ssh/sshd_config.d/; docker ps --format "{{.Names}} {{.Status}}"; ss -tln | grep -E ":(80|443) "'
ssh -o PubkeyAuthentication=no -o PreferredAuthentications=password nas    # still refused
curl -s https://jellyfin.local.<YOUR_DOMAIN>/health                       # Healthy
```

Expected: the `A0` drop-in survives (UGOS regenerates its own `*_crypt.conf` but not ours), the firewall stays on Deny, 80/443 stay with Traefik, and all containers restart.

## Troubleshooting

**Let's Encrypt DNS-01 times out for specific hostnames** (`authoritative nameservers ... did not return the expected TXT record`): Cloudflare stored the `_acme-challenge.<host>.local` TXT record (visible in the API) but never served it for some names, even when created manually, while other names worked instantly. Requesting a wildcard (`*.local.<YOUR_DOMAIN>`, challenge at `_acme-challenge.local`) worked, covers every future service, and keeps service names out of Certificate Transparency logs. Configure it with `tls.domains[].main` on each router (see `traefik-dynamic/jellyfin.yml`).

**Traefik ignores edits to `dynamic.yml`**: a single-file bind mount loses changes when the editor replaces the file. Mount the directory (`providers.file.directory`).

**Jellyfin uses a lot of CPU**: hardware acceleration is `none` after migrating the config from a server without a GPU. Enable QSV (step 4).

**SSH warning about post-quantum key exchange**: UGOS' `*_crypt.conf` omits `sntrup761x25519`; the `KexAlgorithms` line in the `A0` drop-in fixes it.

**A container does not start after a reboot (`failed to bind host port <NAS_IP>:PORT: cannot assign requested address`)**: Docker starts before the network has its address, and a port bound to a specific IP fails and is not retried. Publish on `0.0.0.0` (or no address) and rely on the UGOS firewall (step 10), as `jellyfin.yml` does.

**Traefik exits at boot with `failed to bind host port 0.0.0.0:443/tcp: address already in use`**: something else on the host holds 443, usually a `tailscale serve --https=443` on the host-network `tailscale` container. Move that service to its own sidecar (step 8), then `tailscale serve reset` and `docker compose up -d --force-recreate traefik` (a plain `docker start` brings it up without its ports).

## Pending

- Phone alerts without the UGREEN account (ntfy or Uptime Kuma) during the service migration.
- Migrate the remaining services from svc-01/svc-02, then point the `*.local` wildcard at the NAS and retire the old servers (remove their DHCP reservations and Tailscale nodes).
