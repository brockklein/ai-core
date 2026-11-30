#!/usr/bin/env bash
# Self-test for land.mjs and repo-lock.mjs. Builds a throwaway bare remote, a main checkout on the
# integration branch, a worktree to land from, and a second clone that lands "elsewhere", then walks
# land through nothing-to-land, refusals, a push, a rebase stop, a conflict, the migration check, the
# main-checkout update, and a refusing pre-push hook. Then checks the lock's waiting, crash release,
# and process-group cleanup.
#
# Usage: tooling/test/land.test.sh   (exits non-zero on any failure)
#
# It touches nothing outside its temp directory.
set -uo pipefail

here="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"
tmp="$(cd "$tmp" && pwd -P)"
passed=0
failed=0

cleanup() {
  for pid in $(lsof -t +D "$tmp" 2>/dev/null | sort -u); do kill -9 "$pid" 2>/dev/null; done
  rm -rf "$tmp"
}
trap cleanup EXIT

ok() { passed=$((passed + 1)); echo "  ok    $1"; }
bad() { failed=$((failed + 1)); echo "  FAIL  $1"; [ -n "${2:-}" ] && sed 's/^/        /' <<<"$2"; }

# expect <exit code> <description> <grep pattern for output, or ''> <dir> <command...>
expect() {
  local want="$1" desc="$2" pattern="$3" dir="$4"
  shift 4
  local out status
  out="$(cd "$dir" && "$@" 2>&1)"
  status=$?
  if [ "$status" != "$want" ]; then bad "$desc (exit $status, wanted $want)" "$out"; return; fi
  if [ -n "$pattern" ] && ! grep -Eq -- "$pattern" <<<"$out"; then bad "$desc (no /$pattern/)" "$out"; return; fi
  ok "$desc"
}

check() { if eval "$2"; then ok "$1"; else bad "$1" "condition: $2"; fi; }

g() { git -c user.name=t -c user.email=t@example.com "$@"; }
land() { node tooling/land.mjs "$@"; }
remote_sha() { git -C "$origin" rev-parse dev; }
commit() { # commit <dir> <file> <content>
  mkdir -p "$(dirname "$1/$2")" && printf '%s\n' "$3" >"$1/$2" && g -C "$1" add -A && g -C "$1" commit -qm "area: $2"
}
# elsewhere <file> <content>: another clone lands a commit, so origin/dev moves under the worktree.
elsewhere() { g -C "$other" pull -q --rebase origin dev && commit "$other" "$1" "$2" && git -C "$other" push -q origin HEAD:dev; }

# ---------------------------------------------------------------------------------------------
origin="$tmp/origin.git" repo="$tmp/repo" wt="$tmp/wt" other="$tmp/other" marker="$tmp/main-updated"
git init -q --bare -b dev "$origin"
mkdir -p "$repo/tooling"
cp "$here/land.mjs" "$here/repo-lock.mjs" "$here/repo.conf" "$repo/tooling/"
cat >>"$repo/tooling/repo.conf" <<EOF
MIGRATION_PATHS=("migrations/")
MIGRATION_CHECK_COMMAND='test -z "\$(ls migrations | cut -d_ -f1 | sort | uniq -d)"'
MAIN_UPDATE_PATHS=("server/")
MAIN_UPDATE_COMMAND='echo "\$(git rev-parse --short HEAD)" >>"$marker"'
EOF
printf '.git-hooks-off\n' >"$repo/.gitignore"
(
  cd "$repo" && git init -q -b dev && g add -A && g commit -qm "area: init" &&
    git remote add origin "$origin" && git push -q origin dev && git branch -q -u origin/dev &&
    git worktree add -q "$wt" -b work origin/dev && git clone -q "$origin" "$other"
) || { echo "could not build the test repos"; exit 1; }

echo "land"
expect 0 "nothing to land" "nothing to land" "$wt" land
echo dirty >"$wt/scratch"
expect 1 "refuses uncommitted changes" "uncommitted changes" "$wt" land
rm "$wt/scratch"
expect 2 "refuses an unknown flag" "usage" "$wt" land --force

commit "$wt" app/a.txt one
before="$(remote_sha)"
expect 0 "dry run says what it would do" "Would push 1 commit" "$wt" land --dry-run
check "dry run pushed nothing" "[ \"\$(remote_sha)\" = $before ]"
expect 0 "lands a commit" "Landed" "$wt" land
check "the remote has it" "[ \"\$(remote_sha)\" = \"\$(git -C $wt rev-parse HEAD)\" ]"
check "no main update for paths outside MAIN_UPDATE_PATHS" "[ ! -e $marker ]"

echo "rebase stop"
elsewhere app/b.txt elsewhere
commit "$wt" app/c.txt mine
mine="$(git -C "$wt" rev-parse HEAD)"
before="$(remote_sha)"
git -C "$repo" config rebase.updateRefs true
git -C "$repo" branch parked "$mine"
expect 3 "rebases onto a moved branch and stops" "did not push" "$wt" land
check "the rebase leaves other branches alone, even with rebase.updateRefs" "[ \"\$(git -C $repo rev-parse parked)\" = $mine ]"
git -C "$repo" config --unset rebase.updateRefs
check "nothing was pushed" "[ \"\$(remote_sha)\" = $before ]"
check "HEAD is rebased onto the remote" "git -C $wt merge-base --is-ancestor $before HEAD && [ \"\$(git -C $wt rev-parse HEAD)\" != $mine ]"
expect 0 "the rerun lands" "Landed" "$wt" land

