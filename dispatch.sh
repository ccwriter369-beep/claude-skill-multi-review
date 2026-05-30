#!/bin/bash
# multi-review dispatcher
# Codifies every multi-model review gotcha discovered through 30+ sessions
# of dispatching Codex + Gemini against EpAIch security commits.
#
# Gotchas baked in:
#   - Codex --output-last-message clobber trap (separate paths)
#   - Codex backtick shell-expansion trap (pre-dispatch check)
#   - Codex stdin hang without /dev/null
#   - Gemini CWD contamination (cd /tmp wrapper)
#   - Gemini sandbox blocks file access (inlined diff for Gemini)
#   - pgrep self-match (waiter uses kill -0 on captured PIDs, not pgrep -f / ps cmdline matching — see G13)
#   - Independence rule (no shared content between prompts)
#   - Empty-output detection
#   - Workaround logging (self-improving)
#
# Usage:
#   dispatch.sh <range>                # e.g. HEAD~3..HEAD or sha1..sha2
#   dispatch.sh <n>                    # e.g. 3 → HEAD~3..HEAD
#   dispatch.sh --files <path>...      # explicit file list, current working-tree state
#   dispatch.sh <range> --no-codex     # disable Codex lane
#   dispatch.sh <range> --no-gemini    # disable Gemini lane
#   dispatch.sh <range> --focus <cat>  # narrow lane focus (e.g. "signatures")
#
# Output:
#   /tmp/reviews/<all artifacts with timestamp>
#   triage and workarounds-log paths printed to stdout for the SKILL.md flow

set -uo pipefail

# ---------------------------------------------------------------------------
# Setup
# ---------------------------------------------------------------------------

REVIEWS_DIR=/tmp/reviews
mkdir -p "$REVIEWS_DIR"
# TS includes the dispatcher PID so concurrent invocations get distinct output
# paths. A pure HH:MM:SS timestamp would collide when two dispatchers race in
# the same second (observed when a wrapper double-launched the script).
TS=$(date +%Y%m%d-%H%M%S)-$$
WORKAROUNDS_LOG="$REVIEWS_DIR/workarounds-$TS.log"
: > "$WORKAROUNDS_LOG"

log_workaround() {
  echo "[$(date -Iseconds)] $*" >> "$WORKAROUNDS_LOG"
}

abort() {
  echo "ABORT: $*" >&2
  log_workaround "ABORT: $*"
  exit 2
}

# ---------------------------------------------------------------------------
# Arg parsing
# ---------------------------------------------------------------------------

RANGE=""
FILE_LIST=()
DO_CODEX=1
DO_GEMINI=1
FOCUS=""

while [ $# -gt 0 ]; do
  case "$1" in
    --no-codex) DO_CODEX=0; shift ;;
    --no-gemini) DO_GEMINI=0; shift ;;
    --focus) FOCUS="$2"; shift 2 ;;
    --files) shift; FILE_LIST=("$@"); break ;;
    --help|-h)
      sed -n '1,30p' "$0"; exit 0 ;;
    *)
      if [ -z "$RANGE" ]; then RANGE="$1"; fi
      shift ;;
  esac
done

