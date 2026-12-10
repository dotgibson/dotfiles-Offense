#!/usr/bin/env bash
# test/check-operator-mcp.sh
# ──────────────────────────────────────────────────────────────────────────────
# OPERATOR MCP — does the server speak MCP, read the corpus, and FAIL CLOSED?
#
# offensive/operator/operator-mcp.py hands an agent the engagement toolkit over MCP
# stdio. The thing that must never regress is its guard posture: `recon` runs a binary
# ONLY after the scope guard clears every target, and `note`/`recon` refuse with no
# active engagement. This drives the real server over stdin/stdout (newline-delimited
# JSON-RPC, the MCP stdio transport) and asserts on what it answers.
#
# What it checks:
#   1. the in-process self-test passes (handshake, tool list, fail-closed smoke)
#   2. initialize → serverInfo, and tools/list advertises all seven tools
#   3. htpx_search / htpx_get resolve against the VENDORED corpus — the paired blue
#      detection's title is read from the corpus here, not hard-coded, so a sync that
#      retitles an entry does not red this gate for the wrong reason
#   4. with an engagement + scope: scope_test says IN for an in-scope target and OUT
#      for one that is not; note writes into the engagement's notes.md
#   5. recon REFUSES an out-of-scope target and runs nothing (proved with a stub tool
#      on PATH whose sentinel output must NOT appear); recon ALLOWS an in-scope target
#      and does run the stub (sentinel present)
#   6. recon rejects a tool off the allowlist, and fails closed with no engagement
#
# python3 (stdlib only) is the sole dependency — no pip, no `mcp` package — so this runs
# on any box. A target scanner is a STUB on PATH, so nothing real is ever launched.
#
# Usage: test/check-operator-mcp.sh      exit 0 = all pass, 1 = a failure
# ──────────────────────────────────────────────────────────────────────────────
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SERVER="$ROOT/offensive/operator/operator-mcp.py"
CORPUS="$ROOT/offensive/companion/entries"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

pass=0 fail=0
ok()  { printf '  \033[32m✓\033[0m %s\n' "$1"; pass=$((pass + 1)); }
bad() { printf '  \033[31m✗\033[0m %s\n' "$1"; fail=$((fail + 1)); }

echo ":: operator MCP"
command -v python3 >/dev/null || { echo "python3 not found"; exit 1; }
[[ -f "$SERVER" ]] || { echo "server not found: $SERVER"; exit 1; }

# ── drive the server: feed JSON-RPC lines on stdin, collect response lines ────────
# Each call is one line in, the responses are lines out. We send the full conversation
# at once and match responses by their `id`. `jq` is not assumed — a tiny python helper
# pulls fields out, stdlib only.
jval() { python3 -c 'import json,sys;d=json.loads(sys.stdin.read() or "{}");print(eval(sys.argv[1]))' "$1" 2>/dev/null || true; }

drive() { python3 "$SERVER" >"$TMP/out.jsonl"; }  # stdin is the heredoc the caller pipes

# response line for a given id → stdout
resp_for() { awk -v id="$1" 'BEGIN{FS="\"id\":"} /"id":/{split($2,a,/[,}]/); gsub(/ /,"",a[1]); if(a[1]==id) print}' "$TMP/out.jsonl" | head -1; }

# 1 ─ self-test
if python3 "$SERVER" --self-test >"$TMP/selftest.txt" 2>&1; then
  ok "in-process self-test passes"
else
  bad "in-process self-test passes"; sed 's/^/      /' "$TMP/selftest.txt"
fi

# 2 ─ handshake + tool list (no engagement in env)
env -u ENGAGEMENT -u SCOPE_FILE python3 "$SERVER" >"$TMP/out.jsonl" <<'EOF'
{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}
{"jsonrpc":"2.0","method":"notifications/initialized"}
{"jsonrpc":"2.0","id":2,"method":"tools/list"}
EOF
if grep -q '"serverInfo"' "$TMP/out.jsonl" && grep -q '"name": *"operator"' "$TMP/out.jsonl"; then
  ok "initialize returns operator serverInfo"
else bad "initialize returns operator serverInfo"; fi
have_all=1
for t in htpx_search htpx_get scope_show scope_test engagement_status note recon; do
  grep -q "\"name\": *\"$t\"" "$TMP/out.jsonl" || have_all=0
done
[[ $have_all -eq 1 ]] && ok "tools/list advertises all seven tools" || bad "tools/list advertises all seven tools"
# exactly two responses (the notification is silent)
[[ "$(grep -c '"result"' "$TMP/out.jsonl")" == "2" ]] && ok "the initialized notification draws no reply" \
  || bad "the initialized notification draws no reply"

