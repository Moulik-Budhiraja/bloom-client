import { batch, computed, signal } from '@preact/signals'
import { Client } from '../api/client'
import type { AuthResult, PublicInfo } from '../api/types'
import { sameId } from './remote'
import { candidates, checkServer, quickest, reach, type Server } from './servers'
import { deviceId } from './device'
import { disk, forgetAll, local, read, session, write } from './storage'

export interface Account {
  userId: string
  userName: string
  /** The original address identifies the account even if a faster address is used later. */
  home?: string
  info?: PublicInfo
  addresses?: string[]
  imageTag?: string
  /** The sign-in. An account with a passcode has it sealed instead. */
  token?: string
  sealed?: string
  /** The device that the sign-in was made for. */
  device?: string
  /** Kept so that the way to the dashboard is there from the first moment. */
  isAdmin?: boolean
}

// Everyone who's signed in on this browser, and who's in front.
export const accounts = signal<Account[]>([])
export const current = signal<Account | null>(null)
export const client = signal<Client | null>(null)
/** Set while an account waits for its passcode. */
export const locked = signal<Account | null>(null)
/** Set while an account waits for its password, because the server doesn't take its sign-in anymore. */
export const expired = signal<Account | null>(null)
export const hosted = signal<PublicInfo>({})
export const server = computed(() => current.value?.info ?? hosted.value)
export const checking = signal<Account | null>(null)

/** Existing accounts on the server hosting Bloom keep their original keys. */
export function accountKey(account?: Account | null) {
  if (!account) return ''
  if (!account.home) return account.userId
  const id = account.info?.Id?.replaceAll('-', '').toLowerCase() ?? ''
  return `@${encodeURIComponent(account.home)}:${id}:${account.userId}`
}
export function accountName(account: Account, showServer = false) {
  if (!showServer && !accounts.value.some((one) => one.home)) return account.userName
  const name = account.info?.ServerName ?? hosted.value.ServerName, site = account.home || location.origin
  const repeated = accounts.value.some((one) => one.home !== account.home && one.userName === account.userName && (one.info?.ServerName ?? hosted.value.ServerName) === name)
  return `${account.userName} · ${repeated || !name ? site.replace(/^https?:\/\//, '') : name}`
}
const addresses = (account: Account) => account.addresses ?? [account.home ?? '']
const sameAccount = (a?: Account | null, b?: Account | null) => accountKey(a) === accountKey(b)
/** Whether there's a way in without the password. */
const canOpen = (account: Account) => !!(account.token || account.sealed)
const last = signal<string | null>(null)
/** Who was here before the sign-in page, when there's still a way in for them. */
const before = computed(() => accounts.value.find((one) => accountKey(one) === last.value && canOpen(one)))
export const canReturn = computed(() => !current.value && !locked.value && !!before.value)

/** Other tabs change the list too, so every change starts from what's kept and not from what this tab last saw. */
function edit(change: (all: Account[]) => Account[]) {
  accounts.value = change(read<Account[]>('accounts') ?? [])
  write('accounts', accounts.value)
}
/** The sign-ins of accounts with a passcode, for as long as they're open in this tab. */
const openTokens = {
  read: (account: Account) => session.get(`bloom.open/${accountKey(account)}`),
  write: (account: Account, token: string | null) => (token ? session.set(`bloom.open/${accountKey(account)}`, token) : session.remove(`bloom.open/${accountKey(account)}`)),
}

/** Opens who was here last. Someone who's only signed in on Jellyfin's own pages is signed in here too. */
export async function start() {
  hosted.value = read<PublicInfo>('server') ?? {}
  accounts.value = read<Account[]>('accounts') ?? []
  // A tab stays with its person, whoever is in front in another one.
  const find = (id: string | null) => accounts.value.find((one) => accountKey(one) === id), account = find(session.get('bloom.current')) ?? find(read<string>('current'))
  const opened = account && open(account)
  const asked = new Client().publicInfo().then((info) => {
    hosted.value = info
    const owner = client.peek()
    if (owner && !current.peek()?.addresses) owner.serverVersion = info.Version
    write('server', info)
    return info
  })
  if (!accounts.value.length) await adopt(asked).catch(() => {})
  else asked.catch(() => {})
  await opened
}

