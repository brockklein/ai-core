#!/usr/bin/env bash
# Self-test for the task environment tooling. Builds a throwaway repo with worktrees, gives it a
# config with one trivial HTTP service and a fake database (a directory per database, so the
# database path runs without a Postgres), and walks up -> status -> stop -> up -> down, plus the
# refusals and the cross-worktree guarantees.
#
# Usage: tooling/test/task-env.test.sh   (exits non-zero on any failure)
#
# It touches nothing outside its temp directory, and kills what it started on exit.
set -uo pipefail

here="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d)"
tmp="$(cd "$tmp" && pwd -P)"
repo="$tmp/repo"
dbs="$tmp/dbs"
pool_first=$((47000 + (RANDOM % 40) * 20))
main_port=$((pool_first - 1))
passed=0
failed=0
strays=()

cleanup() {
  for pid in ${strays[@]+"${strays[@]}"}; do kill "$pid" 2>/dev/null; done
  # Anything the tests started runs from inside $tmp.
  for pid in $(lsof -t +D "$tmp" 2>/dev/null | sort -u); do kill -9 "$pid" 2>/dev/null; done
  chmod -R u+w "$tmp" 2>/dev/null
  rm -rf "$tmp"
}
trap cleanup EXIT

ok() { passed=$((passed + 1)); echo "  ok    $1"; }
bad() { failed=$((failed + 1)); echo "  FAIL  $1"; [ -n "${2:-}" ] && sed 's/^/        /' <<<"$2"; }

# expect <0|1> <description> <grep pattern for output, or ''> <dir> <command...>
expect() {
  local want="$1" desc="$2" pattern="$3" dir="$4"
  shift 4
  local out status
  out="$(cd "$dir" && "$@" 2>&1)"
  status=$?
  if [ "$want" = 0 ] && [ "$status" != 0 ]; then bad "$desc (exit $status)" "$out"; return; fi
  if [ "$want" = 1 ] && [ "$status" = 0 ]; then bad "$desc (expected failure)" "$out"; return; fi
  if [ -n "$pattern" ] && ! grep -Eq -- "$pattern" <<<"$out"; then bad "$desc (no /$pattern/)" "$out"; return; fi
  ok "$desc"
}

check() { if eval "$2"; then ok "$1"; else bad "$1" "condition: $2"; fi; }

envval() { sed -n "s/^$2=//p" "$1/.env" | tail -1; }
answers() { node -e "fetch('http://127.0.0.1:$1').then(r=>r.text()).then(t=>{process.stdout.write(t)},()=>process.exit(1))"; }
listening() { lsof -nP -iTCP:"$1" -sTCP:LISTEN -t >/dev/null 2>&1; }

task() { node tooling/task-env.mjs "$@"; }
status() { node tooling/dev-status.mjs; }

# ---------------------------------------------------------------------------------------------
echo "Setting up $repo"
mkdir -p "$repo/tooling" "$dbs/main"
echo "precious" >"$dbs/main/rows"
cp "$here/task-env.mjs" "$here/repo-lock.mjs" "$here/dev-status.mjs" "$here/worktree-setup.sh" "$here/worktree-teardown.sh" "$repo/tooling/"
cat >"$repo/tooling/task-env.config.mjs" <<'EOF'
import { cpSync, existsSync, renameSync, rmSync } from 'node:fs'
import path from 'node:path'

// A "database" is a directory beside the one the URL names: file:///…/dbs/main.
const dir = (url, name) => path.join(path.dirname(new URL(url).pathname), name)

