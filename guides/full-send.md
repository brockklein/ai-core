# Full send

One agent owns one issue from start to landed, in its own worktree thread. It implements the change, proves it, has a model from the other AI lab review it, has a separate agent verify it in the running app, lands it, and writes the QA handoff. Parallel work is several full-send threads at once. Tools keep the threads apart, so no coordinator agent is needed.

The procedure lives in the user-invoked [full-send skill](../starter/.agents/skills/full-send/SKILL.md). A person starts it on purpose, for one issue. The review step is its own model-invoked [review-loop skill](../starter/.agents/skills/review-loop/SKILL.md), so any agent can review a change before it lands, inside full send or not.

## The roles

| Role | Does | Does not |
| --- | --- | --- |
| **Owner** | Starts the issue, writes and proves the change, answers review, lands, writes the QA comment, settles the thread | Share its worktree with another writing agent |
| **Reviewer** | Reads the diff from three angles (Spec, Standards, Committed context) and returns findings with a severity | Change anything. Each round is a fresh reviewer. |
| **Verifier** | Uses the change in the running app, tries to break it, and walks "hit every surface" | Change the code under test |

The owner dispatches the reviewer and the verifier and waits for each to finish. They report back to the owner and to nobody else.

## The steps

1. **Start.** Start the issue in the tracker, and read every comment and attachment. Confirm the thread runs in its own worktree. *Done when* the owner can list the acceptance criteria it will prove.
2. **Implement and prove.** Make the smallest change. Start a stack with `task up` only when the work needs one. Gather proof: a reproduction before and after the fix, a focused test, and the running app for UI changes. Run `check`.
3. **Review.** Run the review loop: up to three rounds, each with a fresh reviewer from the other lab. *Done when* the reviewer approves and no blocker or should-fix finding is open.
4. **Verify.** For a change to runtime, UI, or data behavior, a separate agent from the other lab uses the app in this worktree. A fix goes back through review, then verification. Up to three rounds.
5. **Land.** Commit. Put context changes on a `context/<topic>` branch and open a pull request for a person. Run `land`. When `land` rebases, recheck and run it again. Confirm the issue moved, and write the QA comment.
6. **Report and settle.** Report the proof, the review, the verification, and each decision made for the person. Settle the thread. Settling runs `worktree-teardown.sh`, which takes the stack down.

## Why it is shaped this way

- **One owner per issue.** The agent that wrote the code answers the review and fixes what verification finds. No context is lost in a handoff between a planner and an implementer.
- **Tools coordinate, not an agent.** A coordinator agent spends its context on bookkeeping that a tool can do without error: leasing ports, copying databases, serializing landings, and tearing down. With those in tools, several full-send threads run at once and need no plan in common. See [Environments](environments.md).
- **The other lab reviews.** A model from a different lab is less likely to share the blind spots of the model that wrote the code. Only strong models review.
- **A fresh reviewer each round.** A new reviewer reads the current diff and the ledger, not a conversation that has drifted. The ledger keeps findings stable across rounds, and the owner must answer each one with a fix or evidence.
- **Three angles in one brief.** Spec and Standards catch code problems. Committed context catches docs, skills, and comments that break the context rules. A review catches nothing on those rules unless it is asked to look.
- **Review and verification are separate checks.** A typecheck passes on most bugs that matter. A verifier using the product catches what reading misses.
- **Every edit goes through every check.** A fix from verification goes back through review.
- **Every loop has a limit and a way out.** Three rounds, then the owner asks the person. Running out of rounds is not approval.
- **Proof, not claims.** The owner reports only what it observed in the session. A change it cannot prove goes to the person as a question.
- **Asking is a tool call.** The person is away, so a plain-text question goes unseen and makes the thread look finished. The owner asks with the harness's question tool, and only for decisions it cannot make safely: an ambiguous issue, an unprovable change, a deadlocked loop, or a step outside the repo and the issue.
- **Context lands through a person.** Code that depends on a context change waits for that pull request to merge, so the code's checks run against the context it will ship with.
- **Leave the machine as you found it.** Teardown runs when the thread settles, so it does not depend on the agent remembering.

## Practices for running it

- **Start one thread per issue.** Each thread gets its own worktree from the harness, and the setup script has installed dependencies before the agent starts.
- **Keep issues independent.** Two threads that change the schema in the same area will collide on migration numbers when they land. `land` catches the collision and asks for a renumber, but the person can avoid it by running those issues one after the other.
- **Ask the reviewer and verifier to stay inside the worktree.** For an unattended run, anything that raises an approval prompt stops the run until a person returns.
- **Fix it now.** Don't defer a fix in the hope that the agent working a later issue will notice the same problem.
- **Define a sweeping scope with a command.** For a task like "review every file agents read", define the scope as a command (`git ls-files '*.md' .agents .claude .codex .mcp.json`), and require a report on every file. A hand-written list misses files.
- **Before a cleanup, move live work state to the tracker.** A cleanup that deletes notes can delete the record of work in progress.

## Filling the skills for your project

The `FILL:` markers in full-send ask for:

- the tracker's `start` command and the status a landing sets,
- the `task up`, `dev:status`, `check`, and `land` commands,
- the change types that need their own database,
- the verifier model and the drive skill for each surface,
- the integration branch and the person who reviews context,
- and, above all, the **shared-resources list** from [Environments](environments.md).

The review loop asks only for the integration branch, the check command, and the reviewer models.

Keep the steps, the proof bar, the cross-lab review, the three-round limits, and the rules for asking. Those carry the approach.
