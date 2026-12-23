// The pages on screen, one over the other, and what they share.
import { Client } from './api.js'
import * as art from './art.js'
import { h, Message } from './ui.js'
import { forgetPages, read, remove, write } from './store.js'

export const app = { client: null, account: null, libraries: [], pages: [], player: null, home: null }

const root = document.getElementById('pages')

export const top = () => app.pages[app.pages.length - 1]

export function open(page) {
  const under = top()
  if (under) { if (under.hidden) under.hidden(); under.el.classList.add('away') }
  app.pages.push(page)
  root.appendChild(page.el)
  if (page.shown) page.shown(true)
  if (page.at < 0) page.focusFirst()
  return page
}

function take(page) {
  if (page.hidden) page.hidden()
  if (page.closed) page.closed()
  page.el.remove()
}

export function close() {
  if (app.pages.length < 2) return false
  take(app.pages.pop())
  const page = top()
  page.el.classList.remove('away')
  if (page.shown) page.shown(false)
  if (page.at < 0) page.focusFirst()
  return true
}

/** Starts over with one page. */
export function start(page) {
  while (app.pages.length) take(app.pages.pop())
  open(page)
}

/** Swaps the page on top for another, as when going from one place in the bar to the next. */
export function swap(page) {
  take(app.pages.pop())
  open(page)
}

// Accounts

export function useAccount(account) {
  app.account = account
  app.client = account ? new Client(account) : null
  app.libraries = account ? read(`page views ${account.user}`) || [] : []
  art.useClient(app.client)
}

export function saveAccount(account) {
  write('account', account)
  useAccount(account)
}

export async function signOut() {
  const { client } = app
  remove('account')
  forgetPages()
  useAccount(null)
  if (client) try { await client.signOut() } catch (e) { /* The server forgets the TV by itself in time. */ }
}

// Copies of what pages show, so that they fill at once and then catch up

const fresh = new Map()
/** Gives `show` the copy there is, and then what the server says if it's different. Keeps small things over launches. */
export async function load(key, fetcher, show, { keeps = false, freshFor = 0 } = {}) {
  const user = app.account.user, name = `page ${key} ${user}`, copy = keeps ? read(name) : (fresh.get(name) || {}).value
  if (copy) show(copy, true)
  const known = fresh.get(name)
  if (copy && known && Date.now() - known.at < freshFor) return copy
  const value = await fetcher()
  if (!app.account || app.account.user !== user) return value
  fresh.set(name, { at: Date.now(), value })
  if (fresh.size > 80) fresh.delete(fresh.keys().next().value)
  if (copy && JSON.stringify(copy) === JSON.stringify(value)) return value
  if (keeps) write(name, value)
  show(value, false)
  return value
}
/** Fetches something a page will want, unless there's a recent copy. */
export function prepare(key, fetcher, options) {
  return load(key, fetcher, () => {}, Object.assign({ freshFor: 60000 }, options)).catch(() => {})
}
/** Something was watched or marked, so what was fetched before is old. */
export function changed() { fresh.forEach((entry) => { entry.at = 0 }) }

/** Says what went wrong in the middle of the screen. */
export function trouble(text, list) { return new Message(text, list) }

export const serverName = () => (app.account && app.account.name) || 'The server'

/** Runs `work` when nothing else has happened for a while. */
export function idle(work, wait = 1500) {
  let timer = setTimeout(work, wait)
  return () => { clearTimeout(timer); timer = 0 }
}
export { h }
