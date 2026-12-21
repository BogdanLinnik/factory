#!/usr/bin/env bash
# Brings the factory runtime up after login/reboot: Colima, then proxy and gateway if missing.
# Idempotent. Containers have --restart unless-stopped, so Docker itself restores them when Colima restarts.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
export PATH="/usr/local/bin:/usr/bin:/bin:$PATH"
log() { echo "$(date +%FT%T%z) boot: $*"; }
if ! colima status >/dev/null 2>&1; then
  log "starting colima"; colima start || { log "colima start failed"; exit 1; }
fi
for i in $(seq 1 30); do docker info >/dev/null 2>&1 && break; sleep 2; done
docker info >/dev/null 2>&1 || { log "docker not reachable"; exit 1; }
for c in factory-proxy factory-gateway; do
  state=$(docker inspect -f '{{.State.Running}}' "$c" 2>/dev/null || echo missing)
  if [ "$state" = "true" ]; then continue; fi
  if [ "$state" = "false" ]; then log "$c stopped, starting"; docker start "$c" >/dev/null && continue; fi
  log "$c missing, creating"
  if [ "$c" = factory-proxy ]; then "$HERE/egress-proxy/up.sh" >/dev/null; else "$HERE/gateway/up.sh" >/dev/null; fi
done
log "ok"
