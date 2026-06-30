# Operation Router — making an LLM agent follow a deterministic flow, but only when it's worth it

A small, dependency-light pattern for Claude Code (or any agent harness with the same two hook
events): let the model decide *whether* a turn deserves a careful multi-step process, and when it
does, force that process deterministically — ground, verify, externalize — without the model being
able to skip a step in a moment of momentum.

> **Prefer a visual walkthrough?** Open [`index.html`](index.html) — a single self-contained page
> that explains the whole pattern with a flow diagram (or serve it via GitHub Pages).

> **Honest framing:** this is a working pattern extracted from a personal Claude Code setup, not a
> packaged product. It's ~250 lines of bash and seven small JSON files. It works and it's tested,
> but you should read it before you wire it into your own system. Everything runs on plain `bash`
> and `jq`.

---

## The problem

An LLM agent is probabilistic. On an easy question it should just answer. On a hard task — a real
code change, a piece of research, a message that must not contain a fabrication — you want it to do
the boring, reliable things first: read the relevant files, verify the edit actually runs, save what
matters, log what happened. But "remember to verify" as a system-prompt instruction is exactly the
kind of thing a model drops under momentum. Soft reminders get ignored; hard-coding a process for
*every* turn makes trivial questions slow and expensive.

The router splits the decision from the execution. **The model decides (probabilistically) whether a
turn warrants a process. The harness executes that process (deterministically) once chosen.** Easy
turns stay free; earned turns get a real flow that can't be skipped.

---

## The mechanism — declare-and-wait, then Stop route+drain

Two hooks, two moves.

**1. The routing ask (on every user prompt).** A `UserPromptSubmit` hook injects a short prompt:
*trivial → just answer; non-trivial → declare an operation and end your turn.* To declare, the model
emits one line and stops:

```
OPERATION-PLAN: operation=code tier=2
```

It does **not** start the work. That's the "declare-and-wait."

**2. Route + drain (on every Stop).** A `Stop` hook reads the model's last message. If it finds an
`OPERATION-PLAN:` line and the step-queue is empty, it **routes**: it looks up that operation's JSON,
and enqueues a sequence of forced-turn "steps" — small prompts the model must answer one at a time.
On every Stop after that, the hook **drains** one step: it returns `{"decision":"block","reason":"…"}`,
which forces the model to take another turn answering that step's prompt. When the queue empties, the
hook returns nothing and the turn really ends.

The result: probabilistic decide, deterministic follow. The model chose to run `code tier=2`; the
harness now walks it through prepare → verify-edit → go → externalize → chronicle → coordinate →
pending-work, and it cannot stop early.

---

## The two harness facts it rests on

This pattern is only safe because of two specifics of the Stop-hook contract:

1. **The Stop payload carries the model's last message** (`last_assistant_message`). The router reads
   the `OPERATION-PLAN:` declaration straight from the hook's stdin — there is no race against a
   transcript file still being written.
2. **Multiple Stop hooks run concurrently.** That means route and drain **must be the same hook** —
   if enqueue and drain were two hooks, they'd race over the queue. `route-from-plan.sh` does both in
   one process, in one pass.

Only the Stop family of events can *force* an additional turn. Other events (like `UserPromptSubmit`)
can only *inject context*. That's why the ask is an inject and the engine is a Stop hook.

---

## The flow

Every routed operation is wrapped in a universal scaffold. Tier 1 is trivial (just a GO so the model
proceeds); tiers 2 and 3 add the operation's own prep steps and the externalization tail.

```
        OPERATION-PLAN: operation=X tier=N   (model declares, ends turn)
                         │
   ┌─────────────────────▼──────────────────────────────────────────────┐
   │  00 PREPARE        load tooling/context, set intent (always first)   │
   │  01..  <op prep>   the operation's own forced steps (from X.json)    │
   │  80 GO             do the actual work                                 │
   │  85 EXTERNALIZE    save files / update links            ┐            │
   │  90 CHRONICLE      log what / why / what it means        │ tier ≥ 2  │
   │  92 COORDINATE     tell peers, if multi-session          │            │
   │  95 PENDING-WORK   deferred request? re-declare it here  ┘            │
   └──────────────────────────────────────────────────────────────────────┘
                         │
              queue empty + no new plan → release (turn really ends)
```

Each step is one forced turn. `PENDING-WORK` is what lets one operation **chain** into another (see
loop-safety below).

---

## The operation schema

An operation is one JSON file in `operations/`. The engine reads `operations/<declared>.json` only
when that operation is declared — so adding operations costs nothing until used.

```jsonc
{
  "operation": "code",
  "description": "What this operation is for; what its oracle (deterministic check) is.",
  "loadouts": ["backend-service", "frontend-build"],   // see Loadout binding; ["*"] = always offered
  "oracle": "test | typecheck | lint",                 // a hint: the check the verify step should run
  "tiers": {
    "1": [],                                            // trivial — no prep, just a GO
    "2": [ { "name": "verify-edit", "prompt": "VERIFY-EDIT (forced step) — …" } ],
    "3": [ { "name": "ground", "prompt": "…" },
           { "name": "verify-edit", "prompt": "…" },
           { "name": "oracle-test", "prompt": "…" } ]
  }
}
```

`tiers["2"]` / `["3"]` list **only the operation-specific prep steps**. The engine appends the
universal `GO → EXTERNALIZE → CHRONICLE → COORDINATE → PENDING-WORK` rails for tier ≥ 2 automatically.
Tier 1 means "trivial" and gets just a single GO.

