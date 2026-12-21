#!/usr/bin/env bash
# run-agent.sh <role> <prompt>  -- one ephemeral agent run behind the token gateway.
# Profile: $CONTROL_DIR/profiles/<role>.env (factory-control repo). Needs factory-gateway running.
set -euo pipefail
ROLE=${1:?role}; PROMPT=${2:?prompt}
HERE="$(cd "$(dirname "$0")" && pwd)"
CONTROL_DIR=${CONTROL_DIR:-$HOME/factory-work/factory-control}
source "$CONTROL_DIR/profiles/$ROLE.env"
RUN_ID="$(date +%Y%m%d-%H%M%S)-$ROLE"
RUN_DIR="$HOME/factory-work/runs/$RUN_ID"; mkdir -p "$RUN_DIR/work"
SESSION=$("$HERE/gateway/ctl.sh" issue "$ROLE" "$TTL_S" "$MAX_REQUESTS" "$MODELS")
trap '"$HERE/gateway/ctl.sh" revoke "$SESSION" >/dev/null 2>&1 || true' EXIT
docker run --rm --name "agent-$RUN_ID" --network factory-agents \
  --read-only --tmpfs /home/node:uid=1000 --tmpfs /tmp:uid=1000 -v "$RUN_DIR/work:/work" \
  --cap-drop ALL --security-opt no-new-privileges --memory 1g --pids-limit 256 \
  -e CLAUDE_CODE_OAUTH_TOKEN="$SESSION" factory-agent \
  claude -p "$PROMPT" --model "$MODEL" --max-turns "$MAX_TURNS" --allowedTools "$ALLOWED_TOOLS" \
  --output-format json > "$RUN_DIR/result.json" 2> "$RUN_DIR/stderr.log" || echo "agent exited non-zero" >&2
docker logs factory-gateway 2>&1 | grep "\"role\":\"$ROLE\"" > "$RUN_DIR/gateway.log" || true
echo "$RUN_DIR"
