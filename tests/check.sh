#!/bin/zsh
# Smoke test for log parsing, live-session turn detection and the Claude Code hook installer.
# Usage: ./tests/check.sh   (builds debug, uses a throwaway profile dir, touches nothing real)
set -e
cd "$(dirname "$0")/.."
swift build >/dev/null
BIN=.build/debug/TokenWatch
D=$(mktemp -d); trap 'rm -rf $D' EXIT
mkdir -p $D/projects/p

now=$(date -u +%s)
ts() { date -u -r $(( now - $1 )) +%Y-%m-%dT%H:%M:%S.000Z; }
line() { # seconds-ago, msg-id, stop_reason, output tokens
  echo "{\"type\":\"assistant\",\"timestamp\":\"$(ts $1)\",\"cwd\":\"/x/demo-proj\",\"requestId\":\"r$2\",\"message\":{\"id\":\"m$2\",\"model\":\"claude-sonnet-5-5\",\"stop_reason\":\"$3\",\"usage\":{\"input_tokens\":0,\"output_tokens\":$4}}}"
}
{ line 300 1 end_turn 100000      # turn 1: $1.00 (sonnet-5-5 output $10/MTok)
  line 60 2 tool_use 100000       # turn 2 starts 60 s ago
  line 5 3 end_turn 200000        # ...and ends: turn 2 = $3.00
} > $D/projects/p/s1.jsonl

out=$(TW_DIR=$D $BIN --dump 2>/dev/null)
echo "$out" | grep -q "7d \$4.00" || { echo "FAIL cost: $out"; exit 1; } # 7d, not today: fixture may straddle midnight
echo "$out" | grep -q "live demo-proj \$4.00 .* active true done true turn \$3.00 [56][0-9]s" || { echo "FAIL live: $(echo $out | grep live)"; exit 1; }

# standup covers the last day before today; a second session 2 days ago
{ line 172800 9 end_turn 50000; } > $D/projects/p/s0.jsonl
sed -i '' 's/"cwd"/"sessionId":"s0","cwd"/' $D/projects/p/s0.jsonl
out=$(TW_DIR=$D $BIN --dump 2>/dev/null)
echo "$out" | grep -q "standup .* with Claude Code: 1 session on demo-proj, \$0.50 API value." || { echo "FAIL standup: $(echo "$out" | grep standup)"; exit 1; }
rm $D/projects/p/s0.jsonl

# streaks: a separate profile active 1, 2, 3 and 5 days ago (today idle) → current 3, longest 3
D2=$(mktemp -d); mkdir -p $D2/projects/p
for d in 1 2 3 5; do line $(( d * 86400 )) s$d end_turn 1000; done > $D2/projects/p/s.jsonl
TW_DIR=$D2 $BIN --dump 2>/dev/null | grep -q "streak current 3 longest 3" || { echo "FAIL streak: $(TW_DIR=$D2 $BIN --dump 2>/dev/null | grep streak)"; rm -rf $D2; exit 1; }
rm -rf $D2

# idle session: last reply 10 min ago with a 200k cached prompt on sonnet-5-5 ($2/MTok in) → 200k × 2 × 1.25 = $0.50
D3=$(mktemp -d); mkdir -p $D3/projects/p
echo "{\"type\":\"assistant\",\"timestamp\":\"$(ts 600)\",\"cwd\":\"/x/idle\",\"requestId\":\"r1\",\"message\":{\"id\":\"m1\",\"model\":\"claude-sonnet-5-5\",\"stop_reason\":\"end_turn\",\"usage\":{\"input_tokens\":0,\"cache_read_input_tokens\":200000,\"output_tokens\":10}}}" > $D3/projects/p/s.jsonl
touch -t $(date -r $(( now - 600 )) +%Y%m%d%H%M.%S) $D3/projects/p/s.jsonl
TW_DIR=$D3 $BIN --dump 2>/dev/null | grep -q "expired true recache \$0.50" || { echo "FAIL idle: $(TW_DIR=$D3 $BIN --dump 2>/dev/null | grep live)"; rm -rf $D3; exit 1; }
rm -rf $D3

csv=$(TW_DIR=$D $BIN --csv)
[ "$(echo "$csv" | head -1)" = "date,account,project,model,requests,tokens,cost_usd" ] || { echo "FAIL csv header: $csv"; exit 1; }
[ "$(echo "$csv" | awk -F, '$3=="demo-proj" {r+=$5; t+=$6; c+=$7} END {printf "%d %d %.4f", r, t, c}')" = "3 400000 4.0000" ] || { echo "FAIL csv rows: $csv"; exit 1; }

echo '{"model":"opus","hooks":{"Stop":[{"matcher":"","hooks":[{"type":"command","command":"say hi"}]}]}}' > $D/settings.json
TW_DIR=$D $BIN --hook on >/dev/null
grep -q 'tokenwatch://attention' $D/settings.json || { echo "FAIL hook on"; exit 1; }
grep -q '"say hi"' $D/settings.json && grep -q '"opus"' $D/settings.json || { echo "FAIL hook kept other settings"; exit 1; }
[ -f $D/settings.json.tokenwatch.bak ] || { echo "FAIL backup"; exit 1; }
TW_DIR=$D $BIN --hook on >/dev/null
[ $(grep -c 'tokenwatch://attention' $D/settings.json) = 1 ] || { echo "FAIL hook duplicated"; exit 1; }
TW_DIR=$D $BIN --hook off >/dev/null
grep -q 'tokenwatch' $D/settings.json && { echo "FAIL hook off"; exit 1; }
grep -q '"say hi"' $D/settings.json || { echo "FAIL hook off removed others"; exit 1; }
echo "ok"
