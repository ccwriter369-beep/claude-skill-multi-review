# Pre-Fix Audit Protocol

**The rule**: reviewer findings are pointers to a class of issue, not fix-lists. Before patching any MATERIAL row from a multi-review triage, audit the implied surface.

## The 4-step audit (5 minutes per MATERIAL row)

### 1. Grep the assumption

For every variable, pattern, or wrong-assignment the finding identifies, grep it across the codebase.

- Finding: `tenantId = principalSub` at `proxy.ts:186`
- Audit: `rg -n "tenantId.*principalSub|principalSub.*tenantId" src/`
- Expected outcome: list of every adjacent occurrence. **Variants almost always exist** when the finding involves a wrong assumption — that's how the assumption got embedded in the first place.

### 2. Read the full mount chain / call chain end-to-end

For findings that involve a route, middleware, or call site:

- Walk every middleware in the mount, in order.
- Read what each middleware reads from / writes to the request.
- Look for **composition incompatibilities** — middleware A requires `req.user` (session-only), middleware B doesn't populate it (api-key path) → mounting A in the chain hard-blocks the api-key path even though "auth passes".

Skipping this step is what produces the "I added requireTenant and the route is now broken for all callers" class of bug.

### 3. List dependent test fixtures

For findings involving a boot-time invariant, env var, or registry change:

- `rg -n "EPAICH_API_KEYS\|EPAICH_KEY_CONTEXTS" tests/`
- Every fixture that sets the affected env without satisfying the new invariant will break.
- Listing them up-front lets you write one update commit, not N round-trips through "ship → tests fail → fix fixtures → ship".

### 4. Identify contract vs implementation

After steps 1-3, ask: **is this a contract-level problem or an implementation-level problem?**

- **Implementation-level**: the code does the wrong thing at one site; the contract is sound. Fix the code.
- **Contract-level**: the code does the right thing per the existing contract, but the new requirement is structurally incompatible with the existing design (e.g. "the proxy is session-only by design and incompatible with the new tenant-bound contract"). **Route to canonical design authority IMMEDIATELY.** Do NOT iterate implementations through more multi-review rounds — that produces the round-1 → 2 → 3 → 4 cascade where each fix catches a new variant of the same structural mismatch.

### Cascade-detection rule

If 3+ consecutive multi-review rounds catch variants of the same conceptual issue:
- Stop iterating implementations.
- The problem is contract-level. Surface it to the design authority (the canonical voice for the project — for EpAIch, that's ChatGPT; for other projects, it's whoever owns the contract).
- Document the resolution in an ADR before resuming implementation.

## Worked example — EpAIch_Gateway M-7 Phase 4 (2026-05-29 / 2026-05-30)

**Round 1 finding**: `proxy.ts:186` sets `tenantId = principalSub`. Codex HIGH MATERIAL.

**What I did**: changed line 186 to use `req.tenantId`. Shipped.

**What the pre-fix audit would have surfaced**:
1. Grep `principalSub`: 6 occurrences in `proxy.ts`, 1 in `tenant.ts`, used in `policyStore.getActive(principalSub)`. The handler can't function without it. Implies the proxy is structurally session-bound.
2. Mount chain at `index.ts:403`: `verifySession + tenantContext + proxy`. `verifySession` requires `req.user`; api-key auth doesn't populate it. Implies api-key callers cannot reach this route.
3. Test fixtures: `failClosed.test.ts`, `proxyFlow.test.ts`, `proxy.test.ts` all stub `req.principalSub` only. They depend on the session-bound model.
4. Contract assessment: **the proxy is session-only by design**; ADR-005's tenant-bound contract cannot apply here without api-key policy support landing first. **Contract-level mismatch.**

**Without the audit** (what actually happened):
- Round 1 → patch line 186 only.
- Round 2 → fallback `|| principalSub` re-introduces the bug. Patch.
- Round 3 → skip-branch turns route fail-open. Patch with route-level 403.
- Round 4 → route now dead for all callers because of mount-chain incompatibility. Patch with ChatGPT canonical = Option B (remove audit entirely from proxy).

**Cost**: 4 rounds × ~30 min each = ~2 hours. With the pre-fix audit, round 1's finding would have surfaced the contract mismatch immediately, routed to ChatGPT for Option B in round 1, and finished in ~30 min total.

## When to skip the audit

The audit is mandatory for MATERIAL findings. For LOW NON-MATERIAL findings:

- Stale comment, typo, style nit → patch directly.
- Test name update, log message wording → patch directly.

The audit's cost (~5 min) is justified only when getting it wrong cascades into more rounds. Pure cosmetics don't cascade.

## Integration with other skill steps

- Step 7 (synthesis) produces the triage table.
- Step 10 (this audit) runs **between** Step 9 (write artifact) and any subsequent fix-commit step.
- If the audit reveals a contract-level issue, the fix-commit step is replaced by "route to canonical authority" — note this in the triage's "Recommended fix order" section so the next agent knows.

## Source

Lesson earned: EpAIch_Gateway M-7 Phase 4 multi-review arc, 2026-05-29 → 2026-05-30. Four rounds where one would have done. The lesson came from Josh after watching the cascade: *"find all the issues that might impact the findings before starting to code. you will see the whole picture and will get fixed more often the first round."* Codified into this protocol 2026-05-30.

Related memories:
- `feedback_multireview_finding_as_pointer` (the user-facing version of this rule)
- `feedback_thorough_bug_hunting` (general enumeration-before-fixing)
- `feedback_proactive_sibling_fixes` (sibling-job sweep pattern, scheduled-jobs case)
- `feedback_review_loop_stopping_criterion` (exit signal; this is the entry-trigger sibling)