export default {
  envFiles: ['.env'],
  taskKey: 'TASK_ENV',
  portPool: { first: POOL_FIRST, count: 20 },
  services: [
    {
      name: 'web',
      command:
        "exec node -e \"require('http').createServer((q, s) => s.end(process.cwd())).listen(process.env.PORT)\"",
      cwd: '.',
      env: { '.env': { PORT: String, PUBLIC_URL: (p) => `http://localhost:${p}` } },
      defaultPort: MAIN_PORT,
      client: true,
      readySeconds: 20,
    },
  ],
  envOverrides: { '.env': { MAILER: 'console' } },
  database: {
    urlKey: 'DATABASE_URL',
    isLocalDatabaseUrl: (url) => url.startsWith('file:///'),
    nameOf: (url) => path.basename(new URL(url).pathname),
    withName: (url, name) => new URL(name, url).toString(),
    exists: ({ url, name }) => existsSync(dir(url, name)),
    copy: ({ url, source, target }) => cpSync(dir(url, source), dir(url, target), { recursive: true }),
    rename: ({ url, from, to }) => renameSync(dir(url, from), dir(url, to)),
    drop: ({ url, name }) => rmSync(dir(url, name), { recursive: true, force: true }),
  },
}
EOF
sed -i.bak -e "s/POOL_FIRST/$pool_first/" -e "s/MAIN_PORT/$main_port/" "$repo/tooling/task-env.config.mjs"
rm "$repo/tooling/task-env.config.mjs.bak"

cat >"$repo/.env" <<EOF
# main checkout
PORT=$main_port
PUBLIC_URL=http://localhost:$main_port
DATABASE_URL=file://$dbs/main
MAILER=smtp
SECRET="kept as is"
EOF
printf '.env\n.task/\n' >"$repo/.gitignore"
main_env_before="$(cat "$repo/.env")"
(
  cd "$repo" && git init -q -b main && git add -A &&
    git -c user.name=t -c user.email=t@example.com commit -qm init &&
    for w in a b c d e; do git worktree add -q "$tmp/wt-$w" -b "$w"; done
) || { echo "could not build the test repo"; exit 1; }
a="$tmp/wt-a" b="$tmp/wt-b" c="$tmp/wt-c" d="$tmp/wt-d" e="$tmp/wt-e"

# ---------------------------------------------------------------------------------------------
echo "worktree-setup.sh"
expect 1 "refuses in the main checkout" "main checkout" "$repo" bash tooling/worktree-setup.sh
for w in "$a" "$b" "$c" "$d" "$e"; do (cd "$w" && bash tooling/worktree-setup.sh >/dev/null 2>&1); done
check "copies .env into the worktree" "[ \"\$(envval $a PORT)\" = $main_port ]"
expect 0 "keeps an existing file on rerun" "Keeping the existing .env" "$a" bash tooling/worktree-setup.sh

echo "guard for app code"
guard='import("./tooling/task-env.mjs").then(m => m.assertTaskEnvironment(process.cwd()))'
expect 1 "assertTaskEnvironment refuses a worktree before up" "no task environment" "$a" node -e "$guard"
expect 0 "assertTaskEnvironment allows the main checkout" "" "$repo" node -e "$guard"

# ---------------------------------------------------------------------------------------------
echo "up"
expect 1 "up refuses in the main checkout" "main checkout" "$repo" task up alpha
expect 1 "up refuses a bad name" "not usable" "$a" task up Alpha
expect 0 "up alpha in worktree a" "Task alpha is up" "$a" task up alpha
port_a="$(envval "$a" PORT)"
check "port comes from the pool" "[ $port_a -ge $pool_first ] && [ $port_a -lt $((pool_first + 20)) ]"
check "service answers from worktree a" "[ \"\$(answers $port_a)\" = \"$a\" ]"
check ".env names the task, its database, and the override" \
  "[ \"\$(envval $a TASK_ENV)\" = alpha ] && [ \"\$(envval $a DATABASE_URL)\" = file://$dbs/main_alpha ] && [ \"\$(envval $a MAILER)\" = console ]"
check "unmanaged keys and comments survive" "grep -q '^SECRET=\"kept as is\"' $a/.env && grep -q '^# main checkout' $a/.env"
check "database copied" "[ -f $dbs/main_alpha/rows ] && [ ! -e $dbs/main_alpha_copying ]"
check "pids recorded with start times" "grep -Eq '^[0-9]+ web .+' $a/.task/pids"
check "main checkout .env untouched" "[ \"\$(cat $repo/.env)\" = \"\$main_env_before\" ]"
expect 0 "assertTaskEnvironment allows the worktree after up" "" "$a" node -e "$guard"

echo "status"
expect 0 "status in a shows its own process" "web: running on port $port_a" "$a" status
expect 0 "status shows task and database" "Database: main_alpha" "$a" status
expect 0 "status in main names the free main port" "web: not running \\(port $main_port free\\)" "$repo" status
# Point worktree e's .env at a's port, as a stale copy would.
sed -i.bak "s/^PORT=.*/PORT=$port_a/" "$e/.env" && rm "$e/.env.bak"
expect 0 "status names another checkout holding the port" "port $port_a is held by pid [0-9]+ .*in $a" "$e" status

