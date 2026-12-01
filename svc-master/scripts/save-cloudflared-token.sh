#!/usr/bin/env bash
# Run ON THE NAS. Stores the Cloudflare Tunnel token without echoing it.
#   Usage: save-cloudflared-token.sh /volume1/docker/cloudflared/.env
# Get the token from Zero Trust > Networks > Tunnels > svc-master > Configure (the long "eyJ..." string,
# without the "cloudflared service install" part).
set -euo pipefail
OUT="${1:?path to the env file}"
read -rsp "Paste the tunnel token (hidden) and press Enter: " K; echo
K="${K##* }"   # tolerate pasting the whole "cloudflared service install <token>" line
case "$K" in eyJ*) ;; *) echo "Does not look like a tunnel token (eyJ...). Not saved."; exit 1;; esac
umask 077
printf 'TUNNEL_TOKEN=%s\n' "$K" > "$OUT"
chmod 600 "$OUT"
echo "Saved $OUT (mode $(stat -c %a "$OUT"))."
