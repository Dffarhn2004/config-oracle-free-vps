#!/usr/bin/env bash
set -euo pipefail
cd /opt/waha
docker compose ps --status running --services | grep -qx waha
curl --fail --silent --show-error --max-time 10 http://127.0.0.1:3000/health >/dev/null
unauth="$(curl --silent --output /dev/null --write-out '%{http_code}' --max-time 10 http://127.0.0.1:3000/api/server/version)"
if [[ "$unauth" != 401 && "$unauth" != 403 ]]; then echo "Expected API auth rejection; got HTTP ${unauth}." >&2; exit 1; fi
docker inspect --format '{{.HostConfig.RestartPolicy.Name}}' waha | grep -qx unless-stopped
echo 'WAHA health, unauthenticated API rejection, and restart policy verified.'
