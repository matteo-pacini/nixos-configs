// herdr-subagents: keeps the agent.subagents label of the herdr-core terminal a
// session runs in equal to the session's sub-agents that are still going, as
// label.js spells it, for space-tree's row chip and the Quit and
// Close dialogs. It writes the label only when its value changes, and empties
// it when the session ends.
//
// Outside a herdr-core terminal it does nothing.
import type { Register, Timer } from 'claude-code'
import { subagentsLabel } from './label.js'

/** How often the label is checked between events: a sub-agent can end without
 *  an event this module hooks. */
const POLL_MS = 2_000

export const register: Register = on => {
  // Set once a session in a herdr-core terminal starts.
  let refresh: (() => Promise<void>) | undefined
  let clear: ((timeoutMs: number) => Promise<void>) | undefined
  let poll: Timer | undefined

  on('session.start', async ($, e, next) => {
    const terminal = await $.env.get('HC_TERMINAL_ID')

    if (!e.isInteractive || terminal === undefined || terminal === '' || refresh) return next(e)

    // Undefined, not "": the first refresh writes the label whatever an
    // earlier session left on the terminal.
    let written: string | undefined
    // One write at a time, in order, so a slow one can't land after a newer.
    let queue = Promise.resolve()

    const write = async (value: string, timeoutMs: number) => {
      try {
        const result = await $.process.run(['hc', 'label', terminal, `agent.subagents=${value}`], { timeoutMs })
        if (result.exitCode === 0) written = value
      } catch {}
    }

    refresh = () => (queue = queue.then(async () => {
      try {
        const value = subagentsLabel(await $.agent.list())
        if (value !== written) await write(value, 10_000)
      } catch {}
    }))

    clear = timeoutMs => (queue = queue.then(async () => {
      if (written !== '') await write('', timeoutMs)
    }))

    poll = $.clock.every(POLL_MS, () => void refresh?.())
    void refresh()

    return next(e)
  })

  on('agent.spawn', async ($, e, next) => {
    const result = await next(e)
    void refresh?.()

    return result
  })

  on('agent.report', async ($, e, next) => {
    const result = await next(e)
    void refresh?.()

    return result
  })

  // Within session.end's one short bound. After a /clear or a /resume the
  // process goes on with no session.start, so the poll does too.
  on('session.end', async ($, e, next) => {
    if (e.reason !== 'clear' && e.reason !== 'resume') poll?.cancel()
    await clear?.(1_000)

    return next(e)
  })
}