async function adopt(asked: Promise<PublicInfo>) {
  const info = await asked, saved = native.read().find((one) => one.Id === info.Id && one.AccessToken && one.UserId)
  if (!saved) return
  const user = await new Client(saved.AccessToken!, saved.UserId!).me()
  if (!accounts.value.length) add({ User: user, AccessToken: saved.AccessToken!, SessionInfo: { DeviceId: deviceId() } })
}

export function add(result: AuthResult, site?: Server) {
  if (!result.User?.Id || !result.AccessToken || !/^[a-z0-9-]+$/i.test(result.User.Id) || (site && result.ServerId && !sameId(site.info.Id, result.ServerId))) throw new Error("The server didn't return a valid sign-in.")
  const base = site?.base ?? ''
  const old = accounts.value.find((one) => one.userId === result.User.Id && addresses(one).includes(base) && (!site || sameId((one.info ?? hosted.value).Id, site.info.Id)))
  const account: Account = { userId: result.User.Id, userName: result.User.Name ?? '', imageTag: result.User.PrimaryImageTag, token: result.AccessToken, device: result.SessionInfo?.DeviceId, isAdmin: result.User.Policy?.IsAdministrator === true }
  if (old?.addresses || base) {
    account.home = old ? old.home : base
    account.info = site?.info ?? hosted.peek()
    account.addresses = old?.addresses ?? [base]
  }
  // Signing in with the password again takes the passcode away, which is the way out for someone who forgot it.
  edit((all) => (all.some((one) => sameAccount(one, account)) ? all.map((one) => (sameAccount(one, account) ? account : one)) : [...all, account]))
  activate(account, result.AccessToken, base)
  if (account.addresses && account.addresses.length > 1) refreshAddress()
}

/** Opens an account, stopping at the passcode when it has one. */
export function open(account: Account) {
  if (account.sealed) {
    const token = openTokens.read(account)
    if (token) return resume(account, token)
    close()
    native.clear()
    locked.value = account
    return
  }
  if (account.token) return resume(account, account.token)
  close()
  expired.value = account
}
/** Nobody is in front anymore, or someone else is. Coming back to an account with a passcode asks for it again. */
function close(next?: Account) {
  checking.value = null
  clearTimeout(retry)
  if (current.value?.sealed && !sameAccount(current.value, next)) openTokens.write(current.value, null)
  if (next) return
  // Whoever was here can be gone back to. Someone who was only asked for a passcode counts when nobody else was here before them.
  last.value = accountKey(current.value ?? (before.value ? null : locked.value)) || last.value
  current.value = null; client.value = null; locked.value = null; expired.value = null
}

function activate(account: Account, token: string | null, base: string) {
  const owner = new Client(token, account.userId, account.device, base, accountKey(account))
  owner.serverVersion = (account.info ?? hosted.peek()).Version
  batch(() => {
    close(account)
    expired.value = null
    locked.value = null
    current.value = account
    client.value = owner
  })
  write('current', owner.accountKey)
  session.set('bloom.current', owner.accountKey)
  if (!account.sealed) openTokens.write(account, null)
  if (account.sealed || account.home || !token) native.clear(); else native.share(account, token)
  if (!token) retry = window.setTimeout(refreshAddress, 20000)
}

