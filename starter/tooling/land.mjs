#!/usr/bin/env node
/**
 * Lands this checkout's commits on the integration branch, one landing at a time across every
 * worktree of the repo:
 *
 *   node tooling/land.mjs [--dry-run]
 *
 * Holding the repo-wide `land` lock (repo-lock.mjs), it:
 *   1. Refuses a dirty working tree or a rebase, merge, or cherry-pick in progress.
 *   2. Fetches the integration branch, and exits 0 when HEAD has nothing it lacks.
 *   3. When the integration branch has moved past this branch's base, rebases onto it, runs
 *      MIGRATION_CHECK_COMMAND if the branch changes MIGRATION_PATHS, and exits 3 WITHOUT pushing.
 *      The rebased commit is new code: rerun the checks, and verification if upstream changed the
 *      same area, then run land again. A conflict aborts the rebase and leaves HEAD as it was.
 *   4. Otherwise runs MIGRATION_CHECK_COMMAND if needed, pushes HEAD to the integration branch
 *      (where the pre-push hook runs CHECK_COMMAND), and, when the landed commits change
 *      MAIN_UPDATE_PATHS, runs MAIN_UPDATE_COMMAND in the main checkout, so the main database and
 *      server match the integration branch before the next task copies from them. The update holds
 *      task-env's `task` lock, so no `task up` copies the main database mid-update. It skips that
 *      update, with a warning, when the main checkout is on another branch or has local changes.
 *
 * Exit codes: 0 landed or nothing to land, 1 refused or failed, 2 bad usage, 3 rebased and not
 * pushed.
 *
 * Settings come from tooling/repo.conf: REMOTE, INTEGRATION_BRANCH, MIGRATION_PATHS,
 * MIGRATION_CHECK_COMMAND, MAIN_UPDATE_PATHS, MAIN_UPDATE_COMMAND. Node >= 22, no dependencies.
 *
 * Self-test: tooling/test/land.test.sh
 */

import { spawnSync } from 'node:child_process'
import { existsSync, realpathSync } from 'node:fs'
import path from 'node:path'
import { fileURLToPath } from 'node:url'
import { mainCheckoutDir, withRepoLock } from './repo-lock.mjs'

const HERE = path.dirname(fileURLToPath(import.meta.url))
const USAGE = 'usage: node tooling/land.mjs [--dry-run]'
export const EXIT_REBASED = 3

class LandError extends Error {}
const fail = (message) => {
  throw new LandError(message)
}

const IN_PROGRESS = [
  ['rebase-merge', 'rebase'],
  ['rebase-apply', 'rebase'],
  ['MERGE_HEAD', 'merge'],
  ['CHERRY_PICK_HEAD', 'cherry-pick'],
  ['REVERT_HEAD', 'revert'],
]

/** repo.conf's landing settings, read by bash so the hooks and this script share one file. */
export function readRepoConf(file = path.join(HERE, 'repo.conf')) {
  const script = `
    . "$1"
    printf '%s\\0' "$REMOTE" "$INTEGRATION_BRANCH" "\${MIGRATION_CHECK_COMMAND:-}" "\${MAIN_UPDATE_COMMAND:-}"
    printf '%s\\037' \${MIGRATION_PATHS[@]+"\${MIGRATION_PATHS[@]}"}; printf '\\0'
    printf '%s\\037' \${MAIN_UPDATE_PATHS[@]+"\${MAIN_UPDATE_PATHS[@]}"}; printf '\\0'
  `
  const result = spawnSync('bash', ['-c', script, 'repo.conf', file], { encoding: 'utf8' })
  if (result.status !== 0) fail(`could not read ${file}: ${result.stderr.trim()}`)
  const [remote, branch, migrationCheck, mainUpdate, migrationPaths, mainUpdatePaths] =
    result.stdout.split('\0')
  const list = (text) => text.split('\x1f').filter(Boolean)
  if (!remote || !branch) fail(`REMOTE and INTEGRATION_BRANCH must be set in ${file}.`)
  return {
    remote,
    branch,
    migrationCheck,
    mainUpdate,
    migrationPaths: list(migrationPaths),
    mainUpdatePaths: list(mainUpdatePaths),
  }
}

function git(cwd, args, { inherit = false, allowFail = false } = {}) {
  const result = spawnSync('git', ['-C', cwd, ...args], {
    encoding: 'utf8',
    stdio: inherit ? 'inherit' : 'pipe',
  })
  if (result.status !== 0 && !allowFail) {
    const detail = inherit ? '' : `: ${(result.stderr || result.stdout || '').trim()}`
    fail(`git ${args.join(' ')} failed${detail}`)
  }
  return { ok: result.status === 0, out: (result.stdout || '').trim() }
}

const pathspecs = (paths) => paths.map((p) => `:(top,glob)${p}`)

/** Files in base..HEAD inside `paths`. No paths means no match, never "everything". */
function changedIn(root, base, paths) {
  if (!paths.length) return []
  return git(root, ['diff', '--name-only', `${base}..HEAD`, '--', ...pathspecs(paths)]).out
    .split('\n')
    .filter(Boolean)
}

function runShell(cwd, command) {
  return spawnSync('bash', ['-c', command], { cwd, stdio: 'inherit' }).status === 0
}

function checkMigrations(root, conf, base, log) {
  if (!conf.migrationCheck || !changedIn(root, base, conf.migrationPaths).length) return
  log(`[land] Checking migrations: ${conf.migrationCheck}`)
  if (!runShell(root, conf.migrationCheck)) {
    fail(
      'the migration check failed (above). If another landing took the same migration number, renumber yours, rerun the checks, commit, and run land again.',
    )
  }
}

