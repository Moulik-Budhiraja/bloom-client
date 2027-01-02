import { Client, ServerError } from '../api/client'
import type { PublicInfo } from '../api/types'
import { sameId } from './remote'

export interface Server { base: string; info: PublicInfo }

/** A pasted Jellyfin web link and a server address lead to the same API. Keep subdirectory installations intact. */
export function address(text: string): string {
  const input = text.trim()
  const invalid = () => new Error("That isn't a server address.")
  if (!input || /[\\\s]/.test(input) || input.startsWith('/')) throw invalid()
  let url: URL
  try { url = new URL(input.includes('://') ? input : 'https://' + input) } catch { throw invalid() }
  if (!['https:', 'http:'].includes(url.protocol) || url.username || url.password) throw invalid()
  if (url.protocol === 'http:' && url.origin !== location.origin) throw new Error('Use an HTTPS address for another server.')
  const base = url.origin + url.pathname.replace(/\/web(?:\/.*)?$/i, '').replace(/\/+$/, '')
  return base === location.origin ? '' : base
}

/** Jellyfin also listens on 8920 for TLS. A fully specified address always wins. */
export function candidates(text: string): string[] {
  const base = address(text)
  if (!base || text.includes('://') || /^[^/?#]+:\d+(?:[/?#]|$)/.test(text.trim())) return [base]
  const other = new URL(base)
  other.port = '8920'
  return [base, other.href.replace(/\/$/, '')]
}

/** Choose a reachable address before asking for a password. A saved address may now serve another library. */
export async function reach(bases: string[], id?: string): Promise<Server> {
  const stop = new AbortController()
  try {
    const jobs = bases.map(async (base) => {
      const found = await findServer(base, stop.signal)
      if (id && !sameId(id, found.info.Id)) throw new Error("That's a different server.")
      return found
    })
    const first = await Promise.any(jobs)
    if (first.base === bases[0]) return first
    return await Promise.race([jobs[0].catch(() => first), new Promise<Server>((resolve) => setTimeout(() => resolve(first), 1500))])
  } catch (error) {
    if (error instanceof AggregateError) throw error.errors[0]
    throw error
  } finally { stop.abort() }
}

export function guestAt(base: string, version?: string) {
  const guest = new Client(null, '', undefined, base)
  guest.serverVersion = version
  return guest
}

export async function findServer(base: string, signal?: AbortSignal): Promise<Server> {
  const info = await guestAt(base).get<PublicInfo>('/System/Info/Public', {}, signal)
  if (!info || typeof info.Id !== 'string' || !/^[a-z0-9-]+$/i.test(info.Id) || (info.ServerName != null && typeof info.ServerName !== 'string')) throw new Error("There's no Jellyfin server at that address.")
  return { info: { ...info, ServerName: info.ServerName || new URL(base || location.origin).host }, base }
}

/** Check the server without a token first. A copy with the same ID may not know this sign-in. */
export async function checkServer(from: Client, base: string, serverId: string, current: () => boolean, signal?: AbortSignal) {
  const found = await findServer(base, signal)
  if (!sameId(serverId, found.info.Id)) throw new Error("That's a different server.")
  if (!current() || signal?.aborted) throw new Error('The account changed.')
  const other = new Client(from.token, from.userId, from.deviceId, base, from.accountKey)
  const me = await other.get<{ Id: string }>('/Users/Me', {}, signal)
  if (!current() || !sameId(me.Id, from.userId)) throw new Error("You're not signed in at that address.")
  return found
}

/** Only return an address that takes this user's sign-in. Don't keep trying the rest after one succeeds. */
export async function quickest(from: Client, addresses: string[], serverId: string, current: () => boolean) {
  const stop = new AbortController(), timer = setTimeout(() => stop.abort(), 4500)
  try {
    const start = performance.now()
    const attempts = addresses.map((base) => checkServer(from, base, serverId, current, stop.signal))
    const first = await Promise.any(attempts)
    // Switching addresses reloads a stream. As on the Mac, stay on the current one when it's nearly as fast.
    if (first.base === addresses[0]) return first
    const grace = Math.min(500, Math.max(5, (performance.now() - start) / 2))
    return await Promise.race([attempts[0].catch(() => first), new Promise<Server>((resolve) => setTimeout(() => resolve(first), grace))])
  } catch (error) {
    if (error instanceof AggregateError && error.errors.every((e) => e instanceof ServerError && e.kind === 'unauthorized')) throw new Error('Your sign-in has expired.')
    return null
  } finally { clearTimeout(timer); stop.abort() }
}
