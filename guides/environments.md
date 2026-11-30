# Environments for parallel work

Several agents working at once on one machine collide in predictable ways. They edit the same tree, bind the same port, migrate the same database, reseed the same fixtures, drive the same simulator, and push to the same branch. This guide covers how to stop that with tools, so that several [full-send](full-send.md) threads can run at once without a coordinator agent.

## Start with the shared-resources list

Before you write any tooling, walk the dev stack and list everything on the machine that two agents can fight over. For each item, write what goes wrong and the rule. This list is the most portable part of the whole approach. It ends up in the [full-send skill](../starter/.agents/skills/full-send/SKILL.md#shared-resources), and most tooling exists to enforce one of its rules. Prefer a rule that a tool enforces to a rule that each agent must remember.

Common entries:

| Resource | What goes wrong | Typical rule |
| --- | --- | --- |
| Checkout or worktree | Two agents overwrite and commit each other's work. | One writing agent per worktree. Reviewers and verifiers read the owner's worktree. |
| The main checkout | Another session switches its branch, and a commit lands on the wrong branch. | Agents work in worktrees. The main checkout stays on the integration branch. |
| Processes | An agent stops another project's server. | Stop only what you started, proven by a recorded pid and start time. |
| Ports | Another project or worktree already listens on the port. | The environment manager assigns from a pool and records the lease. |
| `.env` files | A new worktree copies the main checkout's ports and database. | `task up` rewrites them; the app refuses a database until it has. |
| Database | A worktree's server applies its branch's migration to the shared database, and every other checkout then fails to boot. | Schema work happens on a database copy. The main database holds only migrations on the integration branch. |
| Watchers and code generators | A generator rewrites shared files from whatever schema the database holds. | One generator per database. |
| Job queues | Two servers on one database take each other's jobs. | One server per database, and empty the queue in a copy. |
| Test accounts and fixtures | A verifier reseeds fixtures and deletes data another thread is testing. | Reseed only a database the worktree owns. Client-only work uses accounts no other thread uses. |
| Browser profiles | A new thread inherits an earlier thread's login and local storage on a reused port. | Open an isolated profile per verification. |
| Emulators of outside services | One test suite wipes data another suite needs. | Run each suite under `repo-lock.mjs`, so one suite holds the emulator at a time. |
| Simulators and emulators | Two agents drive one device, or an agent opens another project's device. | Claim a device through the harness's device tools. A device that reports it is in use belongs to another thread. |
| Native toolchains | A build lock looks like a hang. | One native build per checkout. |
| Outside services | A test sends a real push notification or email to a real person. | Off in every worktree stack. Verify a real one on the main stack or in staging. |
| Shared staging | Two promotions race, or a test changes data someone is using. | One promotion at a time; announce before use. |
| The tracker | Two agents move one issue. | Only the issue's owner starts and moves it. Subagents leave it alone. |
| The integration branch | Two agents rebase and push at once, and one pushes code that was never checked on top of the other's. | Only `land` pushes, one landing at a time, and it stops for a recheck after any rebase. |

## The environment manager

`starter/tooling/task-env.mjs` is a generic engine, and `task-env.config.mjs` holds the project's part. Its commands:

- **`task up [<name>] [--client-only]`** gives the worktree its own ports from a pool, a copy of the main database if the project has one, and its services. Rerun it freely: it restarts the stack and keeps the ports and database. Without a name, it keeps the worktree's task, or names a new one after the worktree's path. `--client-only` runs only the client, against the main backend.
- **`task stop`** stops what `up` started here. It signals only a process group whose leader still matches the pid and start time it recorded. A group it can't prove is listed and left alone.
- **`task down [<name>]`** stops everything, removes the database copy, returns `.env` to the main checkout's values, and fails with a list if anything remains. Without a name, it takes down the worktree's own task, and does nothing when there is none. With a name, it works from any checkout, also for a task whose worktree is already gone.
- **`dev:status`** reports, read-only, what runs where.

The design choices behind it:

- **One rerunnable command, with no name to choose.** An agent runs `task up` and reads the ports, database name, and log file from what it prints. Two worktrees can't pick the same name by accident.
- **The unsafe default is impossible.** `worktree-setup.sh` copies the main checkout's `.env`, so a fresh worktree points at the main database. The app's env loader must refuse every database and job entry point in a worktree until `up` has run. **This guard matters more than any instruction.** Wire it into your app's config loading: `up` writes the task's name into the worktree's primary env file (the `taskKey` setting), and the loader refuses to start in a linked worktree when that key is missing. A Node app calls `assertTaskEnvironment()` from `task-env.mjs` at startup. An app in another language checks the same key in a few lines.
- **Database copies are local only.** The copy hook refuses a non-local URL, and it acts only on names it generates, so it can never name the main database.
- **Serialize.** `up`, `stop`, and `down` take a repo-wide lock, so two threads can't lease the same port. The lock is a listening socket on a loopback port (`repo-lock.mjs`). The kernel releases it when its holder exits or crashes, so there is no stale lock to detect or recover.
- **Outside services always off.** A task stack never talks to a real third party. See [Tools](tools.md#principles) on one fixed setting.

### Landing

`land` pushes a worktree's commits to the integration branch, one landing at a time across the repo. It refuses a dirty tree, fetches, and lands nothing when there is nothing new. When the integration branch has moved, it rebases and stops with exit code 3 without pushing, because the rebased commit is code nobody has checked. The agent reruns the check, and the verification if the new work touched the same area, then runs `land` again. A rebase conflict aborts cleanly. When the branch adds a migration, `land` runs the project's migration check, which catches two branches that took the same migration number.

After a landing that changes the backend or the schema, the main database and server must match the integration branch again, because the next database copy is made from it. `land` then runs the project's `main:update` command in the main checkout. That command pulls, migrates the main database, and restarts what the change needs. `land` skips it, with a warning, when the main checkout is on another branch or has local changes. `repo.conf` holds the paths that trigger each step.

### Teardown

`worktree-teardown.sh` runs when a thread settles. In T3 Code, `runOnSettle` in `t3.json` registers it. It runs `task down` and stops any other process that listens on a port from inside the worktree, such as a dev server an agent started in the background. It never touches a process whose working directory is elsewhere. It is safe on a worktree that started nothing, so the harness can run it every time.

## Allocating environments

Allocate by what verification does, not only by which files changed:

- **Client-only work** shares the main backend through `--client-only`, but only when verification is read-only or uses accounts and fixtures no other thread uses. Separate ports don't isolate rows.
- **Any backend, migration, or sync change** gets its own full environment.
- **Reuse when safe.** A database copy costs time and memory. Issues that change the schema in the same area are best run one after the other, because their migrations conflict when they land.

## Devices

An agent claims a device by opening it through the harness's device tools, with the device's host id and device id. A device that reports it is in use belongs to another thread, so the agent chooses another. An agent that opens a device without its id may get whatever is booted, which can belong to another project. Name each project's devices so ownership is visible.

## Building it for your project

1. Write the shared-resources list. Walk `docker compose`, the dev scripts, `.env.example`, seed scripts, CI, and the test setup.
2. Fill `task-env.config.mjs`: services and the env keys that hold their ports, the port pool, the env files to rewrite, and the database copy and drop commands.
3. Add the worktree guard to the app's env loading.
4. Fill `worktree-setup.sh` with the gitignored files a worktree needs. Never include signing keys, deploy secrets, or service accounts: a worktree holds short-lived agent work.
5. Register `worktree-setup.sh` and `worktree-teardown.sh` with the harness. In T3 Code, the starter's `t3.json` runs setup when a worktree is created and teardown when its thread settles.
6. Add `main:update`, and fill the Landing section of `repo.conf`: the migration paths and check, and the paths that trigger `main:update`.
7. Copy the resource rules into the full-send skill's Shared resources section.
