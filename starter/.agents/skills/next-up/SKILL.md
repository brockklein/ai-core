---
name: next-up
description: Recommend what the user should dispatch, review, or decide next, in one picture.
disable-model-invocation: true
---

# Next up

Agents build; the user's attention is the scarce resource. Find where it is worth most right now, and explain it so they can choose without opening an issue.

## 1. Get the focus

The **focus** is the outcome the user is working toward now. Take it from their message, or from the tracker's active milestone, epic, or pinned issue. If neither states one, ask for it in one question before you rank anything, and offer to record the answer in the tracker. When the focus changes, sort everything again.

## 2. Gather

Follow the project's `AGENTS.md`, including its rules for reading data. Later in the same thread, refresh only what changed.

- **Issues:** every open issue, with its description, status, links, and comments, per the [tracker](../issue-tracker/SKILL.md) skill. Order and decisions often exist only in prose. Read in full only the issues you may recommend.
- **Threads:** agent threads that are running, or that finished in the last two days. Read the end of each for what it built and any decision it left for the user. Where a thread and its issue disagree, trust the newer one.
- **Code:** fetch the integration branch and search it for each candidate, because an issue can stay open after its code lands. Say so when the search is inconclusive.
- **Live state:** where the project allows it, count what is waiting on a person or has never run.
- **Deadlines:** a meeting or date the work feeds. Surface a real one even when it is outside the focus.

## 3. Pick

Choose the best candidate of each kind that serves the focus:

- **Dispatch:** the spec is finished, nothing it depends on is open, and running work will not collide with it. Work that lacks only the user's approval counts, because their part is one read.
- **Review:** landed work nobody has tried, when what the user learns could change what they decide or dispatch next. Prefer work that later work builds on, or that has never met real data or a real service.
- **Decide:** a decision that no running work and no other open decision could change. Prefer the one that frees the most other work. A step of the focus that no issue covers is a candidate too.

Everything else waits. Note what looks built already, so the user can close it.

## 4. Present

**Show one picture** from the [next moves](next-moves.html) template: a row each for Dispatch, Review, and Decide, in that order, leaving out a kind with no good candidate. Replace all of the example content. Show it with `html_preview` and `html_render`; without them, use a table with the same columns.

- Keep each box to one or two short lines, with real cases and counts from the project.
- For a dispatch, give the result and the risk the user accepts. For a review, give the question it answers. For a decision, give two or three options with what each leads to, and mark your pick.

**Then reply in at most 60 words**, adding only what the picture does not say: any fact they need first, which row to start with when it is not the first, what can happen together, what else is ready, a count of what waits, and how to answer. For example:

> No agents are running. An agent can build 1 while you do 2 and 3. Also ready: a fix for duplicate cards (LIB-31). 14 other items can wait.
>
> Reply **go 1**, **3A**, or a number to see more.

**Give detail only when they ask for a number**, for that item alone, in about 150 words: what happens today, what would change, what you need from them, and your main caution. For a decision, include a rough answer they can correct.

The user has read none of the issues. Name work by what it does for a person, with the linked key after it, and separate what an issue states from what you infer.

When they pick something else, ask why if they did not say. Propose an edit to the focus or to this skill when the reason would apply again.

## 5. Act on the choice

- **Dispatch.** "Go" authorizes one agent for one issue, and counts as the user invoking [full-send](../full-send/SKILL.md) on it. If they have not seen what they would be approving, show them first. Launch a thread in a new worktree (`t3_thread_launch`) with `$full-send <KEY>` as the whole message, and give them its link. If you want to add instructions, the issue is not ready: propose the change to the issue instead.
- **Review.** Walk them through it one step at a time, and collect what they notice. Each finding feeds the next decision or becomes a new issue.
- **Decide.** Settle it here when it is small. Otherwise their choice authorizes one new thread to define it. That thread has seen none of this conversation, so its first message must stand alone: the decision and why it matters now, what is settled and what you only recommend, and what to read first. Tell it to work through the decision with the user in rounds of questions, and to stop at a draft of the issue for their approval, before any code or tracker change.

The tracker is the only record of the work. Change an issue, its status, or its links only after the user approves that change.
