---
name: multi-review
version: 1.4.0
description: "Keywords: /multi-review, multi-model review, codex gemini, parallel code review, independent review, triage table, lane-specific findings, blind-spot detection, pre-fix audit. Run independent Codex + Gemini code review in parallel with strict no-cross-leak isolation, then synthesize findings into a single triage table that preserves disagreement (single-model catches = high-priority blind spots). Use when: reviewing auth, write-path, contract, or schema changes; getting a second opinion on a diff; the user asks for 'multi-review', '/multi-review', 'three-model review', 'independent review', or 'review with codex and gemini'. Includes mandatory pre-fix audit before patching any MATERIAL finding (cascade-detection rule prevents the 4-round implementation thrash on contract-level problems). NOT for typos, one-liners, single-lane probes, or 'ultrareview' (that's a separate cloud-billed product)."
---

# Multi-Model Review

## Purpose

To run the three-model review protocol from `~/.claude/rules/dispatch.md` end-to-end as one skill: stage the diff, dispatch Codex (security/executable lane) and Gemini (architecture/governance lane) in strict isolation, validate outputs, and synthesize findings into a single triage table that preserves disagreement instead of averaging it. The non-negotiable invariant: **no model sees another model's output before responding.** Convergence is suspect; disagreement is signal; lane-specific catches are the highest-value finding the protocol exists to produce.

## NEVER

Operational invariants. Detailed rationale + the G1-G16 catalog lives in `references/gotchas.md`; the pre-fix-audit reasoning lives in `references/pre-fix-audit.md`. This list is the runtime invariant only.

- **NEVER** let one lane's prompt mention the other reviewer's name, findings, or category.
- **NEVER** use `pgrep -f` or `ps -eo cmd | grep` as a waiter. Use `kill -0 "$!"` against captured PIDs. (See G13.)
- **NEVER** patch a MATERIAL finding without the Step 10 pre-fix audit.
- **NEVER** use `$(cat prompt.txt)` inline when the prompt contains backticks. Read into a shell variable first. (See G2.)
- **NEVER** skip `< /dev/null` on `codex exec`. (See G3.)
- **NEVER** dispatch Gemini in YOLO mode without the `( cd /tmp && gemini ... )` wrapper. (See G6.)
- **NEVER** average severity when reviewers disagree. Preserve both; pick the higher for the top-line.
- **NEVER** treat 100% convergence as high confidence — convergence is suspect.
- **NEVER** retry a failed lane without first reading `references/gotchas.md`.

## Core Rules

- Stage the diff before doing anything else; abort if empty.
- Generate one prompt per reviewer; the prompts must share only the raw diff and a category line, with **zero** lane-specific content cross-leaked.
- Dispatch Codex and Gemini in parallel from the same wait point; never sequentially.
- Use the `dispatch.sh` script for the actual dispatch — it codifies every empirical gotcha (Codex clobber trap, backtick guard, stdin hang, Gemini CWD contamination, sandbox file-access blocks, `pgrep` self-match in waiters). Do not reinvent the dispatch logic inline.
- Verify both output files are > 200 bytes before synthesis; on empty output, log a workaround entry and consult fallback paths.
- Run the post-run independence audit (grep checks) on the prompt files; demote findings to "single-model advisory" if any check fails.
- Synthesize per `references/synthesis-rules.md`: preserve every disagreement, mark single-model catches as HIGH-priority blind spots, never average severity.
- After every run, surface any workarounds the dispatcher applied as upstream-fix candidates for `dispatch.sh` itself — gotchas become permanent fixes, not session memory.
- **Reviewer findings are pointers, not fix-lists.** Before patching any MATERIAL row, run the Step 10 pre-fix audit (grep the assumption, read the full mount/call chain, list dependent fixtures). If the audit shows the issue is structural, route to canonical authority before iterating implementations.

## Required Behavior

### Step 1 — Stage the diff

`dispatch.sh` handles range parsing (default `HEAD~1..HEAD`, numeric shorthand, explicit sha ranges, `--files <paths>` for working-tree). Abort with a clear message if the diff is empty — there is nothing to review and dispatching wastes ~2 min per lane.

### Step 2 — Route to lane categories

Codex owns SECURITY + EXECUTABLE. Hunt: bypass paths, fail-open scenarios, signature/canonical-string edge cases, replay risks, cryptographic input handling (whitespace, Unicode boundaries, truncation), tests-that-don't-test-what-they-claim.

