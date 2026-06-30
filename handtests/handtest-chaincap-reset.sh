#!/usr/bin/env bash
# Verify the two loop-safety mechanisms:
#   (1) inject-ask.sh resets .chain-depth on each real UserPromptSubmit (so the cap can't
#       accumulate across a session's life and permanently stall later declarations).
#   (2) route-from-plan.sh emits a GO when CHAIN-CAP trips, instead of leaving the model hung.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
INJECT="$HERE/../engine/inject-ask.sh"
ENGINE="$HERE/../engine/route-from-plan.sh"
bash -n "$INJECT" && echo "inject-ask syntax ok"
bash -n "$ENGINE" && echo "engine syntax ok"
echo ""

echo "== (1) inject-ask resets chain-depth on UPS =="
Q1="/tmp/.attn/rsettst1"; rm -rf "$Q1"; mkdir -p "$Q1"; printf '5' > "$Q1/.chain-depth"
echo "  before: .chain-depth=$(cat "$Q1/.chain-depth")"
printf '{"session_id":"rsettst1","transcript_path":"/x/rsettst1.jsonl"}' | bash "$INJECT" UserPromptSubmit >/dev/null 2>&1
if [ -f "$Q1/.chain-depth" ]; then echo "  after:  STILL $(cat "$Q1/.chain-depth") — RESET FAILED"; else echo "  after:  cleared (engine will read 0) — RESET OK"; fi
rm -rf "$Q1"

echo ""
echo "== (2) CHAIN-CAP now emits a GO (no hang) =="
Q2="/tmp/.attn/capdtst1"; rm -rf "$Q2"; mkdir -p "$Q2"; printf '6' > "$Q2/.chain-depth"   # at cap
OUT=$(printf '{"session_id":"capdtst1","stop_hook_active":true,"last_assistant_message":"On it. OPERATION-PLAN: operation=plan tier=2"}' | bash "$ENGINE")
echo "  served: $(printf '%s' "$OUT" | jq -r '.reason // "(RELEASE — STILL HANGS)"' 2>/dev/null | cut -c1-55)"
echo "  route.log: $(grep -oE 'CHAIN-CAP|ROUTE' "$Q2/route.log" 2>/dev/null | head -1)  <- expect CHAIN-CAP (cap tripped, not routed)"
rm -rf "$Q2"
