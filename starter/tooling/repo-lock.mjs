#!/usr/bin/env node
/**
 * One lock per (repo, namespace), shared by every checkout of the repo, so steps that touch
 * something shared run one at a time: `task-env.mjs` holds `task` while it
 * leases ports, `land.mjs` holds `land` while it rebases and pushes, and a shell script can hold
 * any namespace around a command that uses one shared resource, such as an emulator suite.
 *
 * The lock is a listening socket on a loopback port derived from the main checkout's path and the
 * namespace. The kernel closes it when the holder exits or dies, so a crash leaves nothing to
 * detect or recover, and one process can't release another's lock. Node opens sockets
 * close-on-exec, so servers the holder starts don't inherit it.
 *
 * Library:
 *   import { withRepoLock } from './repo-lock.mjs'
 *   await withRepoLock('land', mainDir, async () => { ... }, { waitSeconds: 600 })
 *
 * Command line, for shell scripts:
 *   node tooling/repo-lock.mjs <namespace> [--wait <seconds>] -- <command> [args...]
 *   Runs the command in its own process group while holding the lock, passes SIGINT and SIGTERM
 *   to the whole group, and releases the lock only after every process in the group has exited.
 *   Exits with the command's status (128 when a signal ended it).
 *
 * Node >= 22, no dependencies; needs git, and lsof to name a holder.
 */

import { execFileSync, spawn, spawnSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { realpathSync } from 'node:fs'
import { createServer } from 'node:net'
import path from 'node:path'
import { fileURLToPath } from 'node:url'

const DEFAULT_WAIT_SECONDS = 600
const RETRY_MS = 200
const SHUTDOWN_GRACE_MS = 3000
const POLL_MS = 50
const USAGE = 'usage: node tooling/repo-lock.mjs <namespace> [--wait <seconds>] -- <command> [args...]'

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms))

/** The main checkout's path, from the main checkout or any linked worktree. */
export function mainCheckoutDir(cwd = process.cwd()) {
  const common = execFileSync('git', ['rev-parse', '--path-format=absolute', '--git-common-dir'], {
    cwd,
    encoding: 'utf8',
  }).trim()
  return path.dirname(realpathSync(common))
}

// land.mjs takes `task` while it holds `land`, so those two must never share a port.
const FIXED_OFFSETS = new Map([
  ['task', 0],
  ['land', 1],
])

const hash16 = (text) => createHash('sha256').update(text).digest().readUInt16BE(0)

/**
 * The loopback port that is the lock: a base from the main checkout's path, plus an offset per
 * namespace. `task` and `land` have fixed offsets, so no other namespace shares their port. Two
 * other namespaces can share one, so don't hold one of those while taking another. 20000–29999
 * stays clear of most dev-server defaults and of the ephemeral ranges; a dev server that happens
 * to hold the port shows up as the holder in the wait message.
 */
export function lockPort(namespace, mainDir) {
  const offset = FIXED_OFFSETS.get(namespace) ?? 2 + (hash16(namespace) % 9998)
  return 20000 + ((hash16(mainDir) + offset) % 10000)
}

function holderPids(port) {
  const result = spawnSync('lsof', ['-nP', `-iTCP:${port}`, '-sTCP:LISTEN', '-t'], {
    encoding: 'utf8',
  })
  return result.stdout?.trim().replace(/\n/g, ', ') || 'unknown'
}

/** Runs `work` while holding the lock, waiting up to `waitSeconds` for it. */
export async function withRepoLock(namespace, mainDir, work, opts = {}) {
  const waitSeconds = opts.waitSeconds ?? DEFAULT_WAIT_SECONDS
  const log = opts.log ?? ((message) => console.log(message))
  const port = lockPort(namespace, mainDir)

  const listen = () =>
    new Promise((resolve, reject) => {
      // Nobody talks to the lock. Drop any connection at once, so none can delay close().
      const server = createServer((socket) => socket.destroy())
      server.once('error', (error) => {
        if (error.code === 'EADDRINUSE') resolve(null)
        else reject(error)
      })
      server.listen({ port, host: '127.0.0.1', exclusive: true }, () => resolve(server))
    })

  const deadline = Date.now() + waitSeconds * 1000
  let server = await listen()
  for (let announced = false; !server; ) {
    if (!announced) {
      log(`[lock] Waiting for the ${namespace} lock (port ${port}, held by pid ${holderPids(port)})...`)
      announced = true
    }
    if (Date.now() >= deadline) {
      throw new Error(
        `the ${namespace} lock (port ${port}) is still held by pid ${holderPids(port)} after ${waitSeconds}s.`,
      )
    }
    await sleep(RETRY_MS)
    server = await listen()
  }

  try {
    return await work()
  } finally {
    await new Promise((resolve) => server.close(() => resolve()))
  }
}

// ---------------------------------------------------------------------------------------------
// Command line

function groupAlive(pgid) {
  try {
    process.kill(-pgid, 0)
    return true
  } catch (err) {
    return err.code === 'EPERM'
  }
}

function signalGroup(pgid, sig) {
  try {
    process.kill(-pgid, sig)
  } catch (err) {
    if (err.code !== 'ESRCH') throw err
  }
}

async function waitForGroupExit(pgid) {
  const deadline = Date.now() + SHUTDOWN_GRACE_MS
  while (groupAlive(pgid)) {
    if (Date.now() >= deadline) {
      signalGroup(pgid, 'SIGKILL')
      break
    }
    await sleep(POLL_MS)
  }
  for (let i = 0; i < 40 && groupAlive(pgid); i += 1) await sleep(POLL_MS)
}

function runInGroup(command, args) {
  return new Promise((resolve, reject) => {
    const child = spawn(command, args, { detached: true, stdio: 'inherit' })
    let received = null
    const forward = (sig) => {
      received = sig
      if (child.pid) signalGroup(child.pid, sig)
    }
    process.on('SIGINT', forward)
    process.on('SIGTERM', forward)
    const done = () => {
      process.off('SIGINT', forward)
      process.off('SIGTERM', forward)
    }
    child.once('error', (err) => {
      done()
      reject(err)
    })
    child.once('exit', async (code, signal) => {
      try {
        // The leader is gone; its children may not be. The lock stays held until they are.
        if (child.pid && groupAlive(child.pid)) {
          signalGroup(child.pid, received ?? 'SIGTERM')
          await waitForGroupExit(child.pid)
        }
      } finally {
        done()
      }
      resolve(received || signal ? 128 : (code ?? 1))
    })
  })
}

async function cli(argv) {
  const sep = argv.indexOf('--')
  if (sep < 1 || sep === argv.length - 1) {
    console.error(USAGE)
    return 2
  }
  const [namespace, ...flags] = argv.slice(0, sep)
  const [command, ...args] = argv.slice(sep + 1)
  let waitSeconds = DEFAULT_WAIT_SECONDS
  if (flags.length === 2 && flags[0] === '--wait' && Number(flags[1]) > 0) {
    waitSeconds = Number(flags[1])
  } else if (flags.length) {
    console.error(USAGE)
    return 2
  }
  return withRepoLock(namespace, mainCheckoutDir(), () => runInGroup(command, args), { waitSeconds })
}

const isMain = () => {
  try {
    return realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url))
  } catch {
    return false
  }
}

if (isMain()) {
  cli(process.argv.slice(2))
    .then((code) => {
      process.exitCode = code
    })
    .catch((err) => {
      console.error(`[lock] ${err.message}`)
      process.exitCode = 1
    })
}
