// The pages on screen, one over the other, and what they share.
import { Client } from './api.js'
import { SyncPlay } from './syncplay.js'
import { drop, play } from './player.js'
import { Socket } from './socket.js'
import { commands, hear } from './remote.js'
import { Devices } from './devices.js'
import * as volume from './volume.js'
import * as art from './art.js'
import { arrive, depart, quiet } from './motion.js'
import { button, h, Message } from './ui.js'
import { resumeDownloads, stopDownloads } from './offline.js'
import { invalidateTaste } from './tasteData.js'
import { forgetAccount, refresh } from './remembered.js'
import { usePreferences } from './preferences.js'
import { sizeWords } from './look.js'
import { forget, remember } from './accounts.js'
import { accountKey, forgetPages, read, remove, write } from './store.js'

export const app = { sync: null, socket: null, devices: null, client: null, account: null, libraries: [], pages: [], player: null, home: null, pressedAt: 0 }

const root = document.getElementById('pages')

const FADE = 180
let opening = 0
export const top = () => app.pages[app.pages.length - 1]

export function open(page) {
  const under = top()
  if (under && under.hidden) under.hidden()
  // The first one is just there. There's nothing for it to fade in over.
  const ms = app.pages.length || root.firstChild ? FADE : 0
  app.pages.push(page)
  quiet(ms)
  // Its first frame comes before anything is asked for.
  art.pause('opening', true)
  clearTimeout(opening)
  opening = setTimeout(() => art.pause('opening', false), 50)
  root.appendChild(arrive(page.el, ms))
  if (page.shown) page.shown(true)
  if (page.at < 0) page.focusFirst()
  tidy()
  return page
}

/** The page right under the one on top stays drawn, so that going back is instant. Those further down aren't. */
function tidy() { app.pages.forEach((page, i) => page.el.classList.toggle('away', i < app.pages.length - 2)) }

/** `isUnder` is for one that another page fades in over. It stays until that one is there. */
function take(page, isUnder) {
  if (page.hidden) page.hidden()
  if (page.closed) page.closed()
  page.rest()
  depart(page.el, isUnder ? FADE : 160, isUnder)
}

export function close() {
  if (app.pages.length < 2) return false
  take(app.pages.pop())
  const page = top()
  page.el.classList.remove('away')
  if (page.shown) page.shown(false)
  if (page.at < 0) page.focusFirst()
  // Drawing the one below that can wait until this one is there.
  setTimeout(tidy, 300)
  return true
}

/** Starts over with one page. */
export function start(page) {
  while (app.pages.length) take(app.pages.pop(), true)
  open(page)
}

/** Swaps the page on top for another, as when going from one place in the bar to the next. */
export function swap(page) {
  take(app.pages.pop(), true)
  open(page)
}

// Accounts

export function useAccount(account, offline = false) {
  if (app.client) clearTimeout(app.client.retryAddress)
  stopDownloads()
  if (app.listener) app.listener.leave()
  if (app.player) app.player.leave()
  drop(true)
  coming.clear()
  fresh.clear()
  if (app.sync) app.sync.destroy()
  disconnect()
  app.account = account
  app.client = account ? new Client(account) : null
  if (app.client) app.client.offline = offline
  app.socket = account ? new Socket(app.client, commands) : null
  app.sync = account ? new SyncPlay(app.client, app, play, (text) => open(trouble(text, [button('Back', close)])), app.socket) : null
  app.devices = account ? new Devices(app.client) : null
  if (account) { app.socket.onMessage = (message) => (/^SyncPlay/.test(message.type) ? app.sync.handle(message) : hear(message)); connect(1500) }
  app.libraries = account ? read(`page views ${accountKey(account)}`) || [] : []
  art.useClient(app.client)
  usePreferences(account, app.client, (keys) => {
    const isAbout = (...names) => keys.some((x) => names.includes(x))
    if (isAbout('textSize')) sizeWords()
    // Which sound and subtitles a title has goes by these, and which episodes a show has.
    if (isAbout('SubtitleMode', 'SubtitleLanguagePreference', 'AudioLanguagePreference', 'PlayDefaultAudioTrack', 'RememberAudioSelections', 'RememberSubtitleSelections', 'DisplayMissingEpisodes')) changed()
    for (const page of app.pages) {
      if (isAbout('cardSize', 'textSize', 'showsNames', 'showsWatchedMarks')) page.resize()
      if (page.preferencesChanged) page.preferencesChanged(keys)
    }
    if (app.player) app.player.preferencesChanged(keys)
  })
  sizeWords()
  if (account) refresh()
}