export async function land({ cwd = process.cwd(), dryRun = false, log = console.log } = {}) {
  const conf = readRepoConf()
  const root = realpathSync(git(cwd, ['rev-parse', '--show-toplevel']).out)
  const main = mainCheckoutDir(root)
  const upstream = `${conf.remote}/${conf.branch}`

  return withRepoLock(
    'land',
    main,
    async () => {
      const gitDir = path.resolve(root, git(root, ['rev-parse', '--git-dir']).out)
      const busy = IN_PROGRESS.find(([marker]) => existsSync(path.join(gitDir, marker)))
      if (busy) fail(`a ${busy[1]} is in progress here; finish or abort it, then run land again.`)
      if (git(root, ['status', '--porcelain']).out) {
        fail('this checkout has uncommitted changes; commit or remove them, then run land again.')
      }

      log(`[land] Fetching ${upstream}...`)
      git(root, ['fetch', conf.remote, conf.branch], { inherit: true })
      const ahead = Number(git(root, ['rev-list', '--count', `${upstream}..HEAD`]).out)
      if (ahead === 0) {
        log(`[land] HEAD has nothing ${upstream} lacks; nothing to land.`)
        return { landed: false, rebased: false }
      }

      const based = git(root, ['merge-base', '--is-ancestor', upstream, 'HEAD'], { allowFail: true }).ok
      if (!based) {
        if (dryRun) {
          log(`[land] (dry run) Would rebase onto ${upstream} and stop for a recheck.`)
          return { landed: false, rebased: false }
        }
        const before = git(root, ['rev-parse', '--short=12', 'HEAD']).out
        log(`[land] ${upstream} has moved; rebasing onto it...`)
        // updateRefs off: a rebase must move only this branch, never another branch that points
        // into it.
        const rebase = ['-c', 'rebase.updateRefs=false', 'rebase', upstream]
        if (!git(root, rebase, { inherit: true, allowFail: true }).ok) {
          git(root, ['rebase', '--abort'], { allowFail: true })
          fail(
            `the rebase onto ${upstream} conflicted, so it was aborted and HEAD is still ${before}. Rebase by hand, resolve, rerun the checks, and run land again.`,
          )
        }
        checkMigrations(root, conf, upstream, log)
        const after = git(root, ['rev-parse', '--short=12', 'HEAD']).out
        log(
          `[land] Rebased ${before} -> ${after} and did not push. Rerun the checks (and verification, if ${upstream} changed the same area), then run land again.`,
        )
        return { landed: false, rebased: true, sha: after }
      }

      checkMigrations(root, conf, upstream, log)
      const updateMain = Boolean(conf.mainUpdate) && changedIn(root, upstream, conf.mainUpdatePaths).length > 0
      if (dryRun) {
        log(`[land] (dry run) Would push ${ahead} commit(s) to ${upstream}.`)
        if (updateMain) log(`[land] (dry run) Would run \`${conf.mainUpdate}\` in ${main}.`)
        return { landed: false, rebased: false }
      }

      log(`[land] Pushing ${ahead} commit(s) to ${upstream}...`)
      if (!git(root, ['push', conf.remote, `HEAD:refs/heads/${conf.branch}`], { inherit: true, allowFail: true }).ok) {
        fail(`the push to ${upstream} was refused (above). Fix what it names, commit, and run land again.`)
      }
      const sha = git(root, ['rev-parse', '--short=12', 'HEAD']).out

      let updatedMain = false
      if (updateMain) {
        const mainBranch = git(main, ['branch', '--show-current']).out
        const mainDirty = git(main, ['status', '--porcelain']).out
        if (mainBranch !== conf.branch || mainDirty) {
          log(
            `[land] WARNING: landed ${sha}, but did not update the main checkout: ${main} is on "${mainBranch || 'a detached HEAD'}"${mainDirty ? ' with local changes' : ''}. Run \`${conf.mainUpdate}\` there once it is on ${conf.branch} and clean.`,
          )
        } else {
          // Under task-env's lock too, so no `task up` copies the main database mid-migration. The
          // update command must not run task-env itself, or it waits on this lock.
          await withRepoLock('task', main, async () => {
            log(`[land] Updating the main checkout: ${conf.mainUpdate}`)
            if (!runShell(main, conf.mainUpdate)) {
              fail(`landed ${sha}, but \`${conf.mainUpdate}\` failed in ${main} (above). Fix it and rerun it there.`)
            }
          }, { log })
          updatedMain = true
        }
      }

      log(`[land] Landed ${sha} on ${upstream}.${updatedMain ? ' The main checkout is updated.' : ''}`)
      return { landed: true, rebased: false, sha, updatedMain }
    },
    { log },
  )
}

const isMain = () => {
  try {
    return realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url))
  } catch {
    return false
  }
}

if (isMain()) {
  const args = process.argv.slice(2).filter((arg) => arg !== '--')
  if (args.some((arg) => arg !== '--dry-run')) {
    console.error(`[land] ${USAGE}`)
    process.exit(2)
  }
  land({ dryRun: args.includes('--dry-run') })
    .then((result) => {
      if (result.rebased) process.exitCode = EXIT_REBASED
    })
    .catch((err) => {
      console.error(`[land] ${err instanceof LandError ? err.message : err.stack}`)
      process.exit(1)
    })
}
