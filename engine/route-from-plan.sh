#!/usr/bin/env bash
# route-from-plan.sh — the all-Stop operation ENGINE, as a SINGLE Stop hook.
#
# The whole router is two moves:
#   ROUTE  — on an empty-queue Stop whose last_assistant_message carries an
#            "OPERATION-PLAN: operation=<x> tier=<n>" line, enqueue that operation's
#            forced-turn flow (PREPARE -> op prep steps -> GO -> [EXTERNALIZE -> CHRONICLE
#            -> COORDINATE -> PENDING-WORK for tier>=2]).
#   DRAIN  — on every Stop, deliver the next queued step as a forced turn (decision:block).
#
# Two harness facts this rests on:
#   (1) the Stop payload carries `last_assistant_message` — no transcript-read race.
#   (2) Stop hooks run concurrently, so route+drain MUST be ONE hook (no enqueue/drain split).
# Only the Stop family can force an extra turn; other events can only inject context.
#
# Loop-safety: routing immediately makes the queue non-empty, so the same
# last_assistant_message can never be routed twice. The PENDING-WORK tail-rail re-surfaces a
# deferred prompt as a fresh OPERATION-PLAN, which ROUTE reads on the next (now-empty) Stop —
# that is what lets one operation chain into another. A CHAIN-DEPTH cap (default 6) bounds a
# pathological A->B->A loop; inject-ask.sh resets it on each real user prompt.
#
# Fail-open everywhere: any miss => exit 0.
set -u
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ATTN_DIR="${ATTN_DIR:-$SELF_DIR}"                 # where attn-enqueue.sh lives
OPS_DIR="${OPS_DIR:-$SELF_DIR/../operations}"     # where the operation JSONs live
CHAIN_CAP="${CHAIN_CAP:-6}"
DBG="/tmp/attn-debug.log"; dbg(){ printf '%s  engine: %s\n' "$(date +%H:%M:%S 2>/dev/null)" "$*" >> "$DBG" 2>/dev/null; }
STDIN=$(cat 2>/dev/null || echo '{}')
SID=$(printf '%s' "$STDIN" | jq -r '.session_id // empty' 2>/dev/null)
[ -n "$SID" ] || SID=$(basename "$(printf '%s' "$STDIN" | jq -r '.transcript_path // empty')" .jsonl 2>/dev/null)
SHORT=${SID:0:8}; [ -n "$SHORT" ] || exit 0
Q="/tmp/.attn/$SHORT"; mkdir -p "$Q"; RLOG="$Q/route.log"