let connecting = 0
/** From here on the account's other devices can play things on this TV, and the TV knows what's on elsewhere. What's on the screen goes first. */
export function connect(wait = 0) {
  clearTimeout(connecting)
  const { client, socket, devices } = app
  if (!client) return
  connecting = setTimeout(() => {
    if (app.client !== client || document.hidden || client.offline || client.verifying) return
    if (socket.active) socket.check(); else socket.start()
    devices.follow()
    resumeDownloads()
    volume.watch(() => { if (app.player) app.player.tellSoon() })
  }, wait)
}
/** Behind another app Bloom can't play anything, so nobody is told that it can. A group keeps its line. */
export function disconnect() {
  clearTimeout(connecting)
  if (app.devices) app.devices.rest()
  if (app.socket && !(app.sync && app.sync.isActive)) app.socket.stop()
}

export function saveAccount(account, offline = false) {
  if (!remember(account)) return false
  useAccount(account, offline)
  return true
}

export async function signOut() {
  const { client, account } = app
  const erased = !account || forget(account)
  if (account) {
    forgetAccount()
    remove(`taste ${accountKey(account)}`)
    forgetPages(accountKey(account))
  }
  useAccount(null)
  if (client) client.signOut().catch(() => {})
  return erased
}

// Copies of what pages show, so that they fill at once and then catch up

const fresh = new Map()
/** What's being fetched. A page that opens while its data is on the way waits for that. */
const coming = new Map()
function fetchOnce(name, fetcher, early) {
  let job = coming.get(name)
  if (job) { if (job.part) early(job.part) } else {
    const mine = job = { early: [] }
    coming.set(name, job)
    job.done = fetcher((part) => { mine.part = part; mine.early.forEach((tell) => tell(part)) })
    const over = () => { if (coming.get(name) === mine) coming.delete(name) }
    job.done.then(over, over)
  }
  job.early.push(early)
  return job.done
}
/** Gives `show` the copy there is, and then what the server says if it's different. Keeps small things over launches. `fetcher` can hand over a part that's here early, and gets the copy for what the server can't be asked for. It says `isShort` then. With `merges` there's all of the copy in that part too, so it can take the copy's place. */
export async function load(key, fetcher, show, { keeps = false, freshFor = 0, merges = false, current = () => true } = {}) {
  const { client } = app, user = accountKey(app.account), name = `page ${key} ${user}`, copy = keeps ? read(name) : (fresh.get(name) || {}).value
  if (copy) show(copy, true)
  const known = fresh.get(name)
  if (copy && known && Date.now() - known.at < freshFor) return copy
  // What there is gets drawn before the server is asked for more.
  if (copy) await new Promise((resolve) => setTimeout(resolve, 40))
  const stillWanted = () => app.account && app.client === client && current()
  if (!stillWanted()) return copy
  const value = await fetchOnce(name, (early) => fetcher(early, copy), (part) => { if ((!copy || merges) && stillWanted()) show(part, false) })
  if (!stillWanted()) return value
  const words = JSON.stringify(value), isSame = !!copy && JSON.stringify(copy) === words
  // What's shown already stays the same thing, so that a page can tell without looking.
  fresh.set(name, { at: value && value.isShort ? 0 : Date.now(), value: isSame ? copy : value })
  if (fresh.size > 80) fresh.delete(fresh.keys().next().value)
  if (isSame) return copy
  if (keeps) write(name, value, words)
  show(value, false)
  return value
}
/** Puts each answer into `rows` under its name as it comes. One that takes long doesn't hold up the others: `tell` is called a moment after the first of them, and again a moment after there's more. As a rule all of them are in by then. `more` brings others that could only be asked for later, and what's in isn't kept back for those. Gives what went wrong, by name. */
export async function gather(asked, rows, tell, more) {
  const failed = {}, start = Date.now()
  let timer = 0, isAll = !more
  const say = () => { clearTimeout(timer); timer = 0; tell() }
  const take = (asked) => Promise.all(Object.keys(asked).map((name) => asked[name].then((found) => {
    rows[name] = found
    // On a slow line they come further apart, so the moment is longer by what the first one took, up to twice as long.
    if (!timer) timer = setTimeout(say, 400 + Math.min(400, Date.now() - start))
  }, (e) => { failed[name] = e })))
  await Promise.all([take(asked).then(() => { if (!isAll) say() }), more && more.then((asked) => { isAll = true; return take(asked) })])
  clearTimeout(timer)
  return failed
}
/** Fetches something a page will want, unless there's a recent copy. */
export function prepare(key, fetcher, options) {
  return load(key, fetcher, () => {}, Object.assign({ freshFor: 60000 }, options)).catch(() => {})
}
/** Something was watched or marked, so what was fetched before is old. */
export function changed() { invalidateTaste(); if (app.client) app.client.forget(); coming.clear(); fresh.forEach((entry) => { entry.at = 0 }) }