echo "uniqueness across worktrees"
expect 1 "another worktree can't take the same name" "belongs to the worktree at $a" "$b" task up alpha
expect 1 "down from another worktree is refused while a exists" "run down there" "$b" task down alpha
# c and d start at the same moment; the lock makes the second see the first's lease.
(cd "$c" && task up gamma >"$tmp/c.out" 2>&1; echo $? >"$tmp/c.status") &
(cd "$d" && task up delta >"$tmp/d.out" 2>&1; echo $? >"$tmp/d.status") &
wait
port_c="$(envval "$c" PORT)" port_d="$(envval "$d" PORT)"
check "concurrent ups both succeed" "[ \"\$(cat $tmp/c.status)\$(cat $tmp/d.status)\" = 00 ]"
check "concurrent ups get distinct ports" "[ $port_c != $port_d ] && [ $port_c != $port_a ] && [ $port_d != $port_a ]"
expect 0 "list shows every task" "alpha .*gamma|delta" "$repo" bash -c "node tooling/task-env.mjs list | tr '\n' ' '"
ln -s "$repo/tooling" "$tmp/tooling-link"
expect 0 "runs when invoked through a symlinked path" "alpha" "$repo" node "$tmp/tooling-link/task-env.mjs" list

echo "lock"
(cd "$repo" && exec node tooling/repo-lock.mjs task -- sleep 300 >/dev/null 2>&1) &
holder=$!
strays+=("$holder")
sleep 0.7
expect 1 "waits on a live holder, then gives up naming it" "still held by pid" "$a" env TASK_ENV_LOCK_WAIT_SECONDS=1 node tooling/task-env.mjs stop
kill -9 "$holder"
wait "$holder" 2>/dev/null
expect 0 "runs as soon as the holder dies" "Stopped" "$d" task stop

# ---------------------------------------------------------------------------------------------
echo "stop"
sleep 300 &
stranger=$!
disown "$stranger"
strays+=("$stranger")
# A recorded pid that is now someone else's process (same pid, other start time).
echo "$stranger web Thu Jan  1 00:00:00 1970" >>"$a/.task/pids"
expect 0 "stop a" "Stopped" "$a" task stop
check "a's service is gone" "! listening $port_a"
check "a process whose pid was reused is left alone" "kill -0 $stranger"
check "pids file removed" "[ ! -e $a/.task/pids ]"
check "env, database, and lease kept" "[ \"\$(envval $a TASK_ENV)\" = alpha ] && [ -d $dbs/main_alpha ]"
expect 1 "stop refuses in the main checkout" "worktree" "$repo" task stop

echo "up again"
echo "edited" >"$dbs/main_alpha/rows"
expect 0 "rerun up alpha" "Task alpha is up" "$a" task up alpha
check "keeps its port" "[ \"\$(envval $a PORT)\" = $port_a ] && answers $port_a >/dev/null"
check "keeps its database (no recopy)" "[ \"\$(cat $dbs/main_alpha/rows)\" = edited ]"
expect 0 "rerun up while running restarts it" "Task alpha is up" "$a" task up alpha
expect 1 "up refuses a second name in the same worktree" "down alpha" "$a" task up other
expect 1 "up refuses switching mode" "another mode" "$a" task up alpha --client-only

echo "down"
expect 0 "down alpha" "nothing is left" "$a" task down alpha
check "service stopped" "! listening $port_a"
check "task database dropped, main kept" "[ ! -e $dbs/main_alpha ] && [ \"\$(cat $dbs/main/rows)\" = precious ]"
check ".env back to the main checkout's values" \
  "[ \"\$(envval $a PORT)\" = $main_port ] && [ \"\$(envval $a MAILER)\" = smtp ] && [ -z \"\$(envval $a TASK_ENV)\" ] && [ \"\$(envval $a DATABASE_URL)\" = file://$dbs/main ]"
check ".task removed" "[ ! -e $a/.task ]"
expect 1 "app guard refuses again after down" "no task environment" "$a" node -e "$guard"

