#!/usr/bin/env bash
# ctl.sh issue <role> <ttl_s> <max_requests> <model[,model]>   -> prints session token
# ctl.sh revoke <token> | sessions
set -euo pipefail
NAME=${NAME:-factory-gateway}
call() { docker exec "$NAME" wget -qO- --header='content-type: application/json' --post-data="$2" "http://127.0.0.1:9000$1"; }
case "$1" in
  issue) models=$(printf '"%s"' "${5//,/\",\"}"); call /issue "{\"role\":\"$2\",\"ttl_s\":$3,\"max_requests\":$4,\"models\":[$models]}" | sed -E 's/.*"token":"([^"]+)".*/\1/' ;;
  revoke) call /revoke "{\"token\":\"$2\"}" ;;
  sessions) call /sessions '{}' ;;
esac
