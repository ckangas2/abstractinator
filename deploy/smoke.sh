#!/usr/bin/env bash
# deploy/smoke.sh -- verify the API and MCP server actually work after a deploy.
#
# Checks CONTENT, not status codes. The /fulltext regression of 2026-10-21
# returned HTTP 200 with {"status":"failed","error":"could not find function
# strip_invisible"}, so a status-code check would have passed it. Every check
# below asserts on a field it would be impossible to return while broken.
#
#   ./deploy/smoke.sh            # local, against 127.0.0.1
#   ./deploy/smoke.sh public     # through Cloudflare, as a visitor sees it
#
# Exits non-zero on the first failure, naming the check.

set -uo pipefail

MODE="${1:-local}"
if [ "$MODE" = "public" ]; then
  API="https://abstractinator.me"       # website host; /search is not public
  MCP="https://mcp.abstractinator.me/mcp"
else
  API="http://127.0.0.1:8100"
  MCP="http://127.0.0.1:8200/mcp"
fi

# A PMCID known to be open access. If Europe PMC ever withdraws it the check
# fails loudly, which is correct -- better than silently testing nothing.
OA_PMCID="PMC13318009"

fails=0
ok   () { printf '  \033[32mok\033[0m    %s\n' "$1"; }
bad  () { printf '  \033[31mFAIL\033[0m  %s\n' "$1"; fails=$((fails+1)); }
warn () { printf '  \033[33mwarn\033[0m  %s\n' "$1"; }

jqcheck () {  # jqcheck <label> <json> <python expression over d>
  local label="$1" json="$2" expr="$3"
  if printf '%s' "$json" | python3 -c "
import sys, json
try:
    d = json.load(sys.stdin)
except Exception as e:
    sys.exit(1)
sys.exit(0 if ($expr) else 1)
" 2>/dev/null; then ok "$label"; else bad "$label"; fi
}

echo "== $MODE =="

# 1. health
H=$(curl -sS --max-time 15 "$API/health" 2>/dev/null)
jqcheck "/health reports ok" "$H" "d.get('status') == 'ok'"

# 1b. the extra API processes (local only; see agent/abstractinator-api.service)
if [ "$MODE" = "local" ]; then
  for port in 8101 8102; do
    H=$(curl -sS --max-time 15 "http://127.0.0.1:$port/health" 2>/dev/null)
    jqcheck "/health on API process $port" "$H" "d.get('status') == 'ok'"
  done
fi

# 2. search returns records with the fields the UI and agents read.
# A 429 here is not a failed deploy: it means the service is up and the rate
# limiter is working. Running this script twice inside a minute will do it,
# since the checks themselves consume the 20/min search bucket.
SBODY=$(mktemp)
SCODE=$(curl -sS --max-time 60 -o "$SBODY" -w '%{http_code}' \
  "$API/search?q=listeria%20monocytogenes&limit=5&abstract_chars=0" 2>/dev/null)
S=$(cat "$SBODY"); rm -f "$SBODY"
if [ "$SCODE" = "429" ]; then
  warn "/search throttled (429) -- service up, bucket full; re-run in a minute"
else
  jqcheck "/search returns records"        "$S" "d.get('returned', 0) > 0"
  jqcheck "/search records carry fields"   "$S" "all(k in d['results'][0] for k in ('title','url','source','primary_virus'))"
  jqcheck "/search reports paging state"   "$S" "'available' in d and 'has_more' in d"
  jqcheck "/search records have every key" "$S" "all(k in r for r in d['results'] for k in ('pmid','trial_status','is_retracted'))"
fi

# 3. full text -- the check that would have caught the strip_invisible bug
F=$(curl -sS --max-time 60 "$API/fulltext?pmcid=$OA_PMCID&max_chars=600" 2>/dev/null)
jqcheck "/fulltext succeeds"             "$F" "d.get('status') == 'success'"
jqcheck "/fulltext returns text"         "$F" "d.get('chars', 0) > 0 and len(d.get('full_text') or '') > 0"
jqcheck "/fulltext chars match string"   "$F" "d.get('chars') == len(d.get('full_text') or '')"

# 3b. /feedback refuses a bad report with a reason, and stores nothing. A valid
# report is never sent from here: it would land in the real feedback store.
if [ "$MODE" = "local" ]; then
  FB=$(curl -sS --max-time 15 -X POST "$API/feedback" -H 'Content-Type: application/json' \
    -d '{"category":"smoke-test","message":"smoke test: invalid on purpose"}' 2>/dev/null)
  jqcheck "/feedback rejects an unknown category" "$FB" "'category must be one of' in d.get('error', '')"
fi

# 4. the MCP server lists every tool
SID=$(curl -sS --max-time 20 -D - -o /dev/null -X POST "$MCP" \
  -H 'Content-Type: application/json' -H 'Accept: application/json, text/event-stream' \
  -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"smoke","version":"1"}}}' \
  2>/dev/null | grep -i '^mcp-session-id:' | tr -d '\r' | awk '{print $2}')

if [ -z "${SID:-}" ]; then
  bad "MCP initialize returns a session id"
else
  ok "MCP initialize returns a session id"
  curl -sS --max-time 15 -o /dev/null -X POST "$MCP" \
    -H 'Content-Type: application/json' -H 'Accept: application/json, text/event-stream' \
    -H "mcp-session-id: $SID" -d '{"jsonrpc":"2.0","method":"notifications/initialized"}' 2>/dev/null
  T=$(curl -sS --max-time 20 -X POST "$MCP" \
    -H 'Content-Type: application/json' -H 'Accept: application/json, text/event-stream' \
    -H "mcp-session-id: $SID" -d '{"jsonrpc":"2.0","id":2,"method":"tools/list"}' 2>/dev/null)
  for tool in search_literature get_fulltext program changes send_feedback; do
    if printf '%s' "$T" | grep -q "$tool"; then ok "MCP exposes $tool"; else bad "MCP exposes $tool"; fi
  done
fi

echo
if [ "$fails" -eq 0 ]; then
  echo "all checks passed"
else
  echo "$fails check(s) FAILED"
fi
exit "$fails"