# Range can be a number ("3" → HEAD~3..HEAD) or an explicit range
if [ -z "$RANGE" ] && [ ${#FILE_LIST[@]} -eq 0 ]; then
  RANGE="HEAD~1..HEAD"
elif [[ "$RANGE" =~ ^[0-9]+$ ]]; then
  RANGE="HEAD~$RANGE..HEAD"
fi

# ---------------------------------------------------------------------------
# Step 1 — Stage diff
# ---------------------------------------------------------------------------

DIFF_PATH="$REVIEWS_DIR/diff-$TS.diff"

if [ ${#FILE_LIST[@]} -gt 0 ]; then
  git diff -- "${FILE_LIST[@]}" > "$DIFF_PATH" 2>&1 || abort "git diff failed"
  RANGE_DESC="working tree: ${FILE_LIST[*]}"
else
  git diff "$RANGE" > "$DIFF_PATH" 2>&1 || abort "git diff $RANGE failed (not a valid range)"
  RANGE_DESC="$RANGE"
fi

if [ ! -s "$DIFF_PATH" ]; then
  abort "staged diff is empty — nothing to review"
fi

DIFF_LINES=$(wc -l < "$DIFF_PATH")
DIFF_BACKTICKS=$(python3 -c "print(open('$DIFF_PATH').read().count(chr(96)))" 2>/dev/null || echo 0)

# ---------------------------------------------------------------------------
# Step 2 — Write prompts (independent lanes, no shared content)
# ---------------------------------------------------------------------------

CODEX_PROMPT="$REVIEWS_DIR/codex-prompt-$TS.txt"
GEMINI_PROMPT="$REVIEWS_DIR/gemini-prompt-$TS.txt"
CODEX_FINDINGS="$REVIEWS_DIR/codex-$TS.md"
GEMINI_FINDINGS="$REVIEWS_DIR/gemini-$TS.md"
CODEX_STDOUT="$REVIEWS_DIR/codex-stdout-$TS.log"
GEMINI_STDOUT="$REVIEWS_DIR/gemini-stdout-$TS.log"

# Common preamble — shared raw-source pointer + category line.
# Anything beyond this in either prompt is lane-specific and MUST NOT appear in the other.

# CODEX lane: security + executable.
# Codex has shell access; point at the diff path on disk.
cat > "$CODEX_PROMPT" <<EOF
Independent code review — SECURITY + EXECUTABLE lane.

Range: $RANGE_DESC ($DIFF_LINES lines).
Diff path: $DIFF_PATH

Read the diff directly via your shell tool. Source repos are accessible if you need surrounding context.

Your category: SECURITY + EXECUTABLE. Hunt for:
  - Bypass paths: any way to skip validation, signature coverage, replay protection, format checks.
  - Fail-open scenarios: error paths that silently allow the request to proceed; swallowed exceptions; conditions where missing/malformed input still admits the operation.
  - Signature / canonical-string edge cases: encoding inconsistencies, ordering ambiguity, length truncation, header capitalization or duplication, signed-coverage gaps.
  - Replay risks: nonce reuse, TTL boundary cases, store-unreachable behavior mixed with new requirements.
  - Cryptographic input handling: weak inputs (empty, whitespace-only), Unicode-normalization differences across languages, truncation that crosses multibyte boundaries.
  - Test coverage gaps: passing tests that do not actually check the property they claim.
EOF

if [ -n "$FOCUS" ]; then
  echo "  - Additional focus this run: $FOCUS" >> "$CODEX_PROMPT"
fi

cat >> "$CODEX_PROMPT" <<EOF

For each finding, in your final message:
  - Severity (high / medium / low)
  - MATERIAL (yes/no) — silently triggerable from real input AND affects correctness/integrity/security; cosmetic items are NOT material
  - Quote the exact diff line or file:line citation
  - Failure mode
  - Suggested fix

End with: Material findings: N. Confidence: 0.NN.

Emit findings as your FINAL ASSISTANT MESSAGE. Do NOT write a file — --output-last-message is in use and any tool-written file would be clobbered.

Independence rule: do not consult any other reviewer's output. Your findings must be derived from the raw source alone.
EOF

# GEMINI lane: architecture + governance.
# Gemini is sandboxed via cd /tmp; cannot reach the repo. Inline the diff.
cat > "$GEMINI_PROMPT" <<EOF
Independent code review — ARCHITECTURE + GOVERNANCE lane.

Range: $RANGE_DESC ($DIFF_LINES lines). Full diff is inlined at the end of this prompt.

Your category: ARCHITECTURE + GOVERNANCE. Assess:
  - Contract coherence: does the change preserve existing API/ADR/schema contracts?
  - Cross-component agreement: do producer and consumer interpret the same wire format?
  - Versioned-hash discipline (append-only records): any change to stored identifiers needs frozen v1 + named v2 + compat shim + schema_version bump.
  - Rollout / contract-evolution safety: does the change require a coordinated multi-service deployment? are intermediate states valid?
  - Documentation alignment: do comments / ADRs / specs match the shipped code, or has drift crept in?
  - Test coverage of architectural invariants: are the contract properties exercised, not just the happy path?
EOF

if [ -n "$FOCUS" ]; then
  echo "  - Additional focus this run: $FOCUS" >> "$GEMINI_PROMPT"
fi

cat >> "$GEMINI_PROMPT" <<EOF

When done, write findings to ~/.gemini/tmp/multi-review-$TS.md using the run_shell_command tool (printf or cat with heredoc). ALSO emit findings as your final assistant message in case the file write fails — the stdout log is the fallback capture.

Format per finding:
  Severity (HIGH / MEDIUM / LOW)
  MATERIAL (YES / NO) — silently triggerable + correctness/integrity/security impact; prose preferences are NOT material
  Concern (one paragraph)
  File:line citation
  Suggested fix

End with overall calibration:
  - Material findings: N
  - Is this a stopping signal? (zero material AND prior round was zero material = stop)
  - Are contracts internally consistent with shipped code?

Independence rule: do not consult any other reviewer's output. Your assessment must be derived from the diff alone.

---

DIFF: $RANGE_DESC
---

$(cat "$DIFF_PATH")
EOF

# ---------------------------------------------------------------------------
# Step 3 — Backtick guard on Codex prompt
# ---------------------------------------------------------------------------
# Codex prompts must be backtick-free because the dispatch shells the prompt
# string via "$VAR". Backticks in the value trigger legacy command substitution.
# The diff itself often has backticks (markdown code fences, TS template literals);
# Codex reads the diff via tool, not via the prompt, so the prompt body needs to
# stay backtick-free.

CODEX_BACKTICKS=$(python3 -c "print(open('$CODEX_PROMPT').read().count(chr(96)))")
if [ "$CODEX_BACKTICKS" -gt 0 ]; then
  log_workaround "Codex prompt contained $CODEX_BACKTICKS backticks; stripping in-place. UPSTREAM-FIX-CANDIDATE: investigate why prompt template emitted backticks."
  python3 -c "
import sys
p='$CODEX_PROMPT'
c=open(p).read()
open(p,'w').write(c.replace(chr(96), ''))
"
  CODEX_BACKTICKS=$(python3 -c "print(open('$CODEX_PROMPT').read().count(chr(96)))")
fi

if [ "$CODEX_BACKTICKS" -gt 0 ]; then
  abort "Codex prompt still has backticks after strip; cannot dispatch safely"
fi

# ---------------------------------------------------------------------------
# Step 4 — Parallel dispatch
# ---------------------------------------------------------------------------
# Codex: read prompt into var, --output-last-message to unique path,
#        explicit /dev/null on stdin, cd not --cwd.
# Gemini: cd /tmp wrapper for CWD contamination mitigation,
#         stdin redirect not -p,
#         --approval-mode yolo (do not combine with -y).

CODEX_PID=""
GEMINI_PID=""

if [ "$DO_CODEX" = "1" ]; then
  if ! command -v codex >/dev/null 2>&1; then
    log_workaround "codex binary not on PATH; skipping Codex lane"
    DO_CODEX=0
  fi
fi

if [ "$DO_GEMINI" = "1" ]; then
  if ! command -v gemini >/dev/null 2>&1; then
    log_workaround "gemini binary not on PATH; skipping Gemini lane"
    DO_GEMINI=0
  fi
fi

if [ "$DO_CODEX" = "0" ] && [ "$DO_GEMINI" = "0" ]; then
  abort "both lanes disabled or both binaries missing"
fi

# Use a working dir codex can write its rollout into without colliding with the
# user's cwd. /tmp is fine.
REPO_ROOT=$(git rev-parse --show-toplevel 2>/dev/null || pwd)

if [ "$DO_CODEX" = "1" ]; then
  CODEX_PROMPT_VAR=$(cat "$CODEX_PROMPT")
  (
    cd "$REPO_ROOT"
    codex exec "$CODEX_PROMPT_VAR" \
      --full-auto \
      --skip-git-repo-check \
      --output-last-message "$CODEX_FINDINGS" \
      < /dev/null \
      > "$CODEX_STDOUT" 2>&1
  ) &
  CODEX_PID=$!
fi

if [ "$DO_GEMINI" = "1" ]; then
  (
    cd /tmp
    gemini --approval-mode yolo < "$GEMINI_PROMPT" > "$GEMINI_STDOUT" 2>&1
  ) &
  GEMINI_PID=$!
fi

# ---------------------------------------------------------------------------
# Step 5 — Self-match-safe waiter
# ---------------------------------------------------------------------------
# Wait against captured PIDs via kill -0, NOT pattern-matching ps cmdlines.
# Pattern matching failed catastrophically on modern installs where codex and
# gemini are Node-wrapped binaries (the cmd shows up as `node /path/codex exec`
# not `codex exec`). The waiter saw zero matches on iteration 1, exited
# immediately, and falsely reported both reviewers as done — when they were
# in fact still mid-review and went on to produce 2.8 KB + 3 KB of findings
# 3 minutes later. kill -0 is install-layout-agnostic and self-match-safe.

DEADLINE=$(( $(date +%s) + 900 ))  # 15-minute cap per reviewer
INTERVAL=15

while [ $(date +%s) -lt $DEADLINE ]; do
  C_OK=1; G_OK=1
  if [ "$DO_CODEX" = "1" ] && [ -n "$CODEX_PID" ]; then
    if kill -0 "$CODEX_PID" 2>/dev/null; then C_OK=0; fi
  fi
  if [ "$DO_GEMINI" = "1" ] && [ -n "$GEMINI_PID" ]; then
    if kill -0 "$GEMINI_PID" 2>/dev/null; then G_OK=0; fi
  fi

  if [ "$C_OK" = "1" ] && [ "$G_OK" = "1" ]; then
    break
  fi

  sleep $INTERVAL
done

# ---------------------------------------------------------------------------
# Step 6 — Empty-output check + fallbacks
# ---------------------------------------------------------------------------

CODEX_OK=0
GEMINI_OK=0

if [ "$DO_CODEX" = "1" ]; then
  CODEX_SIZE=$(stat -c%s "$CODEX_FINDINGS" 2>/dev/null || echo 0)
  if [ "$CODEX_SIZE" -gt 200 ]; then
    CODEX_OK=1
  else
    log_workaround "Codex findings file empty/missing ($CODEX_SIZE bytes). Check $CODEX_STDOUT for sandbox/EROFS errors. UPSTREAM-FIX-CANDIDATE: codex may need a writable output dir explicitly."
    # Fallback: copy stdout as a best-effort signal (rare; usually means Codex never ran).
    if [ -s "$CODEX_STDOUT" ]; then
      cp "$CODEX_STDOUT" "$CODEX_FINDINGS.fallback"
    fi
  fi
fi

if [ "$DO_GEMINI" = "1" ]; then
  # Primary: ~/.gemini/tmp/multi-review-<ts>.md (what the prompt asked for)
  GEMINI_PRIMARY="$HOME/.gemini/tmp/multi-review-$TS.md"
  if [ -s "$GEMINI_PRIMARY" ]; then
    cp "$GEMINI_PRIMARY" "$GEMINI_FINDINGS"
    GEMINI_OK=1
  elif [ -s "$GEMINI_STDOUT" ] && [ "$(wc -c < "$GEMINI_STDOUT")" -gt 200 ]; then
    # Fallback: stdout log (Gemini sandbox blocked file write but emitted to stdout)
    log_workaround "Gemini primary findings file empty; falling back to stdout log. UPSTREAM-FIX-CANDIDATE: Gemini sandbox blocked ~/.gemini/tmp writes? verify."
    cp "$GEMINI_STDOUT" "$GEMINI_FINDINGS"
    GEMINI_OK=1
  else
    log_workaround "Gemini findings empty in BOTH primary file and stdout. Check $GEMINI_STDOUT for sandbox errors. UPSTREAM-FIX-CANDIDATE: prompt may need additional source inlined; or drop cd /tmp wrapper (accept CWD-contamination risk for this dispatch)."
  fi
fi

# ---------------------------------------------------------------------------
# Step 7 — Emit machine-readable summary for the SKILL.md flow
# ---------------------------------------------------------------------------

SUMMARY="$REVIEWS_DIR/summary-$TS.txt"
cat > "$SUMMARY" <<EOF
MULTI-REVIEW DISPATCH SUMMARY
============================

Timestamp: $TS
Range: $RANGE_DESC
Diff lines: $DIFF_LINES
Diff backticks (informational): $DIFF_BACKTICKS
Focus: ${FOCUS:-(none)}

Codex lane:
  enabled: $DO_CODEX
  ok: $CODEX_OK
  findings: $CODEX_FINDINGS
  stdout: $CODEX_STDOUT
  prompt: $CODEX_PROMPT

Gemini lane:
  enabled: $DO_GEMINI
  ok: $GEMINI_OK
  findings: $GEMINI_FINDINGS
  stdout: $GEMINI_STDOUT
  prompt: $GEMINI_PROMPT

Diff: $DIFF_PATH
Workarounds log: $WORKAROUNDS_LOG
$(if [ -s "$WORKAROUNDS_LOG" ]; then echo "Workarounds applied: $(wc -l < "$WORKAROUNDS_LOG")"; else echo "Workarounds applied: 0"; fi)
EOF

cat "$SUMMARY"

# Exit code: 0 if any lane returned usable output; non-zero if both failed
if [ "$DO_CODEX" = "1" ] && [ "$CODEX_OK" = "1" ]; then exit 0; fi
if [ "$DO_GEMINI" = "1" ] && [ "$GEMINI_OK" = "1" ]; then exit 0; fi
exit 1
