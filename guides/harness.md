# The harness

The **harness** is the program that runs the agents: it starts them, gives them tools, and connects them to each other. The patterns in this repo depend on a harness that can do five things:

1. **Dispatch agents from more than one AI lab.** Cross-lab review needs an Anthropic model and an OpenAI model in the same workflow.
2. **Run each thread in its own git worktree**, with a setup script before the agent starts and a teardown script when the thread is done.
3. **Ask the person a question** in a way that reaches them while they are away, so an unattended run can stop for a decision.
4. **Drive the running product**: a browser for web surfaces, and iOS Simulators and Android Emulators for native ones.
5. **Link work to pull requests and watch them.**

## The recommendation: T3 Code

We recommend [T3 Code](https://t3.codes). It does all five things natively:

- `delegate_task` dispatches a child agent on any connected provider and model. `orchestrator_capabilities` lists the models it can use.
- A project's `t3.json` makes new threads start in a worktree, runs the worktree-setup script before the agent starts (`runOnWorktreeCreate`), and runs the teardown script when the thread settles (`runOnSettle`). `t3_thread_organize` settles a thread, and `t3_worktree_handoff` moves a thread from the main checkout into a worktree.
- The question tool reaches the person with the question and the options, and the thread waits for the answer.
- The preview browser (`preview_*` tools) drives web pages in isolated profiles. The device tools (`device_list`, `device_open`, `device_screenshot`, `device_close`) hand out simulators and emulators, and a person can watch them in the Device panel.
- `link_pull_request` and `watch_pull_request` tie pull requests to the thread that made them.
- `t3_thread_launch` starts a new top-level thread, and `html_preview` and `html_render` show a page inside the thread. The next-up skill uses both.

The full-send, review-loop, and next-up skills in `starter/` name these tools directly, because tool names are leading words an agent acts on reliably.

## Using another harness

The principles still hold. Map each capability to what your harness offers, and replace every T3 tool name in the adopted files with yours: the full-send, review-loop, and next-up skills, and the drive skills.

| Capability | T3 Code | Typical alternatives |
| --- | --- | --- |
| Dispatch a child agent | `delegate_task` | Claude Code `Agent` tool; Codex `spawn_agent`; a CLI started in the background (`claude -p`, `codex exec`) |
| Child on another lab's model | `delegate_task` with a target provider | Start the other lab's CLI as a process and read its output |
| Thread in its own worktree | `t3.json` with `defaultThreadEnvMode: "worktree"` and `runOnWorktreeCreate` | `git worktree add`, then run `tooling/worktree-setup.sh` yourself before starting the agent |
| Start a separate thread | `t3_thread_launch` | Give the person the message to paste into a new session |
| Show a picture in the thread | `html_preview`, `html_render` | A Markdown table |
| Teardown when the work is done | `runOnSettle` in `t3.json`, fired by `t3_thread_organize` | Run `tooling/worktree-teardown.sh` yourself, as the last step of the procedure |
| Ask the person while they are away | The question tool | A notification hook, or a questions file the person reads when they return |
| Drive a browser | `preview_*` tools | `playwright-cli`, Playwright MCP |
| Drive a simulator or emulator | `device_*` tools and `agent-device` | `xcrun simctl` and `adb` through an automation tool such as Maestro or Appium |
| Link and watch pull requests | `link_pull_request`, `watch_pull_request` | `gh pr create`, `gh pr checks --watch` |

Without cross-lab dispatch, keep the review step and run it with a different strong model than the one that wrote the code, and with a fresh context. You lose some independence, so weigh a second review angle more heavily.
