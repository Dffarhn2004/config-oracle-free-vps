#!/usr/bin/env bash
set -euo pipefail
cd /opt/waha
test -s .env || { echo 'Missing protected .env file.' >&2; exit 2; }
chmod 600 .env
grep -q '^WAHA_API_KEY=sha512:' .env || { echo 'WAHA_API_KEY must use the sha512 format.' >&2; exit 2; }
grep -q '^WAHA_DASHBOARD_PASSWORD=' .env || { echo 'Dashboard password is missing.' >&2; exit 2; }
docker compose config --quiet
docker compose pull
docker compose up -d --remove-orphans
docker compose ps
