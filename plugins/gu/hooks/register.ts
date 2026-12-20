/**
 * The function-hook half of gu: `/my-claude-spend`, and a cost line where there
 * is no terminal status line.
 *
 * Claude Code versions without function hooks ignore this file, and gu's other
 * hooks in hooks.json work as before.
 *
 * - The line shows Claude Code's own figure for this session. It is left to
 *   `/gu:statusline` whenever a terminal is attached. The `cost_line` plugin
 *   option turns it off.
 * - `/my-claude-spend` runs `gu spend`, which prices the logs with ccusage.
 * - Each session start refreshes the ledger in the background, so totals are
 *   kept before Claude Code deletes old logs. It does nothing until
 *   `gu spend setup` has installed ccusage.
 *
 * This module writes no files; `gu spend` owns all of its state.
 */
import type { EngineInterface, Register } from 'claude-code'

const COMMAND = 'my-claude-spend'
const USAGE = `/${COMMAND} [all | since YYYY-MM-DD]`
const TIMEOUT_MS = 180_000

async function showLine($: EngineInterface, isOn: boolean): Promise<void> {
  if (!isOn) return
  const surfaces = await $.session.surfaces()
  const usd = (await $.session.usage()).cost?.usd
  if (surfaces.includes('terminal') || usd === undefined) {
    $.ui.status(undefined)
    return
  }
  $.ui.status(`Session $${usd.toFixed(2)} (estimate)`)
}

/** The `gu spend` arguments for what the person typed, or null when unclear. */
function scope(args: string): string[] | null {
  const words = args.trim().split(/\s+/).filter(Boolean)
  if (words.length === 0) return []
  if (words.length === 1 && words[0] === 'all') return ['--all']
  if (words.length === 2 && words[0] === 'since') return ['--since', words[1]!]
  return null
}

async function spend($: EngineInterface, args: readonly string[]) {
  return $.process.run(['bash', `${$.plugin.root}/bin/gu`, 'spend', ...args], {
    timeoutMs: TIMEOUT_MS,
  })
}

async function report($: EngineInterface, typed: string): Promise<string> {
  const extra = scope(typed)
  if (extra === null) return `Usage: ${USAGE}`
  const session = await $.session.id()
  const usd = (await $.session.usage()).cost?.usd
  const live = usd === undefined ? [] : ['--live', `${session}=${usd}`]
  try {
    const ran = await spend($, ['--session', session, ...live, ...extra])
    if (ran.exitCode !== 0) return ran.stderr.trim() || `gu spend failed (${ran.exitCode})`
    return '```text\n' + ran.stdout.trimEnd() + '\n```'
  } catch (error) {
    return `gu spend did not finish: ${error instanceof Error ? error.message : String(error)}`
  }
}

export const register: Register = (on, options) => {
  const isLineOn = options.cost_line !== false

  on('session.start', async ($, e, next) => {
    const started = await next(e)
    try {
      await $.command.register({
        name: COMMAND,
        description: 'Estimated cost per session, forks and started sessions as a tree',
        argumentHint: '[all | since YYYY-MM-DD]',
      })
    } catch (error) {
      // Another command holds the name; `gu spend` still works.
      $.ui.toast(`gu: /${COMMAND} is not available: ${String(error)}`)
    }
    await showLine($, isLineOn)
    // Not awaited: a session must not wait for the logs to be read.
    void spend($, ['--quiet']).catch(() => undefined)
    return started
  })

  on('session.attach', async ($, e, next) => {
    const attached = await next(e)
    await showLine($, isLineOn)
    return attached
  })

  on('turn.complete', async ($, e, next) => {
    const completed = await next(e)
    await showLine($, isLineOn)
    return completed
  })

  on('command.run', { command: COMMAND }, async ($, e) => ({ text: await report($, e.args) }))
}