echo "names from the worktree"
expect 0 "up with no name names the task after the worktree" "Task wt_wt_a_[0-9a-f]{6} is up" "$a" task up
derived="$(envval "$a" TASK_ENV)"
expect 0 "up with no name keeps the worktree's task" "Task $derived is up" "$a" task up
expect 0 "down with no name takes down the worktree's task" "Task $derived is down" "$a" task down
expect 0 "down with no name and no task does nothing" "has no task" "$a" task down
expect 1 "down with no name refuses in the main checkout" "name the task" "$repo" task down
printf 'TASK_ENV=\n' >>"$a/.env"
expect 0 "a blank task key counts as no task" "Task $derived is up" "$a" task up
sed -i.bak '/^TASK_ENV=/d' "$a/.env" && rm "$a/.env.bak"
expect 0 "down with no name finds a task by its lease when the env lost the key" "Task $derived is down" "$a" task down
check "and releases that lease" "! grep -q $derived $repo/.git/task-env/leases.json"
check "the derived task's database is gone" "[ ! -e $dbs/main_$derived ]"

echo "worktree-teardown.sh"
serve() { # serve <dir> <port>: a stray listener whose working directory is <dir>
  (cd "$1" && exec node -e "require('http').createServer((q, s) => s.end('x')).listen($2)") >/dev/null 2>&1 &
  strays+=("$!")
  disown "$!"
  for _ in $(seq 1 50); do listening "$2" && break; sleep 0.1; done
}
expect 0 "does nothing in the main checkout" "main checkout" "$repo" bash tooling/worktree-teardown.sh
expect 0 "runs on a worktree that never started anything" "nothing from this worktree is left" "$a" bash tooling/worktree-teardown.sh
expect 0 "up before teardown" "is up" "$a" task up
port_a="$(envval "$a" PORT)"
mkdir -p "$a/sub"
serve "$a/sub" "$((pool_first - 3))"
serve "$tmp" "$((pool_first - 4))"
(cd "$repo" && git worktree add -q "$a/nested" -b nested >/dev/null 2>&1)
serve "$a/nested" "$((pool_first - 5))"
mkdir "$a/other-repo" && git -C "$a/other-repo" init -q
serve "$a/other-repo" "$((pool_first - 6))"
# lsof shows a newline in a path as a literal \n, which here also names an ordinary directory.
odd="$a/x"$'\n'"y" decoy="$a/x\ny"
mkdir "$odd" "$decoy" && git -C "$odd" init -q
serve "$odd" "$((pool_first - 7))"
expect 0 "tears the worktree down" "nothing from this worktree is left" "$a" bash tooling/worktree-teardown.sh
check "the task is down" "[ -z \"\$(envval $a TASK_ENV)\" ] && ! listening $port_a"
check "a stray listener inside the worktree is stopped" "! listening $((pool_first - 3))"
check "a listener outside the worktree is left alone" "listening $((pool_first - 4))"
check "a listener in a worktree nested inside it is left alone" "listening $((pool_first - 5))"
check "a listener in a repo nested inside it is left alone" "listening $((pool_first - 6))"
check "a listener whose path lsof escapes is left alone" "listening $((pool_first - 7))"
rm -rf "$a/other-repo" "$odd" "$decoy"
(cd "$repo" && git worktree remove --force "$a/nested")
expect 0 "up, then stop, before a stray takes the task's port" "is up" "$a" task up
port_a="$(envval "$a" PORT)"
(cd "$a" && task stop >/dev/null 2>&1)
serve "$a/sub" "$port_a"
expect 0 "teardown takes the task down after stopping a stray on its port" "nothing from this worktree is left" "$a" bash tooling/worktree-teardown.sh
check "the task's lease is released" "! grep -q wt_wt_a_ $repo/.git/task-env/leases.json"

echo "orphans and deleted worktrees"
mkdir "$dbs/main_orphan"
expect 1 "up refuses a database no worktree holds" "exists and no worktree holds it" "$a" task up orphan
expect 0 "down clears an orphan database" "nothing is left" "$a" task down orphan
check "orphan database gone" "[ ! -e $dbs/main_orphan ]"

