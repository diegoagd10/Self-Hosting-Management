#!/usr/bin/env bash
# Run ON THE NAS. Creates the Traefik dashboard user with a bcrypt password (UGOS has no htpasswd).
set -euo pipefail
cd /volume1/docker/traefik
read -rp  "Dashboard user: " U
read -rsp "Password (hidden): " P1; echo
read -rsp "Repeat password: " P2; echo
[ "$P1" = "$P2" ] || { echo "Passwords do not match."; exit 1; }
[ ${#P1} -ge 12 ] || { echo "Use at least 12 characters."; exit 1; }
umask 077
printf '%s' "$P1" | docker run --rm -i httpd:2.4.62-alpine htpasswd -niB "$U" | tr -d '\r' | sed '/^$/d' > usersfile
chmod 600 usersfile
docker rmi -f httpd:2.4.62-alpine >/dev/null 2>&1 || true
echo "User '$U' saved to /volume1/docker/traefik/usersfile (mode $(stat -c %a usersfile))"
