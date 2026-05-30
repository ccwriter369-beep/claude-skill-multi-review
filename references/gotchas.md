# Gotchas — Codex/Gemini Empirical Catalog

The dispatch tooling for Codex and Gemini accumulates failure modes that are not obvious from the docs. Every entry here was discovered in production review runs and is now codified in `dispatch.sh`. Read this file before debugging a dispatch failure or proposing a new workaround — the workaround you are about to invent has probably already been fixed.

## Codex (security/executable lane)

### G1 — `--output-last-message` clobbers tool-written files

Codex's `--output-last-message PATH` overwrites `PATH` with the model's final assistant message *at exit*. If the compiled prompt ALSO instructs Codex to write findings to `PATH` via `apply_patch` or `shell` tool, the tool-written content is silently destroyed at termination. The recovered file contains only the terminal summary line, not the findings.

**Two safe patterns:**

- **Split-path mode** — `--output-last-message PATH.summary.md` AND prompt writes structured output to `PATH` via tool call. Different paths. Preferred when structured findings file is needed.
- **Last-message-only mode** — `--output-last-message PATH` AND prompt says "emit findings as final message; do NOT write a file." Preferred for one-shot reviews. `dispatch.sh` uses this pattern.

**Recovery if already clobbered:** the apply_patch input is preserved in the Codex session rollout JSONL at `~/.codex/sessions/YYYY/MM/DD/rollout-<id>.jsonl`. Walk the JSONL for `"input"` fields containing "Begin Patch" to extract the original findings.

### G2 — Backtick shell-expansion trap