/** Other addresses can lead to different servers when a device moves to another network. */
let retry = 0
async function resume(account: Account, token: string) {
  if (!account.addresses) return activate(account, token, '')
  checking.value = account
  const valid = () => checking.peek() === account
  const candidate = new Client(token, account.userId, account.device)
  try {
    const best = navigator.onLine === false ? null : await quickest(candidate, account.addresses, account.info!.Id!, valid)
    if (!valid()) return
    // Saved pages and downloads work offline. The client has no token until the address is verified.
    if (account.sealed) openTokens.write(account, token)
    activate(account, best ? token : null, best?.base ?? account.addresses[0])
    if (best) rememberAddress(best)
  } catch {
    if (!valid()) return
    close()
    forgetToken(account)
  }
}

function rememberAddress(found: Server) {
  const account = current.peek()
  if (!account?.addresses) return
  const owner = client.peek()
  if (owner && owner.base === found.base) owner.serverVersion = found.info.Version
  // Keep the result in this tab. Two tabs may choose different addresses at the same time.
  if (account.info?.ServerName !== found.info.ServerName || account.info?.Version !== found.info.Version) current.value = { ...account, info: found.info }
}

export function alternatives(owner: Client) {
  const account = current.value
  return account && owner === client.value ? addresses(account).filter((one) => one !== owner.base) : []
}

export async function verifyAddress(owner: Client, base: string) {
  const id = server.peek().Id
  if (!id || !owner.token || owner !== client.peek()) throw new Error("You're not signed in.")
  await checkServer(owner, base, id, () => client.peek() === owner)
}

export async function addAddress(owner: Client, input: string) {
  const choices = candidates(input)
  const known = (base: string) => base === owner.base || alternatives(owner).includes(base)
  if (known(choices[0])) throw new Error('That address is already here.')
  const base = choices.length === 1 ? choices[0] : (await reach(choices, server.peek().Id)).base
  await verifyAddress(owner, base)
  if (client.peek() !== owner || known(base)) return
  update({ addresses: [owner.base, ...alternatives(owner), base], info: server.peek() })
  await refreshAddress()
  return base
}

export function removeAddress(owner: Client, base: string) {
  if (!alternatives(owner).includes(base)) return
  const left = addresses(current.peek()!).filter((one) => one !== base)
  update(left.length === 1 && left[0] === '' && !current.peek()?.home ? { addresses: undefined, info: undefined } : { addresses: left })
}

let probing: { owner: Client; addresses: string[]; job: Promise<void> } | undefined
export async function refreshAddress() {
  const account = current.peek(), owner = client.peek()
  if (!owner || !account?.addresses) return
  if (probing?.owner === owner && probing.addresses === account.addresses) return probing.job
  const token = owner.token ?? account.token ?? openTokens.read(account)
  if (!token) return
  const valid = () => client.peek() === owner && !checking.peek() && JSON.stringify(current.peek()?.addresses) === JSON.stringify(account.addresses)
  const candidate = new Client(token, account.userId, owner.deviceId)
  const job = quickest(candidate, [owner.base, ...alternatives(owner)], account.info!.Id!, valid).then((best) => {
    if (!valid()) return
    if (!best) {
      if (owner.token) activate(current.peek()!, null, owner.base)
      else { clearTimeout(retry); retry = window.setTimeout(refreshAddress, 20000) }
      return
    }
    if (!owner.token || owner.base !== best.base) activate(current.peek()!, token, best.base)
    rememberAddress(best)
  }, () => { if (valid()) expire() })
  probing = { owner, addresses: account.addresses, job }
  await job
  if (probing?.job === job) probing = undefined
}

export function update(changes: Partial<Account>) {
  const now = current.value
  if (!now) return
  edit((all) => all.map((one) => (sameAccount(one, now) ? { ...one, ...changes } : one)))
  current.value = accounts.value.find((one) => sameAccount(one, now)) ?? { ...now, ...changes }
}

