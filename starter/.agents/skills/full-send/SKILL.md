---
name: full-send
description: Take one issue from start to landed, unattended, in this thread's worktree: implement, prove, cross-lab review, independent verification, land, and hand off for QA.
disable-model-invocation: true
---

<!-- FILL: This skill is mostly generic. Replace each FILL marker with this project's commands, surfaces, and shared resources, and keep the steps, the proof bar, the three-round limits, and the rules for asking. It assumes T3 Code as the harness (worktree threads, cross-provider dispatch, settle hooks, browser and device tools). On another harness, map each T3 tool named here to its equivalent; guides/harness.md in the starter repo has the map. -->

# Full send

The user invoked `full-send` because they are away from this thread and want you to own one issue end to end: from starting it to landed on `[[FILL: integration branch]]` with its QA comment written. Other threads may be running full send in other worktrees at the same time. The tooling keeps you apart: `task` gives this worktree its own ports and database, and `land` takes one landing at a time.

## Steps

1. **Start.**
   - Run `[[FILL: task runner]] tracker -- start <KEY>` per the [tracker](../issue-tracker/SKILL.md) skill, then read the issue, every comment, and every attachment. Done when you can list the acceptance criteria you will prove.
   - Confirm this thread runs in its own git worktree, not the main checkout (`t3_worktree_status`, or `git worktree list`). In the main checkout, move into a worktree with `t3_worktree_handoff` first, unless the user asked you to work in main.
