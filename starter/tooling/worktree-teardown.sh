#!/usr/bin/env bash
# Stops what a worktree left running, so a finished thread leaves the machine as it found it. Your
# agent harness runs it when a worktree's thread settles (in T3 Code, `runOnSettle` in t3.json),
# and anyone can run it by hand in a worktree.
#
# Usage: tooling/worktree-teardown.sh   (from anywhere inside the worktree)
#
# It is safe to run on any worktree, including one that never started anything:
#   1. In the main checkout it does nothing and exits 0.
#   2. `task-env.mjs down` takes down this worktree's task: its services, its database copy, and
#      its port leases. With no task, it does nothing.
#   3. It stops every other process that listens on a TCP port and whose working directory is
#      inside this worktree, such as a dev server an agent started in the background. SIGTERM first,
#      then SIGKILL for any still there after 5 seconds. A process whose directory is elsewhere,
#      including a worktree or repo nested inside this one, is never touched.
#   4. When step 2 failed, it runs `down` again: a stray listener on a task port makes `down` keep
#      the task, and step 3 has stopped it.
# It exits non-zero, listing what is left, when anything could not be stopped.
#
# The worktree folder and its branch are the harness's to remove. This script leaves both.
set -uo pipefail

root="$(git rev-parse --show-toplevel)"
main="$(dirname "$(git rev-parse --path-format=absolute --git-common-dir)")"
root="$(cd "$root" && pwd -P)"

if [ "$root" = "$(cd "$main" && pwd -P)" ]; then
  echo "worktree-teardown: this is the main checkout; nothing to tear down."
  exit 0
fi

cd "$root"
status=0

# FILL: if the project has no task-env (no long-running services), make this function `:`.
take_down_task() { node tooling/task-env.mjs down; }

# FILL: anything else a settled worktree must stop that a TCP listener sweep can't find, such as a
# file watcher with no port. Stop only what you can prove belongs to this worktree.

# A process is this worktree's when git, asked from its working directory, names this worktree as
# the top level. A worktree or repo nested inside this one answers with its own path, so its
# listeners belong to someone else. lsof escapes unusual characters in a path (a newline becomes
# `\n`), so a path with a backslash may name a different directory; leave its process alone.
inside() {
  local top
  [[ "$1" == *\\* ]] && return 1
  [ "$1" = "$root" ] || [[ "$1" == "$root/"* ]] || return 1
  top="$(git -C "$1" rev-parse --show-toplevel 2>/dev/null)" || return 1
  [ "$(cd "$top" && pwd -P)" = "$root" ]
}
cwd_of() { lsof -a -p "$1" -d cwd -Fn 2>/dev/null | sed -n 's/^n//p' | head -1; }
ours() {
  local pid cwd
  for pid in $(lsof -nP -iTCP -sTCP:LISTEN -t 2>/dev/null | sort -u); do
    cwd="$(cwd_of "$pid")"
    [ -n "$cwd" ] && inside "$cwd" && echo "$pid"
  done
}

take_down_task
task_status=$?

if command -v lsof >/dev/null 2>&1; then
  pids="$(ours)"
  if [ -n "$pids" ]; then
    for pid in $pids; do
      echo "worktree-teardown: stopping pid $pid ($(ps -o comm= -p "$pid" 2>/dev/null | xargs basename 2>/dev/null)), which listens from inside this worktree"
      kill -TERM "$pid" 2>/dev/null || true
    done
    for _ in $(seq 1 50); do
      [ -z "$(ours)" ] && break
      sleep 0.1
    done
    for pid in $(ours); do kill -KILL "$pid" 2>/dev/null || true; done
    sleep 0.2
    left="$(ours)"
    if [ -n "$left" ]; then
      echo "worktree-teardown: still listening from inside this worktree: pid $(echo $left | tr ' ' ',')" >&2
      status=1
    fi
  fi
else
  echo "worktree-teardown: lsof is not installed, so listeners from this worktree were not checked." >&2
  status=1
fi

# A stray listener on one of the task's ports makes `down` keep the task. The sweep has stopped it,
# so try again.
if [ "$task_status" != 0 ]; then
  echo "worktree-teardown: trying task-env down again after the sweep."
  take_down_task || status=1
fi

[ "$status" = 0 ] && echo "worktree-teardown: nothing from this worktree is left running."
exit "$status"