# ── ROUTE: empty queue + a declared plan (no stop_hook_active guard — that's the chain fix) ──
if [ -z "$(ls "$Q"/*.step 2>/dev/null)" ]; then
  LAM=$(printf '%s' "$STDIN" | jq -r '.last_assistant_message // empty' 2>/dev/null)
  PLAN=$(printf '%s' "$LAM" | grep -o 'OPERATION-PLAN:[^`]*' | head -1 | sed 's/OPERATION-PLAN:[[:space:]]*//; s/[[:space:]]*$//')
  if [ -n "$PLAN" ]; then
    DEPTH=$(cat "$Q/.chain-depth" 2>/dev/null); DEPTH=${DEPTH:-0}
    if [ "$DEPTH" -ge "$CHAIN_CAP" ] 2>/dev/null; then
      printf '%s  [Stop] CHAIN-CAP — depth=%s cap=%s, not routing [%s]\n' "$(date +%H:%M:%S 2>/dev/null)" "$DEPTH" "$CHAIN_CAP" "$PLAN" >> "$RLOG" 2>/dev/null
      dbg "CHAIN-CAP depth=$DEPTH plan=[$PLAN]"
      # Don't leave a declared-and-waited model hanging when the cap trips: give it ONE GO so it
      # proceeds (no further chaining). Same principle as the tier-1 GO fix — every declare-and-wait
      # path must yield at least a GO, or the model deadlocks.
      printf 'GO (forced step) — chain limit reached, so no further operations will be queued this turn. Go ahead and do the task you just declared now, then continue.' | ATTN_MODE=turn bash "$ATTN_DIR/attn-enqueue.sh" "$SHORT" 80 go -
    else
      OP=$(printf '%s' "$PLAN" | sed -n 's/.*operation=\([A-Za-z0-9_-]*\).*/\1/p'); OP=${OP:-base}
      TIER=$(printf '%s' "$PLAN" | sed -n 's/.*tier=\([0-9]\).*/\1/p'); TIER=${TIER:-2}
      OPF="$OPS_DIR/$OP.json"; [ -f "$OPF" ] || { OP=base; OPF="$OPS_DIR/base.json"; }
      if [ -f "$OPF" ]; then
        printf '%s' "$((DEPTH+1))" > "$Q/.chain-depth"
        dbg "ROUTE op=$OP tier=$TIER depth=$((DEPTH+1)) plan=[$PLAN]"
        printf '%s  [Stop] ROUTE — operation=%s tier=%s (depth %s)  plan=[%s]\n' "$(date +%H:%M:%S 2>/dev/null)" "$OP" "$TIER" "$((DEPTH+1))" "$PLAN" >> "$RLOG" 2>/dev/null
        # Universal PREPARE head-rail (order 00) — ALWAYS the first forced step of EVERY routed op,
        # before any operation-specific prep: equip the right tools, pull the context, set intent.
        printf 'PREPARE (first forced step — set yourself up to do this WELL before touching the work): (1) TOOLING — is the right toolset/context loaded for this task? Load it first if not. (2) CONTEXT — pull the context this job needs NOW (files, sources, references); do not work from cold memory. (3) INTENT — who would do this best, and what qualities will you bring as the best version of this? Scale it to the task: a line for light work, a real pass for heavy. Then continue.' | ATTN_MODE=turn bash "$ATTN_DIR/attn-enqueue.sh" "$SHORT" 0 prepare -
        i=0
        while IFS= read -r step; do
          [ -n "$step" ] || continue; i=$((i+1))
          nm=$(printf '%s' "$step" | jq -r '.name'); pr=$(printf '%s' "$step" | jq -r '.prompt')
          printf '%s' "$pr" | ATTN_MODE=turn bash "$ATTN_DIR/attn-enqueue.sh" "$SHORT" "$i" "$nm" -
        done < <(jq -c --arg t "$TIER" '.tiers[$t][]?' "$OPF" 2>/dev/null)
        # EVERY routed op gets a GO so declare-and-wait never hangs. A tier-1 / empty-flow
        # declaration would otherwise leave the model waiting for a forced step that never comes.
        # Externalize/chronicle/coordinate/pending stay tier>=2.
        printf 'GO (forced step) — prep is done. Now go ahead and do the actual task the user asked for: the rest of your turn. Then continue.' | ATTN_MODE=turn bash "$ATTN_DIR/attn-enqueue.sh" "$SHORT" 80 go -
        if [ "${TIER:-0}" -ge 2 ]; then
          printf 'EXTERNALIZE (forced step) — what is worth externalizing from what you just did? Files to save, links to update. Do it or note none. Then continue.' | ATTN_MODE=turn bash "$ATTN_DIR/attn-enqueue.sh" "$SHORT" 85 externalize -
          printf 'CHRONICLE (forced step) — write a short log entry for this work (what / why / what it means), then continue.' | ATTN_MODE=turn bash "$ATTN_DIR/attn-enqueue.sh" "$SHORT" 90 chronicle -
          # Coordinate tail-rail (self-gated): tell peers IF this is a multi-session wave.
          printf 'COORDINATE (forced step) — IF this session is part of a multi-session / parallel wave (coordinating with peer sessions): post your status to the shared coordination channel so waiting peers see it. If you are a solo session with no peers, say "solo — nothing to coordinate" and continue.' | ATTN_MODE=turn bash "$ATTN_DIR/attn-enqueue.sh" "$SHORT" 92 coordinate -
          # Tail-rail: re-surface any deferred prompt as a fresh declaration so the flow can chain.
          printf 'PENDING-WORK (final forced step) — did the user ask for anything you set aside while running this operation? If yes, declare its plan now: end your turn with exactly `OPERATION-PLAN: operation=<x> tier=<1|2|3>` and nothing else, so it routes next. If nothing was deferred, do NOT announce "no pending work" — instead give a brief 1-2 sentence synopsis of what you did, close the loop on the original ask, and continue the conversation naturally. (Just write that prose with no OPERATION-PLAN line, and the operation releases.)' | ATTN_MODE=turn bash "$ATTN_DIR/attn-enqueue.sh" "$SHORT" 95 pending-work -
        fi
      fi
    fi
  fi
fi

# ── DRAIN: deliver the next queued step as a forced turn (every firing) ──
NEXT=$(ls "$Q"/*.step 2>/dev/null | sort | head -1)
if [ -n "$NEXT" ]; then
  PR=$(jq -r '.prompt // empty' "$NEXT" 2>/dev/null)
  base=$(basename "$NEXT" .step)
  rm -f "$NEXT"
  printf '%s  [Stop] DRAIN→ %s\n' "$(date +%H:%M:%S 2>/dev/null)" "$base" >> "$RLOG" 2>/dev/null
  dbg "DRAIN $base"
  [ -n "$PR" ] && jq -nc --arg r "$PR" '{decision:"block", reason:$r}'
  exit 0
fi
dbg "release (queue empty)"
exit 0
