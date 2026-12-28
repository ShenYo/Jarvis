// Run by tests/live-hooks.sh: claude plugin test .agents/claude-guard/idle-compact
import { expect, mock, test } from 'claude-code/testing'

const MINUTE = 60_000
const SUMMARY = [{ role: 'user', text: 'summary', toolUses: [] }] as any

// The engine beneath the module: judge is what session-notes.py --idle-compact prints.
function engine(on: any, judge: string) {
  const clock = mock.clock(on)
  const seen = { judged: [] as any[], compacted: 0 }
  on('session.info', () => ({ value: { transcriptPath: '/t.jsonl' } }))
  on('session.id', () => ({ value: 's1' }))
  on('session.cwd', () => ({ value: '/repo' }))
  on('process.hookEnv', () => ({ value: {} }))
  on('process.run', (_: any, e: any) => {
    seen.judged.push(e)
    return { value: { exitCode: 0, stdout: judge, stderr: '' } }
  })
  on('session.compact', () => {
    seen.compacted += 1
    return { messages: SUMMARY }
  })
  on('ui.log', () => ({ value: undefined }))
  on('session.end', (_: any, e: any) => ({ reason: e.reason }))
  on('turn.start', (_: any, e: any) => ({ turnId: e.turnId }))
  on('turn.complete', (_: any, e: any) => ({ text: e.answer }))
  return { clock, seen }
}
const done = (extra = {}) =>
  ({ answer: 'ok', durationMs: 1, isAborted: false, turnId: 't1', reason: 'answer', ...extra }) as any

test('compacts 56 minutes after the turn, once, when the judge says so', async ($, on) => {
  const { clock, seen } = engine(on, 'compact\n')
  await $.turn.complete(done())
  await clock.advance(55 * MINUTE)
  expect(seen.judged.length).toBe(0)
  await clock.advance(2 * MINUTE)
  expect(seen.judged.length).toBe(1)
  expect(seen.compacted).toBe(1)
  await clock.advance(120 * MINUTE)
  expect(seen.compacted).toBe(1)
})

test('does not compact when the judge says nothing', async ($, on) => {
  const { clock, seen } = engine(on, '')
  await $.turn.complete(done())
  await clock.advance(60 * MINUTE)
  expect(seen.judged.length).toBe(1)
  expect(seen.compacted).toBe(0)
})

test('a new turn starts the wait again', async ($, on) => {
  const { clock, seen } = engine(on, 'compact')
  await $.turn.complete(done())
  await clock.advance(40 * MINUTE)
  await $.turn.start({ turnId: 't2' } as any)
  await clock.advance(40 * MINUTE)
  expect(seen.judged.length).toBe(0)
  await $.turn.complete(done({ turnId: 't2' }))
  await clock.advance(57 * MINUTE)
  expect(seen.compacted).toBe(1)
})

test('a compaction in the meantime ends the wait', async ($, on) => {
  const { clock, seen } = engine(on, 'compact')
  await $.turn.complete(done())
  await clock.advance(54 * MINUTE)
  await $.session.compact({ trigger: 'auto', messages: SUMMARY } as any)
  await clock.advance(10 * MINUTE)
  expect(seen.judged.length).toBe(0)
  expect(seen.compacted).toBe(1)
})

test('a turn of a subagent starts no wait', async ($, on) => {
  const { clock, seen } = engine(on, 'compact')
  await $.turn.complete(done({ agentId: 'a1' }))
  await clock.advance(60 * MINUTE)
  expect(seen.judged.length).toBe(0)
})