/** Someone set a passcode, signed out or signed in anew in another tab of Bloom. */
export function followOtherTabs() {
  let retryAfter = 0
  Client.onUnreachable = (from) => {
    if (from !== client.peek() || !current.peek()?.addresses || Date.now() < retryAfter) return
    retryAfter = Date.now() + 5000
    refreshAddress()
  }
  const network = (navigator as Navigator & { connection?: EventTarget }).connection
  network?.addEventListener('change', refreshAddress)
  window.addEventListener('storage', (event) => {
    if (event.key !== 'bloom.accounts') return
    accounts.value = read<Account[]>('accounts') ?? []
    const old = current.value, token = client.value?.token, waiting = checking.value ?? locked.value ?? expired.value, now = accounts.value.find((one) => sameAccount(one, waiting ?? old))
    if (!old || checking.value) { if (waiting) if (now) open(now); else showSignIn(); return }
    if (!now) return showSignIn()
    const changed = JSON.stringify(now.addresses) !== JSON.stringify(old.addresses)
    if (changed && !addresses(now).includes(client.peek()!.base)) return open(now)
    if (changed) queueMicrotask(refreshAddress)
    if (now.sealed) { if (!old.sealed && token) openTokens.write(now, token); current.value = now; return }
    if (now.token === token) { openTokens.write(now, null); current.value = now; return }
    // The server ends a sign-in when the same person signs in here again, and there's a new one now.
    open(now)
  })
  // A link that opens in a new tab belongs to whoever is in the tab it was in.
  const claim = () => { if (current.value && !document.hidden) write('current', accountKey(current.value)) }
  addEventListener('focus', claim)
  document.addEventListener('visibilitychange', claim)
}

/** The next visit still opens the last account, in case this was only a look. */
export function showSignIn() { close() }
export function returnToLast() { if (before.value) open(before.value) }
/** Asks for the password of the current account again. */
export function expire() {
  const account = current.value
  showSignIn()
  if (account) forgetToken(account)
}
function forgetToken(account: Account) {
  openTokens.write(account, null)
  edit((all) => all.map((one) => (sameAccount(one, account) ? { ...one, token: undefined, sealed: undefined } : one)))
  native.clear()
  expired.value = accounts.value.find((one) => sameAccount(one, account)) ?? null
}

let parting = (): Promise<unknown> | void => {}
export const beforeSignOut = (run: () => Promise<unknown>) => { parting = run }
export function signOut(account: Account) {
  const token = account.token ?? openTokens.read(account), isCurrent = sameAccount(current.value, account), base = isCurrent ? client.peek()!.base : addresses(account)[0]
  const said = isCurrent ? parting() : undefined
  if (token) {
    const end = async () => {
      const from = new Client(token, account.userId, account.device, base)
      if (!account.addresses) return from.signOut()
      // The last address may be out of reach from here, especially for an account that isn't open.
      const best = await quickest(from, [base, ...account.addresses.filter((one) => one !== base)], account.info!.Id!, () => true)
      if (best) await new Client(token, account.userId, account.device, best.base).signOut()
    }
    if (said) said.then(end).catch(() => {}); else end().catch(() => {})
  }
  openTokens.write(account, null)
  edit((all) => all.filter((one) => !sameAccount(one, account)))
  native.clear()
  const key = accountKey(account)
  write(`remembered/${key}`, null)
  forgetAll(`remembered/${key}/`)
  forgetAll(`library/${key}/`)
  disk.forget(key)
  import('./downloads').then(({ forgetDownloads }) => forgetDownloads(key)).catch(() => {})
  if (!isCurrent) { if (current.value?.token) native.share(current.value, current.value.token); return }
  write('current', null)
  session.remove('bloom.current')
  const next = accounts.value.find(canOpen)
  showSignIn()
  if (next) open(next)
}

// MARK: Passcodes

/** Browsers only do this for pages that came over an encrypted connection. */
export const canSeal = () => typeof crypto !== 'undefined' && !!crypto.subtle
const text = (bytes: Uint8Array) => btoa(String.fromCharCode(...bytes)), plain = (coded: string) => Uint8Array.from(atob(coded), (one) => one.charCodeAt(0))