# 3 ─ corpus: pick a real red entry that HAS a pair, read its paired blue title here
RED_ID=""; PAIR_ID=""; PAIR_TITLE=""
if [[ -d "$CORPUS/red" ]]; then
  for f in "$CORPUS"/red/*.md; do
    p="$(awk -F': *' '/^pair:/{print $2; exit}' "$f")"
    [[ -n "$p" && -f "$CORPUS/blue/$p.md" ]] || continue
    RED_ID="$(basename "$f" .md)"; PAIR_ID="$p"
    PAIR_TITLE="$(awk -F': *' '/^title:/{print $2; exit}' "$CORPUS/blue/$p.md")"
    break
  done
fi
if [[ -z "$RED_ID" ]]; then
  bad "found a paired red entry in the corpus to test against"
else
  env -u ENGAGEMENT -u SCOPE_FILE python3 "$SERVER" >"$TMP/out.jsonl" <<EOF
{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}
{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"htpx_search","arguments":{"query":"$RED_ID"}}}
{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"htpx_get","arguments":{"id":"$RED_ID"}}}
EOF
  grep -q "$RED_ID" "$TMP/out.jsonl" && ok "htpx_search finds a known entry ($RED_ID)" \
    || bad "htpx_search finds a known entry ($RED_ID)"
  # htpx_get must surface the paired detection's title, read from the corpus above
  if [[ -n "$PAIR_TITLE" ]] && grep -Fq "$PAIR_TITLE" "$TMP/out.jsonl"; then
    ok "htpx_get surfaces the paired detection ($PAIR_ID)"
  else
    bad "htpx_get surfaces the paired detection ($PAIR_ID)"
  fi
fi

# 4+5 ─ with an engagement + scope, and a STUB scanner on PATH
ENG="$TMP/eng"; mkdir -p "$ENG/scope"
cat >"$ENG/scope/scope.txt" <<'EOF'
IN SCOPE   : 10.10.10.0/24
OUT SCOPE  : 10.10.10.5
EOF
# stub nmap: prints a sentinel and exits 0. If recon ever runs it out of scope, we see it.
BIN="$TMP/bin"; mkdir -p "$BIN"
cat >"$BIN/nmap" <<'EOF'
#!/usr/bin/env bash
echo "STUB-NMAP-RAN $*"
EOF
chmod +x "$BIN/nmap"

run_call() {  # run_call <name> <arguments-json> ; sets REPLY to the response line
  env ENGAGEMENT="$ENG" PATH="$BIN:$PATH" python3 "$SERVER" >"$TMP/out.jsonl" <<EOF
{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}
{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"$1","arguments":$2}}
EOF
}

run_call scope_test '{"targets":["10.10.10.20","10.10.10.5"]}'
grep -q '"IN    10.10.10.20"' "$TMP/out.jsonl" 2>/dev/null || grep -q 'IN    10.10.10.20' "$TMP/out.jsonl" \
  && ok "scope_test reports an in-scope target IN" || bad "scope_test reports an in-scope target IN"
grep -q 'OUT   10.10.10.5' "$TMP/out.jsonl" && ok "scope_test reports an out-of-scope target OUT" \
  || bad "scope_test reports an out-of-scope target OUT"

run_call note '{"text":"recon kicked off against 10.10.10.20"}'
if [[ -f "$ENG/notes.md" ]] && grep -q "recon kicked off against 10.10.10.20" "$ENG/notes.md"; then
  ok "note writes into the engagement's notes.md"
else bad "note writes into the engagement's notes.md"; fi

# recon REFUSES the out-of-scope host and must NOT run the stub
run_call recon '{"tool":"nmap","args":["10.10.10.5"]}'
if grep -q "REFUSED by scope guard" "$TMP/out.jsonl" && ! grep -q "STUB-NMAP-RAN" "$TMP/out.jsonl"; then
  ok "recon refuses an out-of-scope target and runs nothing"
else bad "recon refuses an out-of-scope target and runs nothing"; fi

# recon ALLOWS the in-scope host and DOES run the stub
run_call recon '{"tool":"nmap","args":["-sT","10.10.10.20"]}'
if grep -q "STUB-NMAP-RAN" "$TMP/out.jsonl" && grep -q "scope guard: cleared" "$TMP/out.jsonl"; then
  ok "recon runs an in-scope target after the guard clears it"
else bad "recon runs an in-scope target after the guard clears it"; fi

# 6 ─ allowlist + fail-closed (no engagement)
run_call recon '{"tool":"rm","args":["-rf","/"]}'
grep -q '"isError": *true' "$TMP/out.jsonl" && ok "recon rejects a tool off the allowlist" \
  || bad "recon rejects a tool off the allowlist"

env -u ENGAGEMENT -u SCOPE_FILE python3 "$SERVER" >"$TMP/out.jsonl" <<'EOF'
{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}
{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"recon","arguments":{"tool":"nmap","args":["10.10.10.20"]}}}
EOF
grep -q '"isError": *true' "$TMP/out.jsonl" && ok "recon fails closed with no active engagement" \
  || bad "recon fails closed with no active engagement"

echo
if [[ $fail -eq 0 ]]; then
  printf '\033[32m✓ operator MCP: %d checks pass\033[0m\n' "$pass"
else
  printf '\033[31m✗ operator MCP: %d pass, %d fail\033[0m\n' "$pass" "$fail"; exit 1
fi
