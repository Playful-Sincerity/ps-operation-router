#!/usr/bin/env bash
# validate-operations.sh — the "operations built right" gate.
#
# Run after adding or editing any operation. Two layers:
#   (1) STRUCTURE lint — each op JSON is valid + well-formed (operation/description/loadouts/tiers;
#       every tier-2/3 step has name+prompt; loadouts is an array).
#   (2) ENGINE INVARIANT (the real anti-stall check) — drive route-from-plan against every
#       operation × tier {1,2,3} AND the chain-cap case, asserting it ALWAYS serves a forced step
#       (decision:block) and never dead-releases. This is what actually prevents the tier-1 /
#       CHAIN-CAP deadlock class: a declare-and-wait path that yields no GO would hang the model.
#
# Usage: validate-operations.sh [op-name]   (default: all ops in ./operations/)
# Exit 0 = all pass; exit 1 = at least one failure.
set -u
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OPS_DIR="${OPS_DIR:-$SELF_DIR/operations}"
ENGINE="${ENGINE:-$SELF_DIR/engine/route-from-plan.sh}"
CAP="${CHAIN_CAP:-6}"
FAIL=0

# pick targets
if [ -n "${1:-}" ]; then TARGETS=("$OPS_DIR/$1.json"); else TARGETS=("$OPS_DIR"/*.json); fi

# serve(short, depth, plan) -> prints the engine's served reason ("" = released)
serve() {
  local short="$1" depth="$2" plan="$3" q="/tmp/.attn/$1"
  rm -rf "$q"; mkdir -p "$q"
  [ "$depth" -gt 0 ] && printf '%s' "$depth" > "$q/.chain-depth"
  printf '{"session_id":"%s","stop_hook_active":true,"last_assistant_message":%s}' \
    "$short" "$(printf 'x OPERATION-PLAN: %s' "$plan" | jq -Rs .)" \
  | OPS_DIR="$OPS_DIR" bash "$ENGINE" | jq -r '.reason // ""' 2>/dev/null
  rm -rf "$q"
}

for f in "${TARGETS[@]}"; do
  [ -f "$f" ] || { echo "FAIL: $f not found"; FAIL=1; continue; }
  op=$(basename "$f" .json)

  # (1) structure
  if ! jq empty "$f" 2>/dev/null; then echo "FAIL [$op] invalid JSON"; FAIL=1; continue; fi
  miss=$(jq -r '[ (if .operation then empty else "operation" end),
                  (if .description then empty else "description" end),
                  (if (.loadouts|type=="array") then empty else "loadouts[]" end),
                  (if (.tiers|type=="object") then empty else "tiers{}" end) ] | join(",")' "$f")
  badstep=$(jq -r '[.tiers[]?[]? | select((.name|type!="string") or (.prompt|type!="string"))] | length' "$f")
  [ -n "$miss" ]      && { echo "FAIL [$op] missing/wrong fields: $miss"; FAIL=1; }
  [ "$badstep" != 0 ] && { echo "FAIL [$op] $badstep tier step(s) missing name/prompt"; FAIL=1; }

  # (2) engine invariant — a forced step must be served for every tier + the cap case
  inv_ok=1
  for tier in 1 2 3; do
    r=$(serve "vop_${op:0:4}" 0 "operation=$op tier=$tier")
    [ -n "$r" ] || { echo "FAIL [$op] tier=$tier DEAD-RELEASED (no forced step — would stall)"; FAIL=1; inv_ok=0; }
  done
  rcap=$(serve "vop_cap" "$CAP" "operation=$op tier=2")
  [ -n "$rcap" ] || { echo "FAIL [$op] CHAIN-CAP DEAD-RELEASED (would stall at cap)"; FAIL=1; inv_ok=0; }

  [ "$inv_ok" = 1 ] && [ -z "$miss" ] && [ "$badstep" = 0 ] && echo "PASS [$op] structure ok · serves a forced step at every tier + cap"
done

echo "---"
[ "$FAIL" = 0 ] && echo "ALL OPERATIONS VALID" || echo "VALIDATION FAILED — fix the FAIL lines above"
exit "$FAIL"
