#!/usr/bin/env bash
set -euo pipefail
cd /opt/waha
for i in $(seq 1 60); do
  if curl --fail --silent --max-time 5 http://127.0.0.1:3000/health >/dev/null; then break; fi
  sleep 5
done
docker compose ps --status running --services | grep -qx waha
curl --fail --silent --show-error --max-time 10 http://127.0.0.1:3000/health >/dev/null
unauth="$(curl --silent --output /dev/null --write-out '%{http_code}' --max-time 10 http://127.0.0.1:3000/api/sessions)"
[[ "$unauth" == 401 || "$unauth" == 403 ]] || { echo "Expected API auth rejection; got $unauth." >&2; exit 1; }
docker inspect --format '{{.HostConfig.RestartPolicy.Name}}' waha | grep -qx unless-stopped
if [[ "$#" -gt 0 && "$1" == --authenticated ]]; then
  IFS= read -r api_key
  api_key="$(printf '%s' "$api_key" | tr -d '\r')"
  [[ "$api_key" =~ ^[A-Za-z0-9_-]+$ ]] || exit 2
  printf 'header = "X-Api-Key: %s"\n' "$api_key" | curl --config - --fail --silent --show-error --max-time 10 http://127.0.0.1:3000/api/sessions >/dev/null
  unset api_key
  echo 'Authenticated and unauthenticated API checks passed.'
else
  echo 'Unauthenticated rejection and service health verified; authenticated test pending.'
fi