Gemini owns ARCHITECTURE + GOVERNANCE. Hunt: contract coherence, cross-component agreement, versioned-hash discipline for append-only records, rollout/contract-evolution safety, ADR-vs-shipped-code drift, test coverage of architectural invariants.

If the user supplies `--focus <category>`, append it as an additional concern to both lanes — never as a directive that biases one lane toward the other's territory.

### Step 3 — Compile per-reviewer prompts (independence-strict)

`dispatch.sh` writes two prompts: `codex-prompt-<ts>.txt` and `gemini-prompt-<ts>.txt`. Each prompt may contain only these four things — and nothing that references the other reviewer:

1. The raw diff (or a pointer to it on disk for Codex; inlined for Gemini, which is sandboxed)
2. The reviewer's assigned lane: its category **plus that lane's own hunt-list and output-format instructions**. The per-lane hunt bullets emitted by `dispatch.sh` (lines ~130–195) are part of this item, not a fifth — a lane is allowed to know what *it* is hunting for.
3. Its own unique output path
4. The independence-rule reminder

The invariant is **cross-leakage, not volume**: anything describing what the *other* reviewer found, looks for, or is assigned violates the protocol. A lane's own hunt-list is required; the other lane's is forbidden. See `references/independence-protocol.md` for the audit rule.

### Step 4 — Dispatch in parallel

`dispatch.sh` launches both reviewers as background processes from the same wait point and handles every empirical gotcha internally. Do NOT re-implement dispatch logic in this skill's body. **Do NOT load `references/gotchas.md` on the happy path** — it's only relevant when Step 5 detects empty output.

### Step 5 — Wait + empty-output check

`dispatch.sh` waits on both background PIDs and verifies each findings file is > 200 bytes. On empty output, it records the fallback in `/tmp/reviews/workarounds-<ts>.log`.

**MANDATORY — if any output is empty or a dispatch step fails, READ `references/gotchas.md` in full before retrying.** The failure is almost certainly already cataloged (G1–G16); blind retry re-spends ~15 min per lane on a known failure mode.

### Step 6 — Post-run audit (three checks, three labels — not one)

**MANDATORY — READ `references/independence-protocol.md` §"Auditing a Run" before running this step.** It defines three distinct checks (cross-leakage grep, parallel-launch heuristic, cross-reviewer file existence) and the **distinct label each maps to**. Do NOT collapse them under one "independence invariant violated" label — that conflation misleads downstream confidence handling (caught by Codex round-3 multi-review on this very skill).

Reserve `independence invariant violated` exclusively for cross-leakage. Parallelism heuristic failures get their own label; lane failures are handled at Step 5. The cross-leakage grep is a **minimum check**, not exhaustive — it catches literal name leaks but not paraphrased ones.

**Do NOT load `synthesis-rules.md` or `gotchas.md` here.**

### Step 7 — Synthesize into the triage table

Synthesis happens in this skill's main context (not a sub-agent) — it is the first and only point where both outputs coexist. **MANDATORY — READ `references/synthesis-rules.md` in full before producing the table.** The eight reconciliation rules, the output table schema, the calibration footer schema, and the worked example all live there. Apply them; do not re-derive.

### Step 8 — Surface workarounds for upstream fix (self-improving)

Read `/tmp/reviews/workarounds-<ts>.log`. If non-empty, surface each entry to the user with a concrete upstream-fix candidate. Offer to Edit `~/.claude/skills/multi-review/dispatch.sh` (and/or this SKILL.md) to codify the fix **before** returning the triage table.

Examples of workaround-to-fix patterns:
- "Backticks stripped from Codex prompt" → investigate why the prompt template emitted them; should the generator strip at source?
- "Gemini sandbox blocked file write; fell back to stdout" → consider always-inlining source for Gemini; remove the `~/.gemini/tmp/` write path.
- "Codex stdout fallback used" → re-check whether `--output-last-message` is being clobbered by a tool-write in the prompt.

The whole point of this step: gotchas discovered in production become permanent fixes in the script, not session-only memory.

### Step 9 — Persist the triage artifact

Save to `/tmp/reviews/triage-<ts>.md`. This skill does NOT modify code — fix application is Step 10's pre-fix-audit + a separate fix-commit step.

### Step 10 — Pre-fix audit (mandatory before any patch lands)

