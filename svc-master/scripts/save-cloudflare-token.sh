#!/usr/bin/env bash
# Run ON THE NAS. Asks for the Cloudflare API token without echoing it and stores it with mode 600.
set -euo pipefail
cd /volume1/docker/traefik
read -rsp "Paste the Cloudflare token (hidden) and press Enter: " T; echo
read -rp  "Email for Let's Encrypt notices: " E
umask 077
printf 'CF_API_EMAIL=%s\nCF_DNS_API_TOKEN=%s\n' "$E" "$T" > .env
chmod 600 .env
echo "Saved /volume1/docker/traefik/.env (mode $(stat -c %a .env))"
