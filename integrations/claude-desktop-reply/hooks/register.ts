import type { Register } from 'claude-code'

// Agent Monitor and this mod share one folder. For each session:
// - <session>.ready: written here at start ("ended" at the end), so Agent Monitor knows the session takes replies.
// - <session>.json: written by Agent Monitor as {"id": "...", "text": "...", "at": <ms since 1970>}.
// - <session>.ack: written here with the id, when the text goes to the session as the user's next message.
// A reply is taken only while the session waits on a next-step question, and never text that runs a command.
const FOLDER = 'Library/Application Support/Agent Monitor/claude-replies'
const NEXT_STEP = 'mcp__ccd_turn__wrap_up'
const ID = /^[A-Za-z0-9-]{1,64}$/

let base: string | undefined
let waiting = false
// When the current question opened; a reply written before it is stale.
let openedAt = 0
let timer: { cancel: () => void } | undefined

export const register: Register = on => {
  on('session.start', async ($, e, next) => {
    const result = await next(e)
    const home = await $.env.get('HOME')
    const session = await $.session.id()
    if (home === undefined || !ID.test(session)) return result
    if (base !== undefined && base !== `${home}/${FOLDER}/${session}`) {
      await $.fs.write(`${base}.ready`, 'ended').catch(() => undefined)
    }
    waiting = false
    base = `${home}/${FOLDER}/${session}`
    await $.fs.write(`${base}.ready`, new Date().toISOString()).catch(() => undefined)
    timer?.cancel()
    let busy = false
    timer = $.clock.every(1000, async () => {
      if (busy || !waiting || base === undefined) return
      busy = true
      try {
        if (!(await $.fs.exists(`${base}.json`))) return
        const answer = JSON.parse(await $.fs.read(`${base}.json`, { length: 65536 })) as { id?: unknown; text?: unknown; at?: unknown }
        if (typeof answer.id !== 'string' || !ID.test(answer.id) || typeof answer.text !== 'string') return
        if (typeof answer.at !== 'number' || answer.at < openedAt) return
        const text = answer.text.trim()
        if (text === '' || text.startsWith('!') || text.startsWith('/')) return
        const done = (await $.fs.exists(`${base}.ack`)) ? (await $.fs.read(`${base}.ack`)).trim() : ''
        if (done === answer.id) return
        waiting = false
        await $.fs.write(`${base}.ack`, answer.id)
        $.prompt.submit({ text, asUser: true }).catch(() => {
          $.ui.toast('Agent Monitor: the answer from the HUD did not reach the session. Answer it here.')
        })
      } catch {
        // A half-written or unreadable file is read again on the next tick.
      } finally {
        busy = false
      }
    })
    return result
  })

  // A next-step box with a question opens the window for one reply.
  on('tool.call', { tool: NEXT_STEP }, async ($, e, next) => {
    const opened = Date.now()
    const result = await next(e)
    const ask = (e as unknown as { ask?: unknown }).ask
    waiting = typeof ask === 'string' && ask.trim() !== ''
    if (waiting) openedAt = opened
    return result
  }).catch(($, e, next) => next(e))

  // Any prompt, typed or sent from the HUD, answers the question.
  on('prompt.submit', ($, e, next) => {
    waiting = false
    return next(e)
  }).catch(($, e, next) => next(e))

  on('session.end', async ($, e, next) => {
    waiting = false
    timer?.cancel()
    timer = undefined
    if (base !== undefined) await $.fs.write(`${base}.ready`, 'ended').catch(() => undefined)
    return next(e)
  }).catch(($, e, next) => next(e))
}
