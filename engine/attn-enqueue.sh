#!/usr/bin/env bash
# attn-enqueue.sh — the enqueue API. Any event hook calls this to REQUEST one ordered
# forced-turn step. It writes a typed step file to /tmp/.attn/<short>/NN-<name>.step and exits.
# It CANNOT force a turn itself (only the Stop family can) — the Stop drainer (route-from-plan.sh)
# delivers it.
#
# Usage:  attn-enqueue.sh <short> <order> <name> <prompt-file|->
#   env ATTN_MODE=turn|inject   (default turn; inject-mode steps are NOT queued — the caller
#                                injects them as additionalContext at the originating event)
#   env ATTN_COMPLETION="<shell test>"  optional advance-gate (drainer skips step if it passes)
#
# Step file is JSON so each step is a typed, deterministically-removable span:
#   {"order":N,"name":"...","mode":"turn","prompt":"...","completion":""}
# Fail-open: any miss => exit 0, nothing enqueued.
set -u
SHORT="${1:-}"; ORDER="${2:-}"; NAME="${3:-}"; PROMPT_SRC="${4:--}"
[ -n "$SHORT" ] && [ -n "$ORDER" ] && [ -n "$NAME" ] || exit 0
MODE="${ATTN_MODE:-turn}"
[ "$MODE" = "turn" ] || exit 0            # inject steps are delivered by the caller, never queued
if [ "$PROMPT_SRC" = "-" ]; then PROMPT=$(cat 2>/dev/null); else PROMPT=$(cat "$PROMPT_SRC" 2>/dev/null); fi
[ -n "$PROMPT" ] || exit 0
Q="/tmp/.attn/$SHORT"; mkdir -p "$Q" || exit 0
OO=$(printf '%02d' "$ORDER" 2>/dev/null) || OO="$ORDER"
F="$Q/${OO}-${NAME}.step"
jq -nc --argjson o "$ORDER" --arg n "$NAME" --arg p "$PROMPT" --arg c "${ATTN_COMPLETION:-}" \
   '{order:$o,name:$n,mode:"turn",prompt:$p,completion:$c}' > "$F" 2>/dev/null \
 || jq -n --arg o "$ORDER" --arg n "$NAME" --arg p "$PROMPT" --arg c "${ATTN_COMPLETION:-}" \
   '{order:($o|tonumber),name:$n,mode:"turn",prompt:$p,completion:$c}' > "$F"
exit 0
