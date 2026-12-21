#!/usr/bin/env bash
# Starts the egress proxy: internal network (no exit) for agents + egress network for the proxy only.
set -euo pipefail
cd "$(dirname "$0")"
docker network inspect factory-agents >/dev/null 2>&1 || docker network create --internal factory-agents >/dev/null
docker network inspect factory-egress >/dev/null 2>&1 || docker network create factory-egress >/dev/null
docker build -q -t factory-egress-proxy . >/dev/null
docker rm -f factory-proxy >/dev/null 2>&1 || true
docker run -d --name factory-proxy --network factory-egress --restart unless-stopped --log-opt max-size=10m --log-opt max-file=3 \
  --read-only --tmpfs /tmp --tmpfs /var/cache/squid --tmpfs /var/log/squid --tmpfs /run \
  --cap-drop ALL --security-opt no-new-privileges \
  -v "${CONTROL_DIR:-$HOME/factory-work/factory-control}/allowlists:/etc/squid/allowlists:ro" factory-egress-proxy >/dev/null
docker network connect factory-agents factory-proxy
echo "proxy up: factory-proxy:3128 reviewer, :3129 analyst, :3130 builder"