expect 0 "up beta in worktree b" "Task beta is up" "$b" task up beta
port_b="$(envval "$b" PORT)"
(cd "$repo" && git worktree remove --force "$b")
check "beta keeps running after its worktree is deleted" "listening $port_b"
expect 1 "up elsewhere refuses a leased name whose worktree is gone" "is gone" "$a" task up beta
chmod 555 "$dbs"
expect 1 "down exits non-zero and lists what is left" "database main_beta" "$repo" task down beta
check "a failed down keeps the lease" "grep -q '\"beta\"' $repo/.git/task-env/leases.json"
chmod 755 "$dbs"
expect 0 "down from the main checkout clears the deleted worktree's task" "nothing is left" "$repo" task down beta
check "its processes and database are gone" "! listening $port_b && [ ! -e $dbs/main_beta ]"

echo "non-local database"
sed -i.bak "s#^DATABASE_URL=.*#DATABASE_URL=postgres://db.example.com/main#" "$repo/.env" && rm "$repo/.env.bak"
expect 1 "refuses a database that is not local" "not on this machine" "$a" task up zeta
sed -i.bak "s#^DATABASE_URL=.*#DATABASE_URL=file://$dbs/main#" "$repo/.env" && rm "$repo/.env.bak"

echo "client only"
expect 0 "up --client-only" "client only" "$a" task up kappa --client-only
check "no database for a client-only task" "[ ! -e $dbs/main_kappa ] && [ \"\$(envval $a DATABASE_URL)\" = file://$dbs/main ]"
expect 0 "down a client-only task" "nothing is left" "$a" task down kappa

echo "env files per service, and only inside the worktree"
# Worktree e gets a second env file and a second service whose PORT lives there.
node - "$e/tooling/task-env.config.mjs" "$((pool_first - 2))" <<'EOF'
const fs = require('fs')
const [file, port] = process.argv.slice(2)
const api = `    {
      name: 'api',
      command: "exec node -e \\"require('http').createServer((q, s) => s.end('api')).listen(process.env.PORT)\\"",
      cwd: '.',
      env: { 'config/.env': { PORT: String } },
      defaultPort: ${port},
      readySeconds: 20,
    },
  ],`
const text = fs.readFileSync(file, 'utf8')
  .replace("envFiles: ['.env']", "envFiles: ['.env', 'config/.env']")
  .replace(/\n  \],/, `\n${api}`)
fs.writeFileSync(file, text)
EOF
mkdir "$repo/config"
printf 'PORT=5999\n' >"$repo/config/.env"
ln -s "$repo/config" "$e/config"
e_env_before="$(cat "$e/.env")"
expect 1 "up refuses an env file whose directory leads out of the worktree" "outside this worktree" "$e" task up epsilon
check "the refusal changed no env file" "[ \"\$(cat $repo/config/.env)\" = PORT=5999 ] && [ \"\$(cat $e/.env)\" = \"\$e_env_before\" ]"
check "the refusal took no lease or database" "! grep -q epsilon $repo/.git/task-env/leases.json && [ ! -e $dbs/main_epsilon ]"
rm "$e/config"
expect 0 "up with two services that both use PORT" "Task epsilon is up" "$e" task up epsilon
port_web="$(envval "$e" PORT)" port_api="$(sed -n 's/^PORT=//p' "$e/config/.env")"
check "each service gets the PORT from its own env file" "[ $port_web != $port_api ] && [ \"\$(answers $port_web)\" = \"$e\" ] && [ \"\$(answers $port_api)\" = api ]"
check "main checkout's config/.env untouched" "[ \"\$(cat $repo/config/.env)\" = PORT=5999 ]"
expect 0 "down epsilon" "nothing is left" "$e" task down epsilon
check "down restores config/.env from the main checkout" "[ \"\$(cat $e/config/.env)\" = PORT=5999 ]"

(cd "$d" && task down delta >/dev/null 2>&1)
(cd "$c" && task down gamma >/dev/null 2>&1)
check "every lease released" "[ \"\$(node $repo/tooling/task-env.mjs list)\" = 'No tasks.' ]"
check "main database never touched" "[ \"\$(ls $dbs)\" = main ] && [ \"\$(cat $dbs/main/rows)\" = precious ]"

echo
echo "$passed passed, $failed failed"
[ "$failed" = 0 ]