echo "conflict"
elsewhere app/a.txt theirs
commit "$wt" app/a.txt ours
mine="$(git -C "$wt" rev-parse HEAD)"
expect 1 "a conflicting rebase is refused" "conflicted, so it was aborted" "$wt" land
check "the rebase was aborted and HEAD kept" "[ ! -d $repo/.git/worktrees/wt/rebase-merge ] && [ \"\$(git -C $wt rev-parse HEAD)\" = $mine ]"
g -C "$wt" reset -q --hard origin/dev

echo "migrations"
elsewhere migrations/002_theirs.sql x
commit "$wt" migrations/002_mine.sql y
expect 1 "a rebase that duplicates a migration number is refused" "renumber yours" "$wt" land
g -C "$wt" mv migrations/002_mine.sql migrations/003_mine.sql && g -C "$wt" commit -qm "area: renumber"
expect 0 "the renumbered migration lands" "Landed" "$wt" land

echo "main checkout update"
commit "$wt" server/api.txt v1
expect 0 "lands a server change and updates main" "main checkout is updated" "$wt" land
check "MAIN_UPDATE_COMMAND ran in the main checkout" "[ -s $marker ]"
rm "$marker"
echo local >"$repo/untracked"
commit "$wt" server/api.txt v2
expect 0 "skips the update while main has local changes" "did not update the main checkout" "$wt" land
check "MAIN_UPDATE_COMMAND did not run" "[ ! -e $marker ]"
rm "$repo/untracked"

echo "pre-push refusal"
mkdir "$tmp/hooks" && printf '#!/bin/sh\necho "hook says no"\nexit 1\n' >"$tmp/hooks/pre-push" && chmod +x "$tmp/hooks/pre-push"
git -C "$repo" config core.hooksPath "$tmp/hooks"
commit "$wt" app/d.txt refused
before="$(remote_sha)"
expect 1 "a refused push fails land" "push to origin/dev was refused" "$wt" land
check "nothing was pushed" "[ \"\$(remote_sha)\" = $before ]"
git -C "$repo" config --unset core.hooksPath

# ---------------------------------------------------------------------------------------------
echo "repo-lock"
lock() { node tooling/repo-lock.mjs "$@"; }
expect 2 "refuses a missing command" "usage" "$wt" lock demo --
expect 7 "passes the command's exit code" "" "$wt" lock demo -- sh -c 'exit 7'
(cd "$repo" && exec node tooling/repo-lock.mjs demo -- sleep 30 >/dev/null 2>&1) &
holder=$!
sleep 0.7
expect 1 "another worktree waits, then names the holder" "still held by pid" "$wt" lock demo --wait 1 -- true
expect 0 "another namespace is free" "" "$wt" lock other --wait 1 -- true
kill -9 "$holder" 2>/dev/null
wait "$holder" 2>/dev/null
expect 0 "a killed holder releases the lock at once" "" "$wt" lock demo --wait 1 -- true

(cd "$wt" && exec node tooling/repo-lock.mjs demo -- bash -c "sleep 30 & echo \$! >$tmp/grandchild; wait" >/dev/null 2>&1) &
holder=$!
for _ in $(seq 1 50); do [ -s "$tmp/grandchild" ] && break; sleep 0.1; done
grandchild="$(cat "$tmp/grandchild")"
kill -TERM "$holder"
wait "$holder"
check "SIGTERM ends the whole process group" "! kill -0 $grandchild 2>/dev/null"
expect 0 "and releases the lock" "" "$wt" lock demo --wait 1 -- true
ports='import { lockPort } from "./tooling/repo-lock.mjs"
let clash = 0
for (let i = 0; i < 20000; i++) {
  const dir = `/repos/r${i}`, task = lockPort("task", dir), land = lockPort("land", dir)
  if (task === land || [`ns${i}`, "emulators"].some((ns) => [task, land].includes(lockPort(ns, dir)))) clash++
}
console.log(`clashes ${clash}`)'
expect 0 "task and land never share a port, and no other namespace takes theirs" "^clashes 0$" "$wt" node --input-type=module -e "$ports"
connect='import net from "node:net"; import { withRepoLock, lockPort, mainCheckoutDir } from "./tooling/repo-lock.mjs"
const dir = mainCheckoutDir()
await withRepoLock("conn", dir, async () => {
  const c = net.connect(lockPort("conn", dir), "127.0.0.1"); c.on("error", () => {})
  await new Promise((r) => setTimeout(r, 300))
})
console.log("released")'
expect 0 "a connection to the lock can't keep it held" "released" "$wt" perl -e 'alarm 10; exec @ARGV' node --input-type=module -e "$connect"

echo
echo "$passed passed, $failed failed"
[ "$failed" = 0 ]
