#!/usr/bin/env bash
# app-token.sh <role> [--info]  -- mint a short-lived (<=1h) installation token for a GitHub App role.
# Prints only the token (or, with --info, the granted permissions and repositories, never the token).
# Needs: ~/.factory-secrets/<role>.pem and APP_ID_<ROLE> in $CONTROL_DIR/github-apps.env
set -euo pipefail
ROLE=${1:?role}; MODE=${2:-}
CONTROL_DIR=${CONTROL_DIR:-$HOME/factory-work/factory-control}
source "$CONTROL_DIR/github-apps.env"
var="APP_ID_$(echo "$ROLE" | tr a-z A-Z)"; APP_ID=${!var:?no $var}
PEM="$HOME/.factory-secrets/$ROLE.pem"
b64() { openssl base64 -A | tr '+/' '-_' | tr -d '='; }
now=$(date +%s)
h=$(printf '{"alg":"RS256","typ":"JWT"}' | b64)
p=$(printf '{"iat":%d,"exp":%d,"iss":"%s"}' $((now-60)) $((now+540)) "$APP_ID" | b64)
s=$(printf '%s.%s' "$h" "$p" | openssl dgst -sha256 -sign "$PEM" | b64)
JWT="$h.$p.$s"
api() { curl -fsS -H "Authorization: Bearer $1" -H "Accept: application/vnd.github+json" "${@:2}"; }
INST=$(api "$JWT" https://api.github.com/app/installations | python3 -c 'import sys,json;d=json.load(sys.stdin);print(d[0]["id"] if d else "")')
[ -n "$INST" ] || { echo "no installation for $ROLE" >&2; exit 1; }
RESP=$(api "$JWT" -X POST "https://api.github.com/app/installations/$INST/access_tokens")
TOKEN=$(printf '%s' "$RESP" | python3 -c 'import sys,json;print(json.load(sys.stdin)["token"])')
if [ "$MODE" = "--info" ]; then
  printf '%s' "$RESP" | python3 -c 'import sys,json;d=json.load(sys.stdin);print("installation",'"$INST"',"expires",d["expires_at"]);print("permissions",d["permissions"])'
  echo -n "repositories: "; api "$TOKEN" https://api.github.com/installation/repositories | python3 -c 'import sys,json;print([r["full_name"] for r in json.load(sys.stdin)["repositories"]])'
else
  printf '%s\n' "$TOKEN"
fi
