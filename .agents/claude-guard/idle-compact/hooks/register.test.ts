// Run by tests/live-hooks.sh: claude plugin test .agents/claude-guard/idle-compact
import { expect, mock, test } from 'claude-code/testing'

const MINUTE = 60_000
const SUMMARY = [{ role: 'user', text: 'summary', toolUses: [] }] as any

// The engine beneath the module: judge is what session-notes.py --idle-compact prints.
function engine(on: any, judge: string, slow: { judge?: number; compact?: number; skipFirst?: boolean } = {}) {
  const clock = mock.clock(on)
  const seen = { judged: [] as any[], compacted: 0 }
  on('session.info', () => ({ value: { transcriptPath: '/t.jsonl' } }))
  on('session.id', () => ({ value: 's1' }))
  on('session.cwd', () => ({ value: '/repo' }))
  on('process.hookEnv', () => ({ value: {} }))
  on('process.run', async (_: any, e: any) => {
    seen.judged.push(e)
    if (slow.judge) await clock.sleep(slow.judge)
    return { value: { exitCode: 0, stdout: judge, stderr: '' } }
  })
  on('session.compact', async () => {
    seen.compacted += 1
    if (slow.compact) await clock.sleep(slow.compact)
    if (slow.skipFirst && seen.compacted === 1) return { skip: 'held' }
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
  const asked = JSON.stringify(seen.judged[0])
  expect(asked).toContain('hooks/jarvis-session-notes.py')
  expect(asked).toMatch(/--idle-compact['"\\]/)
  for (const part of ['session_id', 's1', 'transcript_path', '/t.jsonl', 'cwd', '/repo']) expect(asked).toContain(part)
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

test('a compaction still running at 56 minutes gets no second one', async ($, on) => {
  const { clock, seen } = engine(on, 'compact', { compact: 5 * MINUTE })
  await $.turn.complete(done())
  await clock.advance(54 * MINUTE)
  const running = $.session.compact({ trigger: 'auto', messages: SUMMARY } as any)
  await clock.advance(10 * MINUTE)
  await running
  expect(seen.compacted).toBe(1)
})

test('a compaction that was skipped leaves the module its turn', async ($, on) => {
  const { clock, seen } = engine(on, 'compact', { skipFirst: true })
  await $.turn.complete(done())
  await clock.advance(54 * MINUTE)
  await $.session.compact({ trigger: 'auto', messages: SUMMARY } as any)
  await clock.advance(3 * MINUTE)
  expect(seen.compacted).toBe(2)
})

test('a turn that began and ended while the judge ran stops the compaction', async ($, on) => {
  const { clock, seen } = engine(on, 'compact', { judge: 5_000 })
  await $.turn.complete(done())
  await clock.advance(56 * MINUTE + 1_000)
  expect(seen.judged.length).toBe(1)
  await $.turn.start({ turnId: 't2' } as any)
  await $.turn.complete(done({ turnId: 't2' }))
  await clock.advance(MINUTE)
  expect(seen.compacted).toBe(0)
})

test('a turn of a subagent starts no wait', async ($, on) => {
  const { clock, seen } = engine(on, 'compact')
  await $.turn.complete(done({ agentId: 'a1' }))
  await clock.advance(60 * MINUTE)
  expect(seen.judged.length).toBe(0)
})
