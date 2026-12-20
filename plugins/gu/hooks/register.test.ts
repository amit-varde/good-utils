import { expect, test } from 'claude-code/testing'

type Seen = { status: (string | undefined)[]; runs: string[][] }

function engine(on: any, surfaces: string[], run = { exitCode: 0, stdout: 'TREE\n', stderr: '' }) {
  const seen: Seen = { status: [], runs: [] }
  on('session.start', (_: unknown, e: { cwd: string }) => ({ cwd: e.cwd }))
  on('turn.complete', () => ({}))
  on('command.register', () => ({ value: { command: 'my-claude-spend' } }))
  on('session.surfaces', () => ({ value: surfaces }))
  on('session.usage', () => ({ value: { cost: { usd: 0.7712 } } }))
  on('session.id', () => ({ value: 'abc' }))
  on('ui.status', (_: unknown, e: { text?: string }) => {
    seen.status.push(e.text)
    return { value: undefined }
  })
  on('process.run', (_: unknown, e: { argv: string[] }) => {
    seen.runs.push(e.argv.slice(2))
    return { value: run }
  })
  return seen
}

const start = { cwd: '/', surface: 'desktop', isInteractive: true } as const

/** `/my-claude-spend ARGS`, as the person would type it. */
function typed(args: string) {
  return {
    command: 'my-claude-spend',
    args,
    origin: { kind: 'composer' },
    presentation: { isFullscreen: false, columns: 80 },
  } as const
}

test('without a terminal the line shows the session cost', async ($, on) => {
  const seen = engine(on, ['desktop'])
  await $.session.start(start)
  expect(seen.status.at(-1)).toBe('Session $0.77 (estimate)')
  expect(seen.runs[0]).toEqual(['spend', '--quiet'])
})

test('with a terminal the status line is left to /gu:statusline', async ($, on) => {
  const seen = engine(on, ['terminal'])
  await $.session.start(start)
  expect(seen.status.at(-1)).toBe(undefined)
})

test('the cost_line option turns the line off', { options: { cost_line: false } }, async ($, on) => {
  const seen = engine(on, ['desktop'])
  await $.session.start(start)
  expect(seen.status.length).toBe(0)
})

test('the command asks gu for this session, with its live figure', async ($, on) => {
  const seen = engine(on, ['desktop'])
  await $.session.start(start)
  const out = await $.command.run(typed(''))
  expect(out.text).toContain('TREE')
  expect(seen.runs.at(-1)).toEqual(['spend', '--session', 'abc', '--live', 'abc=0.7712'])
})

test('the command passes a period through and refuses the rest', async ($, on) => {
  const seen = engine(on, ['desktop'])
  await $.session.start(start)
  await $.command.run(typed('since 2026-12-01'))
  expect(seen.runs.at(-1)?.slice(-2)).toEqual(['--since', '2026-12-01'])
  const runs = seen.runs.length
  const out = await $.command.run(typed('yesterday'))
  expect(out.text).toContain('Usage:')
  expect(seen.runs.length).toBe(runs)
})

test('a failed report shows what gu said', async ($, on) => {
  engine(on, ['desktop'], { exitCode: 1, stdout: '', stderr: 'gu: spend: run: gu spend setup\n' })
  await $.session.start(start)
  const out = await $.command.run(typed(''))
  expect(out.text).toBe('gu: spend: run: gu spend setup')
})
