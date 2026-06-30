#!/usr/bin/env bash
# inject-ask.sh <event> — injects the routing ASK. The model self-classifies the turn and, if
# non-trivial, DECLARES its route and WAITS — it does not start the work. route-from-plan.sh then
# reads the declaration at the next Stop and runs the operation flow (prep steps -> GO -> externalize
# -> chronicle). This is the only thing a non-Stop event can do: inject, never force.
#
# Also resets the chain-depth cap on each REAL user prompt — a fresh turn legitimately restarts the
# chaining budget. Forced turns are Stop-driven and do NOT fire UserPromptSubmit, so within-flow loop
# protection is preserved. (Without this, .chain-depth accumulates across a session's whole life and
# CHAIN-CAPs permanently after the cap, stalling every later declaration.)
#
# Fail-open: always exit 0.
set -u
EVENT="${1:-UserPromptSubmit}"
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OPS_DIR="${OPS_DIR:-$SELF_DIR/../operations}"
STDIN=$(cat 2>/dev/null || printf '{}')
SID=$(printf '%s' "$STDIN" | jq -r '.session_id // empty' 2>/dev/null)
[ -n "$SID" ] || SID=$(basename "$(printf '%s' "$STDIN" | jq -r '.transcript_path // empty' 2>/dev/null)" .jsonl 2>/dev/null)
RSHORT=${SID:0:8}
[ -n "$RSHORT" ] && rm -f "/tmp/.attn/$RSHORT/.chain-depth" 2>/dev/null
OPS=$(ls "$OPS_DIR"/*.json 2>/dev/null | xargs -n1 basename 2>/dev/null | sed 's/\.json$//' | tr '\n' '|' | sed 's/|$//')
[ -n "$OPS" ] || OPS="base"

# SessionStart: orientation framing, emitted as plain text (SessionStart phases emit '-- name --'
# blocks, not JSON). A brief or task pasted as the first message IS the first task, so the router
# must be oriented at turn 0 — but there's no turn to "end" yet, so this drops the per-turn framing.
if [ "$EVENT" = "SessionStart" ]; then
  printf -- '-- inject:routing --\nThis session uses the operation router. When a real task arrives — including a task pasted as your first message — run it as a deterministic operation: reply with a one-line acknowledgement plus exactly `OPERATION-PLAN: operation=<%s> tier=<1|2|3>`, then END THAT TURN (declare-and-wait). The Stop flow then drives it: prep -> GO (do the work) -> externalize -> chronicle. Trivial one-shot work needs no plan — just answer.\n(Tiers: 1 light · 2 moderate · 3 complex.)\n' "$OPS"
  exit 0
fi

ASK="ROUTING — CHOOSE YOUR ROUTING for this turn:
• Trivial (answerable in one shot)? Just answer — no plan line, no flow.
• Needs a deterministic operation? DECLARE AND WAIT: reply with a one-line acknowledgement plus exactly this line, and DO NOT start the task yet —
    OPERATION-PLAN: operation=<${OPS}> tier=<1|2|3>
  Pick the operation that fits the TASK TYPE and the tier by complexity (1 light · 2 moderate · 3 complex — truly one-shot work needs no plan, just answer). Then END YOUR TURN. The Stop flow runs: prep steps -> GO (you do the work) -> externalize -> chronicle.
• Tooling check (every turn): is the right toolset loaded for this task? If the operation menu is gated by equipped toolsets, make sure the matching one is active before you declare."
jq -nc --arg e "$EVENT" --arg c "$ASK" '{hookSpecificOutput:{hookEventName:$e, additionalContext:$c}}'
exit 0