2. **Implement and prove.**
   - Make the smallest change that satisfies the issue, following [AGENTS.md](../../../AGENTS.md) and the `AGENTS.md` of each directory you touch.
   - The worktree arrives with dependencies installed and local config copied, and nothing running. Start a stack only when the work needs one:
     - `[[FILL: task runner]] task -- up` gives this worktree its own ports, its own copy of the main database, and its services. Use it for [[FILL: the change types that need their own database, e.g. "server changes, migrations, and anything that writes data"]].
     - `[[FILL: task runner]] task -- up --client-only` starts only the client, against the main checkout's backend. Use it only when verification reads data, or writes only to accounts no other thread uses.
   - Gather [Proof](#proof), and run `[[FILL: task runner]] check` until it passes.
   - Each time you decide something on the user's behalf, add it to a running list in a file outside the worktree, with the reason. Step 6 reports from that file, so the list survives context compaction.
3. **Review** with the [review-loop](../review-loop/SKILL.md) skill. Done when it reports agreement.
4. **Verify independently** when runtime, UI, or data behavior changed. Skip this step for a docs-only, tooling-only, or pure-refactor change.
   - Start the stack if it is not running, and dispatch one fresh `delegate_task` (`role: "test"`, `mode: "async"`, `isolation: "shared"`) on [[FILL: the verifier model, e.g. "the strongest model from the lab that did not write the change"]].
   - Brief it with the worktree path, the URLs and ports from `[[FILL: task runner]] dev:status`, and the acceptance criteria. Tell it to:
     - leave the code under test unchanged;
     - use the running app per [[FILL: the drive skill for each surface, e.g. "`<app>-web` for the browser and `<app>-mobile` for iOS and Android"]], and try to break the change;
     - walk [Hit every surface](../../../AGENTS.md#hit-every-surface) and report which entries applied and what it saw;
     - list in its result each decision it made on the user's behalf, with the reason;
     - keep shell commands inside the worktree, and drive the app only through T3's `preview_*` and `device_*` tools, because anything that raises an approval prompt stalls an unattended run.

     A sign-in wall means blocked, not passed.
   - When it finds a real defect, fix it, rerun review-loop, and verify again. Stop after 3 rounds and [ask](#asking-the-user).
5. **Land.**
   - Commit with the subject `<KEY>: <subject>`.
   - Context changes (the paths `CONTEXT_PATHS` names in `tooling/repo.conf`, apart from `GENERATED_PATHS`) go on their own `context/<topic>` branch. Push it, open a pull request against `[[FILL: integration branch]]` for [[FILL: the context owner]], and link it to this thread. Code that depends on a context change waits until that pull request merges, then rebases on it. An issue that changes only context lands when that pull request merges: skip `land`, and leave the thread active until then.
   - Run `[[FILL: task runner]] land` from this worktree's code branch. Exit 3 means it rebased onto new work and did not push: rerun `check`, verify again if the new work touches the same area, and run `land` again. For any other refusal, fix what it names and run it again.
   - Confirm the issue moved to [[FILL: the status a landing sets, e.g. "Dev Complete"]], and write the QA comment, per the [tracker](../issue-tracker/SKILL.md) skill.
6. **Report and settle.**
   - Close each browser tab and device session you opened.
   - In your final message, report: the issue link and title, the landed commit and any context pull request, your Proof, the review-loop summary, the verification results for each Hit every surface entry, and every decision from your running list and from the verifier's result.
   - When everything has landed and nothing needs the user, call `t3_thread_organize` with `action: "settle"`. Settling runs `tooling/worktree-teardown.sh`, which takes down this worktree's task stack and stops every server still listening from it. Leave the thread active while you are blocked, or while code waits on a context pull request.

## Proof

Proof is evidence you observed in this session: command output, a reproduction before and after the fix, or a screenshot of the running app.

- For a bug, reproduce the failure first, apply the fix, and watch the reproduction pass.
- When the behavior has no test, add one focused test that fails without the change.
- For a UI or runtime change, use the running app. Green unit tests do not prove what a person sees.

If you cannot prove a change, you do not have full confidence: ask the user.

## Asking the user

The user is away, so a plain-text question goes unseen and makes the thread look finished. When you are blocked, call the harness's question tool (`AskUserQuestion`, `ask_question`, or `request_user_input`) with full context and your recommended option first.

Ask only when you cannot continue safely alone:

- The issue is ambiguous in a way that changes the result.
- You cannot prove the change, or review or verification is still open after 3 rounds.
- A rebase conflict or migration collision has no safe resolution without a person.
- The next step deploys to production, changes production data, deletes user data, force-pushes a shared branch, or acts outside this repo and this issue.

Decide everything else with sensible defaults, record each one in your running list as you make it, and report the list at the end. When a usage limit stops you, wait it out and continue.

## Shared resources

Other threads use this machine at the same time. The tooling enforces most of the rules below; follow the rest yourself.

<!-- FILL: This list is the most portable part of the approach. Walk the dev stack and name everything two threads can fight over: checkouts, processes, ports, databases, watchers and code generators, job queues, test accounts and fixtures, browser profiles, emulators of outside services, devices, real outside services, shared environments like staging, the tracker, and the integration branch. For each, say what goes wrong and the rule, and prefer a rule a tool enforces. Keep the generic entries below that apply, and add the project's own. -->

- **Checkout.** You write only in this worktree. Your reviewer and verifier read it and change nothing.
- **Processes.** Other projects use this machine. Stop only what you started.
- **Ports and databases.** `task` leases ports from a pool and copies the main database for this worktree. The main database holds only migrations on `[[FILL: integration branch]]`, and `land` brings the main checkout up to date after a landing that needs it.
- **Test accounts and fixtures.** [[FILL: the test accounts and the reseed command.]] Reseed only a database this worktree owns.
- **Browser profiles.** Open an isolated profile in a new tab for each verification, so it inherits no other thread's login or local data.
- **Simulators and emulators.** Claim one through T3's device tools: choose a free device from `device_list` and open it with `device_open`, passing its `hostId` and `deviceId`. A device that reports it is in use belongs to another thread, so close your session on it and choose another. [[FILL: how this project's devices are named, and other projects' names to avoid.]]
- **A resource one run must hold.** [[FILL: e.g. "The emulator suites wipe shared emulator data, so `check` runs them under `node tooling/repo-lock.mjs emulators -- <command>`." Delete if none.]]
- **Outside services.** A task stack has them off. Verify a feature that needs a real one on the main stack or [[FILL: the shared test environment]].
- **[[FILL: shared test environment, e.g. staging]].** Everyone shares it. Say so before you test there or change its data.
- **The integration branch.** Only `land` pushes to it, one landing at a time.
