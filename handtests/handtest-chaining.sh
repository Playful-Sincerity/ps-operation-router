#!/usr/bin/env bash
# Hand-test the chaining behavior: a flow drains, its PENDING-WORK tail re-surfaces a deferred
# prompt as a new plan, and the engine ROUTES the chained operation. Plus the terminating case.
# Runs entirely on synthetic Stop payloads — no live harness needed.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
ENGINE="$HERE/../engine/route-from-plan.sh"
ATTN="$HERE/../engine"            # provides attn-enqueue.sh
OPS="$HERE/../operations"
SID="chaintest-0001"; SHORT="chaintes"
Q="/tmp/.attn/$SHORT"; rm -rf "$Q"; mkdir -p "$Q"

run(){ # $1=last_assistant_message  $2=stop_hook_active
  printf '{"session_id":"%s","stop_hook_active":%s,"last_assistant_message":%s}' \
    "$SID" "$2" "$(jq -Rs . <<<"$1")" \
  | ATTN_DIR="$ATTN" OPS_DIR="$OPS" bash "$ENGINE"
}
q(){ ls "$Q"/*.step 2>/dev/null | xargs -n1 basename 2>/dev/null | tr '\n' ' '; }

echo "== Stop 1: fresh turn, model declared base t2 =="
run "Running a tier-2 base operation. OPERATION-PLAN: operation=base tier=2" false >/dev/null
echo "  queue: $(q)"

echo "== Stops 2..N: drain the WHOLE flow until the queue empties (robust to tail length) =="
guard=0
while [ -n "$(q)" ] && [ "$guard" -lt 20 ]; do
  run "draining a forced step, no new request" true >/dev/null; guard=$((guard+1))
done
echo "  queue after full drain: $(q)   <- should be empty ($guard steps drained)"

echo "== Stop: queue empty, pending-work response carries a CHAINED plan (research t2) =="
run "I set aside a research request earlier. OPERATION-PLAN: operation=research tier=2" true >/dev/null
echo "  queue: $(q)   <- should be research flow (sources, go, ext, chron, coordinate, pending-work)"

echo "== TERMINATING case: drain the whole research flow until empty, then 'no pending work' =="
guard=0
while [ -n "$(q)" ] && [ "$guard" -lt 20 ]; do
  run "draining research" true >/dev/null; guard=$((guard+1))
done
echo "  queue after full drain: $(q)   <- should be empty ($guard steps)"
out=$(run "Closing the loop — here's the synopsis of what I did." true)            # empty queue, no plan
echo "  final served: $(printf '%s' "$out" | jq -r '.reason // "(RELEASE)"' 2>/dev/null)"

echo
echo "== route.log =="; cat "$Q/route.log"
echo "== chain-depth (should be 2: base then research) =="; cat "$Q/.chain-depth"; echo
rm -rf "$Q"
