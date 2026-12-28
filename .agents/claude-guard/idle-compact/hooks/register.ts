// Compact an idle session before its prompt cache expires, when Claude Code did not.
//
// Claude Code compacts an idle session about 54 minutes after the last request, but skips
// that near the usage limit (#256). This module looks two minutes later. It only keeps the
// time: session-notes.py --idle-compact decides, and answers "compact" where the session is
// due and its notes are saved. scripts/apply-claude-guard.sh installs this folder as
// ~/.claude/skills/jarvis-idle-compact/. See docs/session-notes.md, "Near the usage limit".
import type { EngineInterface, Register, Timer } from 'claude-code'

const WAIT_MS = 56 * 60_000

const JUDGE =
  'f="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/hooks/jarvis-session-notes.py"; [ -r "$f" ] || exit 0; ' +
  'py=/usr/bin/python3; [ -x "$py" ] || py=python3; exec "$py" -I "$f" --idle-compact'

async function compactIfDue($: EngineInterface, stillIdle: () => boolean) {
  try {
    const { transcriptPath } = await $.session.info()
    const { exitCode, stdout } = await $.process.run(['/bin/sh', '-c', JUDGE], {
      env: await $.process.hookEnv(),
      stdin: JSON.stringify({
        session_id: await $.session.id(),
        transcript_path: transcriptPath,
        cwd: await $.session.cwd(),
      }),
      timeoutMs: 10_000,
    })
    if (exitCode !== 0 || stdout.trim() !== 'compact' || !stillIdle()) return
    // Rejects while a turn runs: the session is then not idle.
    const { skip } = await $.session.compact()
    $.ui.log(skip ? `idle compaction skipped: ${skip}` : 'idle compaction done', { to: 'debug' })
  } catch (error) {
    $.ui.log(`idle compaction not run: ${String(error)}`, { to: 'debug' })
  }
}

export const register: Register = (on) => {
  let timer: Timer | undefined
  let compacting = false
  const stop = () => {
    timer?.cancel()
    timer = undefined
  }

  on('turn.start', ($, e, next) => {
    if (e.agentId === undefined) stop()
    return next(e)
  })
  on('turn.complete', ($, e, next) => {
    if (e.agentId === undefined) {
      stop()
      // A new turn or a finished compaction replaces or clears the timer.
      const mine = $.clock.after(WAIT_MS, () => {
        if (!compacting) void compactIfDue($, () => timer === mine && !compacting)
      })
      timer = mine
    }
    return next(e)
  })
  on('session.compact', async ($, e, next) => {
    if (e.agentId !== undefined || e.trigger === 'precompute') return next(e)
    compacting = true
    try {
      const result = await next(e)
      if (result.skip === undefined) stop()
      return result
    } finally {
      compacting = false
    }
  })
  on('session.end', ($, e, next) => {
    stop()
    return next(e)
  })
}