async function keyOf(passcode: string, salt: Uint8Array) {
  const start = await crypto.subtle.importKey('raw', new TextEncoder().encode(passcode), 'PBKDF2', false, ['deriveKey'])
  return crypto.subtle.deriveKey({ name: 'PBKDF2', hash: 'SHA-256', salt: salt as BufferSource, iterations: 300_000 }, start, { name: 'AES-GCM', length: 256 }, false, ['encrypt', 'decrypt'])
}
export async function seal(token: string, passcode: string) {
  const salt = crypto.getRandomValues(new Uint8Array(16)), start = crypto.getRandomValues(new Uint8Array(12))
  const hidden = await crypto.subtle.encrypt({ name: 'AES-GCM', iv: start }, await keyOf(passcode, salt), new TextEncoder().encode(token))
  return [salt, start, new Uint8Array(hidden)].map(text).join('.')
}
export async function unseal(sealed: string, passcode: string): Promise<string | null> {
  const [salt, start, hidden] = sealed.split('.').map(plain)
  try { return new TextDecoder().decode(await crypto.subtle.decrypt({ name: 'AES-GCM', iv: start as BufferSource }, await keyOf(passcode, salt), hidden as BufferSource)) } catch { return null }
}

/** With a passcode, the sign-in can't be read from this browser without it. */
export async function setPasscode(passcode: string | null) {
  const account = current.value
  if (!account) return
  const token = account.token ?? openTokens.read(account)
  if (!token) return
  const sealed = passcode ? await seal(token, passcode) : undefined
  if (!sameAccount(current.peek(), account) || (current.peek()?.token ?? openTokens.read(account)) !== token) return
  update({ sealed, token: sealed ? undefined : token })
  openTokens.write(account, sealed ? token : null)
  if (sealed) native.clear(); else native.share(account, token)
}
export async function unlock(passcode: string): Promise<boolean> {
  const account = locked.value, token = account?.sealed ? await unseal(account.sealed, passcode) : null
  if (!account || !token || locked.peek() !== account) return false
  if (!account.addresses) openTokens.write(account, token)
  await resume(account, token)
  return true
}

// MARK: Jellyfin's own pages

interface NativeServer { Id?: string; Name?: string; UserId?: string | null; AccessToken?: string | null; ManualAddress?: string; LastConnectionMode?: number; DateLastAccessed?: number; [other: string]: unknown }

/** Where Jellyfin's own pages at /web/ look for who's signed in. They're on the same address, so they can have it from here. */
export const native = {
  key: 'jellyfin_credentials',
  read(): NativeServer[] { try { return JSON.parse(local.get(this.key) ?? '{}').Servers ?? [] } catch { return [] } },
  write(servers: NativeServer[]) { local.set(this.key, JSON.stringify({ Servers: servers })) },
  share(account: Account, token: string) {
    const id = hosted.value.Id
    if (!id || account.home || (account.info && !sameId(account.info.Id, id))) return
    deviceId()
    const all = this.read(), old = all.find((one) => one.Id === id)
    const entry = { ...old, Id: id, Name: hosted.value.ServerName, ManualAddress: location.origin, LastConnectionMode: 2, manualAddressOnly: true, UserId: account.userId, AccessToken: token, DateLastAccessed: Date.now() }
    this.write([entry, ...all.filter((one) => one.Id !== id)])
  },
  clear() {
    const all = this.read()
    if (all.some((one) => one.AccessToken)) this.write(all.map((one) => (one.Id === hosted.value.Id ? { ...one, AccessToken: null, UserId: null } : one)))
  },
}

/** Where people who run the server look after it. It's Jellyfin's own, which is signed in the same way when it opens. For someone with a passcode, native.js ends that when it's left. */
export function openDashboard() {
  const account = current.value, token = client.value?.token
  if (!account || !token) return
  if (client.peek()!.base) return location.assign(client.peek()!.base + '/web/#/dashboard')
  native.share(account, token)
  location.assign('/web/#/dashboard')
}
