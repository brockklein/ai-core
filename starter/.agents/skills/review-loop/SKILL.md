---
name: review-loop
description: Review local changes with a strong model from the other AI lab, in a bounded loop of fresh read-only reviewers, until both agree. Use before landing any change, when the user asks for a cross-lab review, or as full-send's review step.
---

<!-- FILL: Replace the three inline markers with the remote's integration branch, the check command, and the reviewer models. Keep the rest unchanged. It assumes T3 Code's `delegate_task`; on another harness, map it per guides/harness.md in the starter repo. -->

# Review loop

Review your change with a model from the other AI lab, in rounds, and keep the diff minimal. A model from a different lab is less likely to share the blind spots of the model that wrote the code. Push back with evidence when a finding is wrong or out of scope. Agreement you did not earn is not approval.

## Budget

- **3 rounds by default.** Round 1 reviews the whole diff; later rounds check only changed code and open findings.
- **Extend to 5** only for security, auth, permissions, migrations, data loss, or concurrency, while a `blocker` or `should` stays open with evidence, or when the user asks.
- **Stop early** when a round returns only `nit`s. Declined nits and comment-, doc-, or format-only edits need no new round.
- **One reviewer per round,** strictly read-only: no edits, commits, pushes, comments, or subagents.
- **Keep a ledger** across rounds: a stable ID (`R1`, `R2`, ...), the severity, and the outcome (`fixed`, `disagree`, `declined`) for every finding.

## 1. Scope

Run `git status --short`. Leave unrelated edits where they are: no stash, no discard, no sweeping them in.

Find the base: `git fetch` the integration branch, then `git merge-base HEAD [[FILL: remote/integration branch, e.g. origin/dev, from REMOTE and INTEGRATION_BRANCH in tooling/repo.conf]]`. The review covers `git diff <base>` (limited to your paths when unrelated edits exist) and any untracked files in scope. Write your intent and what is out of scope in one or two sentences.

Run `[[FILL: task runner]] check` before round 1, so the reviewer reads working code.

## 2. Start a round

Call `orchestrator_capabilities` once and choose the reviewer: the strongest model from the lab that did not write the change. OpenAI reviews Anthropic-written changes, and Anthropic reviews OpenAI-written changes. [[FILL: the reviewer per lab, e.g. "the latest Opus at high effort, and the latest top GPT model at high reasoning effort"]]. Take the current model id from the capability list.

Dispatch every round as a **fresh** `delegate_task` (`role: "review"`, `mode: "async"`, a new `clientRequestId`). Each round starts a new reviewer; `t3_thread_send` to an earlier reviewer does not start a round.

Leave the scoped files unchanged while the reviewer reads them. Wait for the completion notification. A timeout, an error, or an empty reply is not approval: cancel it and start the round again with the current ledger.

**Round 1 brief.** A delegated child gets none of your history, so the brief carries everything:

```text
Review only. Do not edit, commit, push, comment on pull requests or issues, or start subagents.
Repo: <abs path>  Base: <sha>  Intent: <intent>  Out of scope: <scope>  Checks: <results>
Inspect: git diff <base> [-- <paths>]; git status --short (read untracked files).
Read the surrounding code, AGENTS.md, and the AGENTS.md of each directory the diff touches.
Review three angles:
- Spec: does the change do what the intent says, and nothing it doesn't need?
- Standards: bugs, broken callers, and breaks of the rules in AGENTS.md (its "ways to cause problems" and "hit every surface" first).
- Committed context: do changed docs, skills, and comments follow AGENTS.md's "Documentation and context" rules?
Skip style unless it hides a bug. Hold to the smallest change: flag code, tests, or guards the intent does not need.
Severity: blocker = a core requirement is wrong or a repo rule breaks; should = a real bug callers will hit, in scope; nit = minor cleanup or preference.
Reply:
VERDICT: APPROVE or CHANGES
R1 [blocker|should|nit] <file>:<line> <claim>. Fix: <suggestion>
```

## 3. Answer the findings

Check every finding, and its severity, against the code yourself.

- **Agree:** make the smallest fix. Prefer deleting or narrowing code to adding a helper, lock, cache, or option. When the behavior has no test, add one focused test that fails without the fix.
- **Disagree:** give concrete evidence: `file:line`, test output, or command output.
- **Out of scope, or a nit:** decline in one line, and note it as a follow-up if it is worth one.

Update the ledger, rerun `check`, and read `git diff --shortstat <base>`. If review feedback grew the diff beyond what the intent needs, trim it before the next round.

## 4. Next round

Start another round only while budget remains and either a `blocker` or `should` is open, or you changed behavior since the last review.

Send a fresh reviewer the round 1 brief, the whole ledger with your evidence, the same base, and what changed since the last round. Tell it to check only the open IDs and the changed code, and to mark each earlier ID `resolved` or `still open: <reason>`.

## 5. Finish

- **Agreed:** `VERDICT: APPROVE` covers the current diff, no `blocker` or `should` is open, and you have no concern of your own left.
- **Stuck:** one finding is still disputed after two replies, or the budget is spent. Give both sides in two or three lines each and ask the user to decide. Running out of rounds is not approval.

Report the rounds run, the exact reviewer model, the diff size before and after, and each finding fixed or declined, with the reason.
