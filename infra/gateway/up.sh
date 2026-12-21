#!/usr/bin/env bash
# Starts the gateway. Real token: ~/.factory-secrets/anthropic-oauth-token (outside the Colima mount).
# Test mode: UPSTREAM_URL=... UPSTREAM_TOKEN=... NAME=... ./up.sh
set -euo pipefail
cd "$(dirname "$0")"
NAME=${NAME:-factory-gateway}
TOKEN_FILE="$HOME/.factory-secrets/anthropic-oauth-token"
if [ -z "${UPSTREAM_TOKEN:-}" ]; then
  [ -r "$TOKEN_FILE" ] || { echo "missing $TOKEN_FILE"; exit 1; }
  UPSTREAM_TOKEN=$(tr -d '\n' < "$TOKEN_FILE")
fi
docker network inspect factory-agents >/dev/null 2>&1 || docker network create --internal factory-agents >/dev/null
docker network inspect factory-egress >/dev/null 2>&1 || docker network create factory-egress >/dev/null
docker build -q -t factory-gateway . >/dev/null
docker rm -f "$NAME" >/dev/null 2>&1 || true
docker run -d --name "$NAME" --network factory-egress --restart unless-stopped --log-opt max-size=10m --log-opt max-file=3 --read-only --cap-drop ALL --security-opt no-new-privileges \
  -e UPSTREAM_TOKEN="$UPSTREAM_TOKEN" -e UPSTREAM_URL="${UPSTREAM_URL:-https://api.anthropic.com}" factory-gateway >/dev/null
docker network connect factory-agents "$NAME"
echo "gateway up: $NAME:8080"
