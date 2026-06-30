#!/usr/bin/env bash
# Verify the tier-1 deadlock fix: a tier-1 declaration must now enqueue a GO (not release empty),
# and tier-2 must still get the full go/externalize/chronicle/coordinate/pending tail.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
ENGINE="$HERE/../engine/route-from-plan.sh"
bash -n "$ENGINE" && echo "engine syntax ok"

run(){ # $1=8-char session id (== short)  $2=plan-text
  local q="/tmp/.attn/$1"; rm -rf "$q"; mkdir -p "$q"
  jq -nc --arg s "$1" --arg m "$2" \
    '{session_id:$s, stop_hook_active:false, last_assistant_message:$m}' \
  | bash "$ENGINE"
}
q(){ ls "/tmp/.attn/$1"/*.step 2>/dev/null | xargs -n1 basename 2>/dev/null | tr '\n' ' '; }

echo "== tier=1 (the bug case) =="
OUT=$(run fixtst11 "On it. OPERATION-PLAN: operation=code tier=1")
echo "  served: $(printf '%s' "$OUT" | jq -r '.reason // "(RELEASE — STILL DEADLOCKED)"' | cut -c1-55)"
echo "  queue:  $(q fixtst11)   <- 00-prepare drained in-firing; 80-go remains (the GO — no deadlock)"

echo "== tier=2 (full tail must remain) =="
run fixtst22 "Ack. OPERATION-PLAN: operation=code tier=2" >/dev/null
echo "  queue:  $(q fixtst22)   <- expect 80-go + 85 + 90 + 92 + 95 (01-verify-edit drained in-firing)"

rm -rf /tmp/.attn/fixtst11 /tmp/.attn/fixtst22