/** For when a page is there and only a part of it is missing. */
export const SHORT = { isAway: true, isShort: true }
/** Someone wants something else now, which hasn't been tried yet. `own` is the page, or a part that's asked for apart from it. */
export function startOver(own) {
  clearTimeout(own.retrying)
  own.retrying = own.misses = own.patches = 0
  own.probe = null
}
export const canRetry = (page) => top() === page && app.client && !app.player && !document.hidden
/** For after a page has loaded, or `error` came instead. When the server couldn't be reached, the page in front asks again by itself: after a second, then after two, up to thirty. `own` is a part that's asked for apart from the page. */
export async function retry(page, error, work, own = page) {
  const misses = own.misses = error && error.isAway ? (own.misses || 0) + 1 : 0, { client } = app
  clearTimeout(own.retrying)
  own.retrying = 0
  own.probe = null
  if (!misses || !client) {
    own.patches = 0
    // The pictures that were asked for meanwhile didn't come either. A copy that will do says nothing about the server.
    if (client && client.answers > page.lostAt) { page.lostAt = undefined; page.askForPictures() }
    return
  }
  // Whatever the server answers after this means that it's back.
  page.lostAt = client.answers
  let isThere = error.isShort
  // Something took longer than anyone waits. The server may be away, or only be slow with this.
  if (Date.now() - error.since > 15000) {
    const probe = own.probe = client.info(3000)
    isThere = await probe.then(() => true, (e) => !e.isAway)
    if (own.probe !== probe) return
    own.probe = null
  }
  own.patches = isThere ? (own.patches || 0) + 1 : 0
  // With the server there twice, what's missing may never come. One that's shown again later loads anyway.
  if (own.patches < 2) own.retrying = setTimeout(() => { own.retrying = 0; if (canRetry(page)) work() }, Math.min(30000, 500 * 2 ** misses))
}

/** Says what went wrong in the middle of the screen. */
export function trouble(text, list) { return new Message(text, list) }

export const serverName = () => (app.account && app.account.name) || 'The server'

/** Runs `work` when nothing else has happened for a while. */
export function idle(work, wait = 1500) {
  let timer = setTimeout(work, wait)
  return () => { clearTimeout(timer); timer = 0 }
}
export { h }
