# Synthesis Rules — Reconciling Independent Findings

Synthesis is Step 7 of `multi-review` — the only step where Codex's and Gemini's outputs coexist. The job is to merge them into one ranked list (the triage table) **without erasing the disagreements that justify multi-model in the first place**.

## Output Schema

```json
[
  {
    "id": "F001",
    "file": "src/auth.ts",
    "lines": "45-58",
    "severity": "high" | "medium" | "low",
    "source": "codex" | "gemini" | "both",
    "category": "auth-bypass",
    "issue": "<one-paragraph description, exact lines quoted>",
    "fix": "<concrete suggested change>",
    "confidence": "high" | "medium" | "low",
    "notes": "<disagreement, blind-spot flag, or convergence-suspicion note>"
  }
]
```

## Reconciliation Rules

### Rule 1 — Match findings by file:line range, not text similarity

Two findings are "the same" only if they cite overlapping lines in the same file. Two findings about the same conceptual issue but at different lines are **two findings**, not one — they may be revealing two instances of the bug.

### Rule 2 — Both models agree → ship, but mark confidence as MEDIUM

Convergence is suspicious. Models often agree because the prompt led them, not because the bug is obvious. Mark `source: both`, `confidence: medium`, and add a note: "Both models flagged — verify against live source before accepting widely."

The exception: if the bug is a textbook OWASP/data-loss pattern with a clear quoted line, agreement is genuine signal. Mark `confidence: high`.

### Rule 3 — Single-model catch → HIGH PRIORITY blind spot

The whole point of multi-model is asymmetric coverage. A finding only one model caught is the most valuable kind. Mark `source: codex` or `source: gemini`, `confidence: high`, and note: "Only [model] caught this — likely a real blind spot in the other model. Investigate before dismissing."

Do **not** dismiss a finding because the other model "didn't see it." That's silence, not disagreement.

### Rule 4 — Disagreement on severity → preserve both, do not average

If Codex says "high" and Gemini says "low" for the same finding, output:
```
severity: high
notes: "Codex: high. Gemini: low. Disagreement preserved — investigate before downgrading. Read live source if needed."
```

Pick the higher severity for the top-line `severity` field — false positives at high severity are cheaper than false negatives at low severity. The user's gate is the place to downgrade if warranted.

### Rule 5 — Cross-correction is not free

If Codex says "X is buggy" and Gemini says "X has been fixed since the last review," do **not** automatically credit Gemini's correction. Check: did Gemini independently read the live source? If yes (it cited the post-fix lines), credit and drop the Codex finding with note. If no (Gemini just disagreed without quoting), preserve the Codex finding and add: "Gemini disagreed but did not cite post-fix code; treat as unresolved."

### Rule 6 — Drop findings that fail line existence check

If a finding cites `auth.ts:120` but `auth.ts` only has 80 lines, drop it. Log to `dropped.txt` with reason. This catches hallucinated references.

### Rule 7 — Order by severity, then by source-asymmetry, then by file

Sort the final list:
1. Severity (high → medium → low)
2. Within same severity: single-model catches first (high-asymmetry), then both-models (likely-led)
3. Within same severity+asymmetry: by file path alphabetically

This puts the most-likely-real, most-urgent findings at the top of the user's gate.

### Rule 8 — When all findings converge, surface the suspicion

If 100% of findings are `source: both`, prepend a synthesis-level note to the output:
> "Suspicious convergence: every finding was flagged by both models. This usually indicates the prompt led both reviewers down the same track. Sample 1–2 findings against live source before accepting any of them."

This is a meta-finding about the run itself, not about the code.

## What Synthesis Must NOT Do

- **Average severity numerically** — high + low ≠ medium. Disagreement is information, not noise.
- **Drop a finding because the other model didn't catch it** — silence is not contradiction.
- **Rewrite finding text to "harmonize"** — preserve each model's exact wording. The user benefits from seeing how each model framed the issue.
- **Re-dispatch a model to "ask its opinion"** — that's a separate review pass. Use the original outputs only.
- **Fabricate cross-references** — never write "Gemini agrees" unless Gemini's output literally says so about that finding.

## Calibration Footer Schema

Every triage table MUST end with a calibration footer that captures the meta-shape of the run. The footer is what enables the stopping-criterion check across rounds and the blind-spot signal calculation.

Exact format:

```
## Calibration

- Codex material findings: <N>
- Gemini material findings: <M>
- Convergent findings (both lanes, same file:line region): <K>
- Lane-specific catches (one lane only): <L>            ← blind-spot signal
- Suspicious convergence flag: <yes|no>                  (yes if K == max(N,M) and L == 0 — see "Worked Example" below)
- Single-lane failure flag: <none|codex|gemini>          (which lane, if any, failed dispatch — distinct from cross-leakage)
- Independence audit: <pass|violated:<reason>>           (Step 6 grep result; "violated" means cross-leakage, not lane failure)
- Workarounds applied this run: <comma-separated list or "none">
- Stopping signal: <yes|no>                              (yes if both N == 0 AND M == 0 AND prior round was also material-zero)
```

Rules:
- **`Lane-specific catches`** must include the count regardless of severity — single-model catches are the protocol's highest-signal finding.
- **`Single-lane failure flag`** is distinct from `Independence audit: violated`. A timeout, sandbox failure, or empty-output is a lane failure (degrades to single-model advisory). A cross-leak detected by Step 6 grep is an independence violation. Conflating them misleads downstream confidence handling.
- **`Stopping signal: yes`** requires comparing against the previous round's calibration footer — the skill does not auto-stop; it surfaces the signal.

## Worked Example

Codex finds:
- `auth.ts:45-58` — auth bypass via missing HMAC verify, severity high
- `sync.go:120-130` — race condition on shared map, severity medium

Gemini finds:
- `auth.ts:45-58` — token shape check accepts forged tokens, severity high
- `sync.go:200-215` — goroutine leak on panic, severity high

Synthesis output:
1. **F001** | auth.ts:45-58 | severity: high | source: both | confidence: medium | issue: auth bypass — Codex framed as "missing HMAC", Gemini framed as "shape check accepts forged"; same lines, same root cause | note: convergence — verify
2. **F002** | sync.go:200-215 | severity: high | source: gemini | confidence: high | note: blind-spot — only Gemini caught the goroutine leak
3. **F003** | sync.go:120-130 | severity: medium | source: codex | confidence: high | note: blind-spot — only Codex caught the race

The single-model catches (F002, F003) sit above any low-severity converged findings. The user sees the asymmetric coverage that justified the multi-model spend.