Seven operations ship as examples: **base** (the default ground-first flow), **code**, **debug**,
**research**, **legal** (verbatim-source oracle), **outreach** (ground-recipient → voice → honesty),
and **plan** (decompose → premortem). They're examples — edit them, delete them, write your own. The
key idea is that *each operation is a different deterministic check tuned to its kind of work*: code's
oracle is "run it," debug's is "the reproduction goes red→green," research's is "corroborate across
sources," legal's is "quote the statute verbatim."

---

## Loadout binding (optional)

Each operation declares which **loadouts** (toolsets / contexts you equip per task) expose it. The
idea is a menu that grows with terrain: when you're doing backend work, `code` and `debug` are
offered; when you're planning, `plan` and `research` are. `["*"]` means always offered (that's what
`base` uses). The engine itself doesn't require loadouts — the shipped `inject-ask.sh` simply lists
every operation in `operations/`. The `loadouts` field is there so you can layer a gated menu on top
if your setup has the concept; if it doesn't, ignore the field.

---

## Loop-safety

A forced-turn engine that can chain operations needs to be guaranteed to terminate. Two mechanisms:

- **Queue-emptiness is the routing gate.** Routing immediately makes the queue non-empty, so the same
  message can never be routed twice. The `PENDING-WORK` step is the *only* step that asks the model to
  emit a new `OPERATION-PLAN:`, and it's always last — so a second operation is read exactly when the
  queue is about to empty, which is precisely when routing it is correct. No new plan → no enqueue →
  the turn releases. The chain self-terminates the same way the top-level router does.
- **A chain-depth cap (default 6).** Belt-and-suspenders against a pathological A→B→A→B chain. Each
  route increments `/tmp/.attn/<id>/.chain-depth`; above the cap the engine logs `CHAIN-CAP` and
  serves one final GO (never a silent drop, never a hang). `inject-ask.sh` resets the counter on every
  real user prompt, so a fresh turn restarts the budget.

A subtle but important detail baked in: **every declare-and-wait path yields at least a GO.** A tier-1
declaration, or a capped chain, still gets a single GO step — otherwise the model would sit waiting
for a forced turn that never comes. That deadlock is exactly what the validator checks for.

---

## The validator (the anti-stall invariant)

`validate-operations.sh` is the gate to run after editing any operation. It does two things:

1. **Structure lint** — valid JSON, required fields, every tier step has a `name` and `prompt`.
2. **Engine invariant** — it actually drives `route-from-plan.sh` against every operation × tier
   {1,2,3} *and* the chain-cap case, and asserts the engine **always serves a forced step** and never
   dead-releases. This is the real check: a declare-and-wait path that yields no forced step would
   hang the model, and this catches that class of bug deterministically.

```
$ bash validate-operations.sh
PASS [base] structure ok · serves a forced step at every tier + cap
PASS [code] structure ok · serves a forced step at every tier + cap
...
ALL OPERATIONS VALID
```

---

## Run the demo

No live harness needed — the handtests feed the engine synthetic Stop payloads and show the queue
evolving:

```bash
bash validate-operations.sh             # all 7 operations valid + the anti-stall invariant
bash handtests/handtest-chaining.sh     # route → drain a whole flow → chain into a 2nd op → release
bash handtests/handtest-tier1fix.sh     # tier-1 yields a GO (no deadlock); tier-2 keeps the full tail
bash handtests/handtest-chaincap-reset.sh   # chain-depth reset on UPS; CHAIN-CAP serves a GO not a hang
```

`handtest-chaining.sh` prints the `route.log` at the end — that log (`/tmp/.attn/<id>/route.log`) is
the audit surface; `tail -f` it in a second pane to watch the orchestration live, out of the model's
context.

Requirements: `bash` and `jq`. (On macOS the system bash is 3.2; these scripts use
`#!/usr/bin/env bash` and avoid bash-4 features, so stock macOS is fine.)

---

## Install (into a Claude Code setup)

1. Copy `engine/*.sh` to `$HOME/.claude/scripts/` and `operations/*.json` to `$HOME/.claude/operations/`.
2. `chmod +x $HOME/.claude/scripts/{route-from-plan,attn-enqueue,inject-ask}.sh`.
3. Merge `settings.snippet.json`'s two hooks into `$HOME/.claude/settings.json` (they're additive).
4. Restart the session (or reload hooks) so the new hooks load.
5. Keep `tail -f /tmp/.attn/*/route.log` in a second pane and drive a trivial prompt (no flow), then a
   real build/research prompt (watch it declare and the flow drain).

The engine resolves its sibling paths automatically (`operations/` next to `engine/`), so it runs both
from inside this repo and from `$HOME/.claude/` once installed.

---

## Files

```
index.html                   a self-contained visual explainer of the whole pattern
engine/route-from-plan.sh    the engine — one Stop hook, route + drain
engine/attn-enqueue.sh       the enqueue API — writes one ordered step file
engine/inject-ask.sh         the routing ask — UserPromptSubmit inject + chain-depth reset
operations/*.json            7 example operations (base, code, debug, research, legal, outreach, plan)
validate-operations.sh       structure lint + the anti-stall engine invariant
handtests/*.sh               runnable proofs on synthetic payloads (no harness needed)
settings.snippet.json        the two-hook wiring to merge into settings.json
```
