// Sign-ins kept on this TV. Each server knows its own users, and each sign-in has its own device session.
import { Client } from './api.js'
import { accountKey, movePages, read, remove, write } from './store.js'
import { sameId } from './remote.js'

// Keep credentials separate from the roster. Removing a sign-in must still work when
// the TV can't rewrite the list, without losing any other person's sign-in.
const secret = (account) => 'credential ' + accountKey(account)
const roster = () => read('accounts') || { list: [] }

export function accounts() {
  const saved = read('accounts')
  if (saved) {
    const list = saved.list.map((item) => {
      const credential = read(secret(item))
      return credential && (credential.token || credential.lock) ? Object.assign({}, item, credential) : null
    }).filter(Boolean)
    return { list, selected: saved.selected }
  }
  const previous = read('account')
  if (!previous || !previous.token) return { list: [] }
  // The account that had the TV to itself keeps its library, track choices and recent searches.
  if (previous.server) {
    movePages(previous.user, accountKey(previous))
    for (const prefix of ['picks', 'remembered']) {
      const old = prefix + ' ' + previous.user, value = read(old)
      if (value && write(prefix + ' ' + accountKey(previous), value)) remove(old)
    }
  }
  remember(previous)
  return { list: [previous], selected: accountKey(previous) }
}

export function selectedAccount() {
  const { list, selected } = accounts()
  return list.find((x) => accountKey(x) === selected)
}

/** The roster has only names and addresses. A locked account's credential has no plaintext token. */
export function remember(account) {
  const { token, lock, ...saved } = account, selected = accountKey(account)
  const list = roster().list.slice(), index = list.findIndex((x) => accountKey(x) === selected)
  if (index < 0) list.push(saved); else list[index] = saved
  const key = secret(account), old = read(key)
  if (!write(key, lock ? { lock } : { token })) return false
  if (!write('accounts', { list, selected })) {
    if (old) write(key, old); else remove(key)
    return false
  }
  if (read('account')) remove('account')
  return true
}

export function forget(account) {
  const key = accountKey(account), { list, selected } = roster()
  const erased = remove(secret(account)), legacy = remove('account')
  const updated = write('accounts', { list: list.filter((x) => accountKey(x) !== key), selected: selected === key ? null : selected })
  return erased && legacy && updated
}

const random = (count) => crypto.getRandomValues(new Uint8Array(count))
export const newDevice = () => Array.from(random(16), (n) => (n + 256).toString(16).slice(1)).join('')

// The passcode belongs to this TV. A cold start can't contact Jellyfin as this person before unlocking.
export const canLock = () => !!crypto.subtle
const bytes = (words) => new TextEncoder().encode(words)
async function keyFor(passcode, salt) {
  const base = await crypto.subtle.importKey('raw', bytes(passcode), 'PBKDF2', false, ['deriveKey'])
  return crypto.subtle.deriveKey({ name: 'PBKDF2', salt, iterations: 600000, hash: 'SHA-256' }, base, { name: 'AES-GCM', length: 256 }, false, ['encrypt', 'decrypt'])
}
const cipher = (account, iv) => ({ name: 'AES-GCM', iv, additionalData: bytes(accountKey(account)) })

export async function seal(account, passcode) {
  const salt = random(16), iv = random(12)
  const data = await crypto.subtle.encrypt(cipher(account, iv), await keyFor(passcode, salt), bytes(account.token))
  return { salt: Array.from(salt), iv: Array.from(iv), data: Array.from(new Uint8Array(data)) }
}

export async function unlock(account, passcode) {
  const { salt, iv, data } = account.lock
  const token = await crypto.subtle.decrypt(cipher(account, new Uint8Array(iv)), await keyFor(passcode, new Uint8Array(salt)), new Uint8Array(data))
  return Object.assign({}, account, { token: new TextDecoder().decode(token) })
}

export const locations = (account) => [account.base].concat(account.others || [])

/** A second address may point to someone else's server, or even a different copy of this server. */
export async function checkAddress(account, base, current = () => true) {
  const info = await new Client({ base }).info(3500)
  if (!current()) throw Error('The address changed.')
  if (!info || !sameId(info.Id, account.server)) throw Error('That’s a different server.')
  const other = Object.assign({}, account, { base, name: info.ServerName || account.name, version: info.Version || account.version })
  const me = await new Client(other).get('/Users/Me', null, 3500)
  if (!me || !sameId(me.Id, account.user)) throw Error('You’re not signed in at that address.')
  other.others = locations(account).filter((url) => url !== base)
  return other
}

/** Ask all addresses together. The first to answer both questions wins. */
export function fastest(account, current = () => true, fixed = false) {
  // Old sign-ins without a server id can only use their original address.
  if (!account.server) return Promise.resolve({ account })
  return new Promise((resolve) => {
    const all = fixed ? [account.base] : locations(account)
    let left = all.length, offline = true
    for (const base of all) checkAddress(account, base, current).then((verified) => resolve({ account: verified }), (e) => {
      if (!e.isAway) offline = false
      // Keep cached pages and downloads accessible offline, but never use the last address without verifying it.
      if (!--left) resolve(offline ? { account, offline: true } : null)
    })
  })
}