**Reviewer findings are pointers, not fix-lists.** **MANDATORY — READ `references/pre-fix-audit.md` in full before patching any MATERIAL finding.**

## Trigger Conditions

**Fire when the user says:**

- "multi-review"
- "/multi-review"
- "three-model review"
- "second opinion on this"
- "review with codex and gemini"
- "independent review"
- "run multi-model review on HEAD"
- "review my last N commits"

**Do NOT fire when:**

- The diff is a single typo, rename, or one-line config tweak — overkill.
- The user wants only Claude review — defer to `/review`, `/code-review`, or `code-review:code-review`.
- The user says **"ultrareview"** — that's a separate cloud-billed multi-agent product, NOT this local 3-model variant. Do not invoke `/multi-review` as a substitute.
- The diff is empty or no working changes exist — abort with a message instead of running.
- The user is editing an existing SKILL.md, debugging a broken skill, or asking conceptually how multi-model review works.
- The request is a single-lane probe (security-only or architecture-only) — defer to `/security-review` or `/code-review`. Run this skill only when both lanes add value.

## Success Criteria

- Two independent reviewer outputs land in `/tmp/reviews/`, both > 200 bytes, both written within seconds of each other (parallel, not sequential).
- The post-run independence audit passes — neither prompt mentions the other reviewer.
- A triage table is produced with rows tagged `codex`, `gemini`, or `both`; severity disagreements are preserved; single-model catches are flagged as HIGH-priority blind spots.
- The calibration footer reports material counts and the stopping-criterion signal.
- Any workaround the dispatcher applied is surfaced before the triage table is returned, with an explicit offer to patch `dispatch.sh` upstream.

## Edge Cases

**One reviewer fails completely (network, sandbox, timeout)**
Proceed with single-lane review. Tag the run output as `single-model advisory — second lane failed (<codex|gemini>: <reason>)`. Set the calibration footer's `Single-lane failure flag` to the failed lane name. **This is NOT an independence violation** — independence violations are cross-leakage caught by the Step 6 grep audit; a lane failure is a dispatch problem with degraded coverage. Conflating them misleads downstream confidence handling. Do NOT retry the failed lane without first reading the workarounds log — the failure may already be a known one.

**100% convergence (every finding flagged by both)**
Prepend a meta-finding to the triage: "Suspicious convergence — every finding was flagged by both lanes. The prompt likely led both reviewers. Sample 1–2 findings against live source before accepting any."

**Diff exceeds either model's context window**
Partition by file, run multiple rounds, synthesize across rounds. Each round still runs independently per round. Do NOT merge mid-round.

**User wants to review uncommitted work**
Use `--files <paths>` mode: runs `git diff -- <paths>` against the working tree. Document the working-tree state in the triage so reproducibility is not lost.

**A finding cites a line that does not exist**
Drop it; append the dropped row to `/tmp/reviews/dropped-<ts>.txt` with reason. Hallucinated line numbers are common when a reviewer reasons from a partial diff.

**Cross-correction ("Gemini says X was already fixed")**
Only credit the correction if Gemini quoted post-fix code. A correction not grounded in independent source-reading is just disagreement, not correction — preserve the original finding with a note.

**The user has already run multi-review and asks for round N+1**
This skill is idempotent across rounds — each invocation gets a new timestamp. Report the prior round's calibration alongside the new one. The stopping criterion is "two consecutive rounds with zero material findings" per `~/.claude/rules/dispatch.md`; the skill reports the signal but does not auto-stop. That call is the user's.

**Trigger surface overlap with `/code-review` or `/security-review`**
Single-lane skills are cheaper and should be preferred when only one lane adds value. Multi-review is for cases where the disagreement *between* lanes is the signal — typically auth, write-path, contract, or schema work.

## Additional Resources

- `dispatch.sh` — parallel-dispatch implementation; load when editing the dispatcher per Step 8.
- `references/independence-protocol.md` — load before Step 6 audit.
- `references/synthesis-rules.md` — load before Step 7 synthesis.
- `references/gotchas.md` — load on dispatch failure only (Step 5 directive).
- `references/pre-fix-audit.md` — load before patching any MATERIAL finding (Step 10 directive).

**Sibling skills:** `/security-review` (single-lane security), `/code-review` (single-lane Claude), `pel-compiler` (prompt generation), `/whats-next` (handoff doc).
