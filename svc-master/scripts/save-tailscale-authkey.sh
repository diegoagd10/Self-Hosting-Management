#!/usr/bin/env bash
# Run ON THE NAS. Stores a one-off Tailscale auth key without echoing it.
#   Usage: save-tailscale-authkey.sh /volume1/docker/tailscale/.env      (NAS node)
#          save-tailscale-authkey.sh /volume1/docker/traefik/ts.env      (traefik-ts sidecar)
set -euo pipefail
OUT="${1:?path to the env file}"
read -rsp "Paste the Tailscale auth key (hidden) and press Enter: " K; echo
case "$K" in tskey-auth-*) ;; *) echo "Does not look like an auth key (tskey-auth-...). Not saved."; exit 1;; esac
umask 077
printf 'TS_AUTHKEY=%s\n' "$K" > "$OUT"
chmod 600 "$OUT"
echo "Saved $OUT (mode $(stat -c %a "$OUT")). Empty it after the first start: printf 'TS_AUTHKEY=\\n' > $OUT"
