#!/usr/bin/env bash
set -euo pipefail
cd /opt/waha
test -s .env || { echo 'Missing protected .env file.' >&2; exit 2; }
chmod 600 .env
grep -q '^WAHA_API_KEY=sha512:' .env || { echo 'WAHA_API_KEY must use sha512.' >&2; exit 2; }
grep -q '^WAHA_DASHBOARD_PASSWORD=' .env || { echo 'Dashboard password missing.' >&2; exit 2; }
image="$(sed -n 's/^WAHA_IMAGE=//p' .env)"
[[ "$image" =~ ^devlikeapro/waha(:[a-zA-Z0-9._-]+|@sha256:[a-f0-9]{64})$ ]] || { echo 'Unapproved WAHA image.' >&2; exit 2; }
case "$(uname -m)" in aarch64) expected=arm64;; x86_64) expected=amd64;; *) exit 2;; esac
docker pull "$image"
[[ "$(docker image inspect --format '{{.Architecture}}' "$image")" == "$expected" ]] || { echo 'WAHA image architecture mismatch.' >&2; exit 2; }
digest="$(docker image inspect --format '{{range .RepoDigests}}{{println .}}{{end}}' "$image" | grep '^devlikeapro/waha@sha256:' | head -n 1)"
[[ "$digest" =~ ^devlikeapro/waha@sha256:[a-f0-9]{64}$ ]] || { echo 'Unable to pin image digest.' >&2; exit 2; }
sed -i "s|^WAHA_IMAGE=.*|WAHA_IMAGE=$digest|" .env
printf '%s\n' "$digest" >image-digest.txt
docker compose config --quiet
docker compose up -d
docker compose ps