Backticks (`` ` ``) inside a string passed to `codex exec "$VAR"` are interpreted as legacy command substitution by the shell. The args silently corrupt and the binary either hangs on `Reading additional input from stdin...` or executes with truncated input.

**Pattern that fails:** `codex exec "$(cat prompt.txt)" ...` when `prompt.txt` contains backticks.

**Safe pattern:**
```bash
CODEX_PROMPT=$(cat "$FILE")              # assignment uses $() (safe), not backtick syntax
codex exec "$CODEX_PROMPT" ...           # "$VAR" expansion does not re-interpret backticks in the value
```

`dispatch.sh` additionally runs a pre-dispatch check: `python3 -c "assert open(P).read().count(chr(96))==0"`. On violation, it strips backticks from the prompt body and logs a workaround. The prompt body should be backtick-free by construction — the dispatcher writes the prompts via heredoc without code-fence markup. If backticks appear, the prompt generator has a bug worth fixing upstream.

### G3 — `< /dev/null` is mandatory

Without explicit stdin redirect, `codex exec` waits indefinitely for stdin input when launched from any context with attached stdin (background jobs, subshells, CI pipelines). The hang is silent — no error, no progress, no timeout. The symptom is `Reading additional input from stdin...` followed by an indefinite block.

**Always:** `codex exec "$PROMPT" ... < /dev/null`. `dispatch.sh` enforces this.

### G4 — `--cwd` is not a valid flag

Codex does not accept `--cwd`. To control the working directory, `cd` before invoking:

```bash
cd /path/to/project && codex exec "$PROMPT" --full-auto --skip-git-repo-check ...
```

### G5 — Sandbox EROFS on test runs

When Codex tries to run `npx vitest` or similar in a sandboxed mount, Vite's temp directory creation under `node_modules/.vite-temp` hits `EROFS` (read-only filesystem). The test-run step exits non-zero but the review itself succeeds — do not treat sandboxed test-run failures as review failures. The dispatcher logs this as informational.

## Gemini (architecture/governance lane)

### G6 — CWD contamination in YOLO mode

Without `cd /tmp` wrapping, `gemini --approval-mode yolo` auto-approves CWD file reads and frequently hallucinates findings citing files that are NOT in the prompt. The hallucinations look plausible (real-looking file paths and line numbers) but reference code that does not exist in the diff.

**Always wrap:** `( cd /tmp && gemini --approval-mode yolo < prompt.txt > stdout.log 2>&1 )`. `dispatch.sh` enforces this.

### G7 — CWD wrapper blocks repo access

The `cd /tmp` wrapper has the side effect of restricting Gemini's file-tool access to `/tmp`. Gemini cannot read source files at `/home/...` or anywhere else outside `/tmp`. This is correct for contamination mitigation but means:

- The diff MUST be inlined in the prompt for Gemini, not pointed at on disk.
- Prompts asking Gemini to "read the source file to confirm" will fail with `Path not in workspace`.
- If a probe genuinely requires the source, either (a) inline the relevant source in the prompt directly, or (b) accept the contamination risk for that specific dispatch and drop the `cd /tmp` wrapper.

`dispatch.sh` always inlines the diff for Gemini.

### G8 — Long prompts break `-p` flag

`gemini -p "..."` fails on long prompts and on prompts containing `---` (interpreted as end-of-options marker by the CLI arg parser). Use stdin redirect instead: `gemini --approval-mode yolo < prompt.txt`.

### G9 — `-y` / `--approval-mode` conflict

The `-y` short flag and `--approval-mode` long flag conflict when combined. Use `--approval-mode yolo` only.

### G10 — No SAP headers in free-form prompts

`---SAP` headers at the start of a prompt are parsed as end-of-options markers by the Gemini CLI arg parser. Either (a) compile via Pel which handles this correctly, or (b) move the SAP header below a non-`---` first line.

### G11 — Stdout redirect from background drops output

Stdout redirect from a background Gemini dispatch only captures pre-tool-call output (typically the first sentence, then nothing). The model continues running and uses tools, but later output never reaches the redirect target. Instruct the prompt to write findings via tool call (`run_shell_command` with `printf` heredoc) to `~/.gemini/tmp/<name>.md` — that path is inside Gemini's workspace and is reachable from the YOLO mode.

`dispatch.sh` instructs Gemini to write to `~/.gemini/tmp/multi-review-<ts>.md` AND emit findings as final assistant message, then captures whichever lands first.

### G12 — Sandbox can block findings-file write

If Gemini's findings file at `~/.gemini/tmp/...` is empty AND the stdout log is empty, the sandbox has blocked file access entirely. Two fallbacks:

1. **Inline more source** in the prompt so Gemini does not need to use tools at all.
2. **Drop the `cd /tmp` wrapper** for this specific dispatch — accept the contamination risk in exchange for getting any output at all. This should be rare; document the decision when used.

`dispatch.sh` falls back to the stdout log when the primary path is empty.

## Waiter and process management

### G13 — `pgrep -f` self-match AND `ps -eo cmd` install-layout fragility

**Two related bugs in the same area, both triggered when you pattern-match cmdlines.**

`pgrep -f "codex exec"` matches the waiter script's own cmdline (which contains the literal pattern `pgrep -f "codex exec"`), reporting the waiter as the running codex. The waiter loops forever waiting for "codex" to exit.

The "safe pattern" of `ps -eo cmd | grep -E "^codex "` looks correct — until you discover that on modern installs both Codex and Gemini are Node-wrapped binaries:

```
node /home/josh/.npm-global/bin/codex exec ...
node --no-warnings=DEP0040 /home/josh/.npm-global/bin/gemini ...
```

Neither matches `^codex ` or `^gemini `. The waiter sees zero matches on iteration 1 and exits the wait loop immediately — falsely declaring both reviewers complete before they have produced any output. Spurious "findings empty" workarounds get logged; real findings land 3 minutes later into a file the dispatcher already gave up on.

**The actually-safe pattern: `kill -0` against captured PIDs.**

```bash
# Capture PID immediately after launching the background process
codex exec "$PROMPT" ... &
CODEX_PID=$!

# In the waiter, probe the PID directly
while [ ... ]; do
  if kill -0 "$CODEX_PID" 2>/dev/null; then RUN=1; else RUN=0; fi
  ...
done
```

`kill -0` returns 0 if the process exists and you can signal it; the signal isn't actually sent (signal 0 is a no-op). This is install-layout-agnostic, self-match-safe, and works for any process you launched, regardless of how its cmdline looks. `dispatch.sh` uses this pattern as of the fix that landed alongside this entry.

**Do not regress to pattern matching even with "obvious" fixes.** Every pattern-match pattern that looked safe in one install layout has broken on a slightly different one. `kill -0` against `$!` is the only pattern that has not failed yet.

`dispatch.sh` uses pattern (1) — robust to script renaming and does not need self-PID tracking.

### G14 — `pkill -f PATTERN` kills the running shell

A close cousin: `pkill -f PATTERN` matches the shell that is running `pkill -f PATTERN`. The shell kills itself first (exit 144) and the actual target process survives. For cleanup of dev servers or background dispatches, prefer `fuser -k PORT/tcp` or explicit `kill <PID>` against captured PIDs.

## Output and recovery

### G15 — Empty findings file with non-empty stdout = sandbox issue

When dispatchers report `empty(<size>)` on the findings path but the stdout log has substantive content, the reviewer ran successfully but its tool-write to the findings path was blocked by sandbox. Copy the stdout to the findings path as a fallback. `dispatch.sh` does this automatically and logs the fallback as a workaround.

### G16 — Both empty = dispatcher broken

When both the findings file and the stdout log are empty, the reviewer binary either was not on PATH, errored before any output, or was killed. Check:
- `which codex` / `which gemini`
- `$STDOUT_LOG` for permission errors or auth failures
- The session rollout directory for Codex (`~/.codex/sessions/`)

Do not retry blindly. Surface the actual error before re-dispatching.

## When to invent a new workaround

If a dispatch failure does not match any pattern here, treat it as a candidate for a new entry. Add it to this file and to `dispatch.sh` (in the workaround log) before the next dispatch. The skill's Step 8 self-improving flow exists to make this routine — gotchas become permanent fixes, not session-only memory.
