#!/usr/bin/env bash
# run-agent.sh <role> <prompt>  -- one ephemeral agent run behind the token gateway.
# Profile: $CONTROL_DIR/profiles/<role>.env (factory-control repo). Needs factory-gateway running.
set -euo pipefail
ROLE=${1:?role}; PROMPT=${2:?prompt}
HERE="$(cd "$(dirname "$0")" && pwd)"
CONTROL_DIR=${CONTROL_DIR:-$HOME/factory-work/factory-control}
source "$CONTROL_DIR/profiles/$ROLE.env"
START_TS=$(date -u +%Y-%m-%dT%H:%M:%SZ)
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
docker logs --since "$START_TS" factory-gateway 2>&1 | grep "\"role\":\"$ROLE\"" > "$RUN_DIR/gateway.log" || true
python3 - "$RUN_DIR" "$ROLE" "$MODEL" "$RUN_ID" <<'PY'
import json,sys,os,time
d,role,model,rid=sys.argv[1:5]
try: r=json.load(open(d+'/result.json'))
except Exception: r={}
gw=[json.loads(l) for l in open(d+'/gateway.log') if l.startswith('{')] if os.path.exists(d+'/gateway.log') else []
u=r.get('usage',{})
row=dict(run_id=rid,ts=time.strftime('%Y-%m-%dT%H:%M:%S%z'),role=role,model=model,ok=bool(r) and not r.get('is_error',False),
 turns=r.get('num_turns'),duration_ms=r.get('duration_ms'),cost_usd=r.get('total_cost_usd'),
 in_tokens=u.get('input_tokens'),out_tokens=u.get('output_tokens'),cache_read=u.get('cache_read_input_tokens'),cache_create=u.get('cache_creation_input_tokens'),
 gw_forwarded=sum(1 for e in gw if e.get('ev')=='fwd'),gw_denied=sum(1 for e in gw if e.get('ev')=='deny'),
 gw_rate_limited=sum(1 for e in gw if e.get('status')==429))
open(os.path.expanduser('~/factory-work/runs/ledger.jsonl'),'a').write(json.dumps(row)+'\n')
PY
echo "$RUN_DIR"
