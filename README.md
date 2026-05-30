# Multi-Model Review — Claude Code Skill

Run independent Codex + Gemini code review in parallel with strict no-cross-leak isolation, then synthesize findings into a single triage table that preserves disagreement. Built around the principle that **single-model catches are the highest-signal finding** the protocol exists to produce.

## What It Does

Stages a diff, dispatches Codex (security/executable lane) and Gemini (architecture/governance lane) in parallel from the same wait point, audits independence post-run, synthesizes findings into a triage table where lane-specific catches are flagged as HIGH-priority blind spots, and gates any fix application behind a mandatory pre-fix audit.

| Capability | What it catches |
|------------|-----------------|
| **Independence-strict dispatch** | Prevents prompt cross-leakage that turns 3 models into amplified consensus |
| **Lane-specific synthesis** | Surfaces blind spots only one reviewer caught — the asymmetric signal |
| **Pre-fix audit (Step 10)** | Stops the 4-round implementation cascade when a finding is contract-level not implementation-level |
| **Cascade-detection rule** | Triggers escalation to canonical authority when 3+ rounds catch variants of the same issue |
| **Self-improving dispatcher** | Workarounds applied at runtime become permanent `dispatch.sh` fixes |

## Install

```bash
# As a project skill
git clone https://github.com/ccwriter369-beep/claude-skill-multi-review.git ~/.claude/skills/multi-review

# Or via the marketplaces
npx claude-skills add https://github.com/ccwriter369-beep/claude-skill-multi-review
```

Requires `codex` and `gemini` CLIs on PATH.

## Usage

```
/multi-review                    # default HEAD~1..HEAD
/multi-review 3                  # last 3 commits (HEAD~3..HEAD)
/multi-review <sha>..<sha>       # explicit range
/multi-review --files src/x.ts   # working-tree diff against named files
```

## When to Use It

- Reviewing auth, write-path, contract, or schema changes — anywhere lane disagreement is the signal
- Getting a second opinion on a non-trivial diff before merge
- Any change where "all reviewers agree" would be suspicious (because the prompt may be leading them)

**Not for**: typos, one-liners, single-lane probes (use `/code-review` or `/security-review`), or the cloud-billed `ultrareview` product (that's a separate tool).

## Why Two Models Instead of One

A single reviewer is a single perspective. Three reviewers with shared findings give you amplified consensus — strictly worse than one reviewer, because it costs 3× and feels more confident.

The protocol's only value is **disagreement**:
- Single-model catches → genuine blind spots one lane caught
- Severity disagreements → real ambiguity worth investigating
- 100% convergence → suspect (the prompt likely led both reviewers)

The skill's NEVER list, independence audit, and synthesis rules all exist to preserve disagreement against the natural tendency to compress findings into consensus.

## The Pre-Fix Audit (Step 10)

Reviewer findings are **pointers to a class of issue**, not fix-lists. Before applying any fix on a MATERIAL row:

1. **Grep the assumption** across the codebase — variants almost always exist
2. **Read the full mount chain / call chain** end-to-end — middleware composition incompatibilities only surface in context
3. **List dependent test fixtures** — boot-time invariants cascade through every test that touches the affected env
4. **Identify contract vs implementation** — if the issue is structural, escalate to canonical authority rather than iterating implementations

This single rule prevents the most common waste pattern: a 4-round multi-review cascade where each round catches a variant of the same conceptual issue, costing ~2 hours of churn that one thorough first round would have caught.

See [`references/pre-fix-audit.md`](references/pre-fix-audit.md) for the worked example.

## Repository Structure

```
.
├── SKILL.md                                 # skill workflow (10 steps + triggers + edge cases)
├── dispatch.sh                              # parallel-dispatch implementation (every gotcha baked in)
├── references/
│   ├── independence-protocol.md             # the non-negotiable rule + 3-checks/3-labels audit
│   ├── synthesis-rules.md                   # 8 reconciliation rules + calibration footer schema
│   ├── gotchas.md                           # Codex/Gemini empirical catalog (G1–G16)
│   └── pre-fix-audit.md                     # Step 10 protocol + worked example
├── README.md
├── LICENSE
└── .gitignore
```

## Self-Validation

This skill was calibrated against the skill-judge rubric using its own multi-model dispatch (4 rounds of Codex evaluation, ending at **109/120 Grade A, 90.8%**). The pre-fix-audit lesson itself was earned during that calibration when round-3 and round-4 evaluations both caught variants of the same conceptual issue I'd partially fixed.

The skill-judge rubric is at https://github.com/sickn33/antigravity-awesome-skills/blob/main/skills/skill-judge/SKILL.md.

## License

MIT
