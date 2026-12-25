import { computed, signal } from '@preact/signals'
import { Client } from '../api/client'
import type { AuthResult, PublicInfo } from '../api/types'
import { deviceId } from './device'
import { disk, forgetAll, local, read, session, write } from './storage'

export interface Account {
  userId: string
  userName: string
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
export const server = signal<PublicInfo>({})
/** Whether there's a way in without the password. */
const canOpen = (account: Account) => !!(account.token || account.sealed)
const last = signal<string | null>(null)
/** Who was here before the sign-in page, when there's still a way in for them. */
const before = computed(() => accounts.value.find((one) => one.userId === last.value && canOpen(one)))
export const canReturn = computed(() => !current.value && !locked.value && !!before.value)

/** Other tabs change the list too, so every change starts from what's kept and not from what this tab last saw. */
function edit(change: (all: Account[]) => Account[]) {
  accounts.value = change(read<Account[]>('accounts') ?? [])
  write('accounts', accounts.value)
}
/** The sign-ins of accounts with a passcode, for as long as they're open in this tab. */
const openTokens = {
  read: (account: Account) => session.get(`bloom.open/${account.userId}`),
  write: (account: Account, token: string | null) => (token ? session.set(`bloom.open/${account.userId}`, token) : session.remove(`bloom.open/${account.userId}`)),
}

/** Opens who was here last. Someone who's only signed in on Jellyfin's own pages is signed in here too. */
export async function start() {
  server.value = read<PublicInfo>('server') ?? {}
  accounts.value = read<Account[]>('accounts') ?? []
  // A tab stays with its person, whoever is in front in another one.
  const find = (id: string | null) => accounts.value.find((one) => one.userId === id), account = find(session.get('bloom.current')) ?? find(read<string>('current'))
  if (account) open(account)
  const asked = new Client().publicInfo().then((info) => { server.value = info; write('server', info); return info })
  if (!accounts.value.length) await adopt(asked).catch(() => {})
  else asked.catch(() => {})
}

async function adopt(asked: Promise<PublicInfo>) {
  const info = await asked, saved = native.read().find((one) => one.Id === info.Id && one.AccessToken && one.UserId)
  if (!saved) return
  const user = await new Client(saved.AccessToken!, saved.UserId!).me()
  if (!accounts.value.length) add({ User: user, AccessToken: saved.AccessToken!, SessionInfo: { DeviceId: deviceId() } })
}

export function add(result: AuthResult) {
  const account: Account = { userId: result.User.Id, userName: result.User.Name ?? '', imageTag: result.User.PrimaryImageTag, token: result.AccessToken, device: result.SessionInfo?.DeviceId, isAdmin: result.User.Policy?.IsAdministrator === true }
  // Signing in with the password again takes the passcode away, which is the way out for someone who forgot it.
  edit((all) => (all.some((one) => one.userId === account.userId) ? all.map((one) => (one.userId === account.userId ? account : one)) : [...all, account]))
  activate(account, result.AccessToken)
}

/** Opens an account, stopping at the passcode when it has one. */
export function open(account: Account) {
  if (account.sealed) {
    const token = openTokens.read(account)
    if (token) return activate(account, token)
    close()
    native.clear()
    locked.value = account
    return
  }
  if (account.token) return activate(account, account.token)
  close()
  expired.value = account
}
/** Nobody is in front anymore, or someone else is. Coming back to an account with a passcode asks for it again. */
function close(next?: Account) {
  if (current.value?.sealed && current.value.userId !== next?.userId) openTokens.write(current.value, null)
  if (next) return
  // Whoever was here can be gone back to. Someone who was only asked for a passcode counts when nobody else was here before them.
  last.value = (current.value ?? (before.value ? null : locked.value))?.userId ?? last.value
  current.value = null; client.value = null; locked.value = null; expired.value = null
}

function activate(account: Account, token: string) {
  close(account)
  expired.value = null
  locked.value = null
  current.value = account
  client.value = new Client(token, account.userId, account.device)
  write('current', account.userId)
  session.set('bloom.current', account.userId)
  if (account.sealed) native.clear(); else native.share(account, token)
}

export function update(changes: Partial<Account>) {
  const now = current.value
  if (!now) return
  edit((all) => all.map((one) => (one.userId === now.userId ? { ...one, ...changes } : one)))
  current.value = accounts.value.find((one) => one.userId === now.userId) ?? { ...now, ...changes }
}

/** Someone set a passcode, signed out or signed in anew in another tab of Bloom. */
export function followOtherTabs() {
  addEventListener('storage', (event) => {
    if (event.key !== 'bloom.accounts') return
    accounts.value = read<Account[]>('accounts') ?? []
    const old = current.value, token = client.value?.token, waiting = locked.value ?? expired.value, now = accounts.value.find((one) => one.userId === (old ?? waiting)?.userId)
    if (!old) { if (waiting) if (now) open(now); else showSignIn(); return }
    if (!now) return showSignIn()
    if (now.sealed) { if (!old.sealed && token) openTokens.write(now, token); current.value = now; return }
    if (now.token === token) { openTokens.write(now, null); current.value = now; return }
    // The server ends a sign-in when the same person signs in here again, and there's a new one now.
    open(now)
  })
  // A link that opens in a new tab belongs to whoever is in the tab it was in.
  const claim = () => { if (current.value && !document.hidden) write('current', current.value.userId) }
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
  if (!account) return
  openTokens.write(account, null)
  edit((all) => all.map((one) => (one.userId === account.userId ? { ...one, token: undefined, sealed: undefined } : one)))
  native.clear()
  expired.value = accounts.value.find((one) => one.userId === account.userId) ?? null
}

let parting = (): Promise<unknown> | void => {}
export const beforeSignOut = (run: () => Promise<unknown>) => { parting = run }
export function signOut(account: Account) {
  const token = account.token ?? openTokens.read(account), isCurrent = current.value?.userId === account.userId
  const said = isCurrent ? parting() : undefined
  if (token) { const end = () => new Client(token, account.userId, account.device).signOut().catch(() => {}); if (said) said.then(end); else end() }
  openTokens.write(account, null)
  edit((all) => all.filter((one) => one.userId !== account.userId))
  native.clear()
  forgetAll(`remembered/${account.userId}`)
  forgetAll(`library/${account.userId}`)
  disk.forget(account.userId)
  if (!isCurrent) { if (current.value?.token) native.share(current.value, current.value.token); return }
  write('current', null)
  session.remove('bloom.current')
  const next = accounts.value.find(canOpen)
  if (next) open(next); else showSignIn()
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
  const account = current.value, token = client.value?.token
  if (!account || !token) return
  const sealed = passcode ? await seal(token, passcode) : undefined
  if (current.value?.userId !== account.userId) return
  update({ sealed, token: sealed ? undefined : token })
  openTokens.write(account, sealed ? token : null)
  if (sealed) native.clear(); else native.share(account, token)
}
export async function unlock(passcode: string): Promise<boolean> {
  const account = locked.value, token = account?.sealed ? await unseal(account.sealed, passcode) : null
  if (!account || !token) return false
  openTokens.write(account, token)
  activate(account, token)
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
    const id = server.value.Id
    if (!id) return
    deviceId()
    const all = this.read(), old = all.find((one) => one.Id === id)
    const entry = { ...old, Id: id, Name: server.value.ServerName, ManualAddress: location.origin, LastConnectionMode: 2, manualAddressOnly: true, UserId: account.userId, AccessToken: token, DateLastAccessed: Date.now() }
    this.write([entry, ...all.filter((one) => one.Id !== id)])
  },
  clear() {
    const all = this.read()
    if (all.some((one) => one.AccessToken)) this.write(all.map((one) => (one.Id === server.value.Id ? { ...one, AccessToken: null, UserId: null } : one)))
  },
}

/** Where people who run the server look after it. It's Jellyfin's own, which is signed in the same way when it opens. For someone with a passcode, native.js ends that when it's left. */
export function openDashboard() {
  const account = current.value, token = client.value?.token
  if (!account || !token) return
  native.share(account, token)
  location.assign('/web/#/dashboard')
}
