# Independence Protocol — The Non-Negotiable Rule

The whole reason for running 3 models is to get **independent signal**. If models share findings before responding, you get amplified consensus instead of independent observations — strictly worse than a single model, because it costs 3x and feels more confident.

## The Rule

**No model receives any of these before responding:**
- Another model's output (raw or summarized)
- A pre-written fix or suggested approach
- The orchestrator's own preliminary findings
- A "do you agree with this?" framing
- Even a paraphrase of "what to look for" derived from another model's run

Each model receives only:
1. The raw source file(s) — exact bytes, no commentary
2. A bug category to hunt (e.g. "find data-loss bugs")
3. Its own output file path

That's it. Nothing else.

## Why It Matters

- **All-three-agree** is suspicious — likely the prompt led them. Treat as lower-confidence.
- **One model catches it, others miss it** — high-priority blind spot. This is where multi-model wins.
- **Models disagree on severity** — investigate the disagreement, do not average.
- **One model "corrects" another** — only meaningful if the corrector read live source independently. A corrector reading model A's output cannot correct it; it can only echo or invert it.

## How It Gets Violated by Accident

Watch for these patterns — they look harmless but break independence:

1. **"Here's what I found, please verify."** — anchors the reviewer.
2. **A shared system prompt that summarizes prior findings.** — same problem; the summary is leakage.
3. **Sequential dispatch where model B's prompt was constructed after seeing model A's output, even just for length-trimming.**
4. **Retry logic that includes the *other model's* validation feedback.** Retries must include only the *retried model's own* prior attempt and the validation error — never the other model's anything.
5. **Synthesis that asks one model to "rate confidence in" another model's finding.** This is a separate review pass, not synthesis — and it must run with the original raw source, not the original finding.
6. **Compile-once, dispatch-twice with shared context.** If `/pel-compile` is invoked once and the compiled prompt is used for both targets, that's fine *only if* the compiled prompt contains zero references to "what the other model thought." Always compile per-target.
7. **Showing the user model A's findings while model B is still running.** If the user sees A's findings and adjusts the run before B finishes, B was effectively biased through the user.

## How to Enforce in This Skill

- **Step 3 (compile prompts):** `dispatch.sh` writes the two prompts from separate heredoc blocks. Each block contains only the diff (or pointer to it for Codex), the lane category, the output path, and the independence-rule reminder. Neither block references the other reviewer's existence.
- **Step 4 (dispatch in parallel):** both reviewers launch from the same wait point as background processes. Neither prompt file contains the other reviewer's name — audited via the grep checks below.
- **Step 5 (wait + empty-output check):** retries on empty output use only the *retried reviewer's* prior context — never the other reviewer's output, even if that lane already finished.
- **Step 7 (synthesize):** runs only AFTER both outputs land and the audit checks pass. Synthesis is the *first* point in the pipeline where both outputs coexist.

## Auditing a Run — three distinct checks, three distinct labels

The post-run audit performs three checks that look related but are NOT the same defect class. Round-3 multi-review caught us conflating them under one "independence invariant violated" label, which misleads downstream confidence handling. The fix: each check maps to its own label.

### Check 1 — Cross-leakage grep (the real independence audit)

```bash
grep -i "gemini" /tmp/reviews/codex-prompt-*.txt && echo "VIOLATION"
grep -i "codex" /tmp/reviews/gemini-prompt-*.txt && echo "VIOLATION"
```

**Limit**: this is a **minimum check**. Literal name grep catches obvious leakage but does NOT catch paraphrased leakage like "the other reviewer already flagged X." A run that passes this grep is *necessary but not sufficient* for true independence. Do not overclaim it as an exact audit.

- Failure label: **`independence invariant violated — cross-leakage in <prompt>`**
- Confidence demotion: full single-model advisory (the other lane's output is contaminated)
- Action: investigate the prompt template; the cross-leak is a process bug, not a dispatch bug.

### Check 2 — Parallel-launch heuristic (NOT an independence check)

```bash
stat -c "%n %Y" /tmp/reviews/codex-*.md /tmp/reviews/gemini-*.md
```

**Limit**: end-of-run mtimes drift even on a healthy parallel launch (one lane can legitimately finish materially later than the other). Treat as a sanity heuristic, not proof.

- "Failure" label: **`parallelism unclear — verify launch logs`** (NOT an independence violation)
- Confidence demotion: none from this check alone; investigate to confirm both lanes launched from the same wait point.
- Action: read `dispatch.sh` logs to confirm both background launches happened before any wait.

### Check 3 — Cross-reviewer file existence (defensive)

Verify no file under `/tmp/reviews/` other than `triage-<ts>.md` references both reviewers.

- Failure label: same as Check 1 (cross-leakage)
- Action: identify and quarantine the file; it's evidence of pipeline drift.

### Label summary

| Defect | Label | Source |
|--------|-------|--------|
| Cross-leakage detected by grep | `independence invariant violated — cross-leakage in <X>` | Check 1, Check 3 |
| Parallelism heuristic looks off | `parallelism unclear — verify launch logs` | Check 2 |
| One lane failed dispatch (timeout, sandbox, empty output) | `single-model advisory — second lane failed (<lane>: <reason>)` | Step 5 of the skill (NOT Step 6) |

Reserve `independence invariant violated` exclusively for cross-leakage. Lane failure and timing heuristics are distinct concepts with distinct confidence implications.

## When Independence Doesn't Apply

Two cases where this protocol intentionally relaxes:

1. **Synthesis (Step 7 of the skill)** — by definition merges both outputs. The synthesizer is Claude in the skill's main context and uses no external model dispatch.
2. **User-facing triage** — the user sees findings from both reviewers together. That's expected; the user is not a reviewer at this point, only a decision-maker.

Everything else: independence is absolute.
