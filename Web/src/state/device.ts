// What this browser is called on the server, and what it can do.
import { local } from './storage'

declare const VERSION: string
export const version = typeof VERSION === 'string' ? VERSION : '0.0.0'

const agent = typeof navigator === 'undefined' ? '' : navigator.userAgent
const touch = typeof navigator === 'undefined' ? 0 : navigator.maxTouchPoints ?? 0

/** An iPad calls itself a Mac, but no Mac has a touch screen. */
export const isIPad = /iPad/.test(agent) || (/Macintosh/.test(agent) && touch > 1)
export const isIPhone = /iPhone|iPod/.test(agent)
export const isIOS = isIPad || isIPhone
export const isAndroid = /Android/.test(agent)
export const isMac = /Macintosh/.test(agent) && !isIPad
export const isWebKit = isIOS || (/AppleWebKit/.test(agent) && !/Chrome|Chromium|Edg|Android/.test(agent))
export const isFirefox = /Firefox/.test(agent)
/** Whether there's a pointer that can rest on something without pressing it. */
export const canHover = typeof matchMedia !== 'undefined' && matchMedia('(hover: hover)').matches

const browser = /Edg\//.test(agent) ? 'Edge' : /OPR\//.test(agent) ? 'Opera' : isFirefox || /FxiOS/.test(agent) ? 'Firefox' : /CriOS|Chrome/.test(agent) ? 'Chrome' : isWebKit ? 'Safari' : 'Browser'
const system = isIPhone ? 'iPhone' : isIPad ? 'iPad' : isAndroid ? 'Android' : isMac ? 'Mac' : /Windows/.test(agent) ? 'Windows' : /CrOS/.test(agent) ? 'Chromebook' : /Linux/.test(agent) ? 'Linux' : ''
/** "Chrome on Mac" */
export const deviceName = system ? `${browser} on ${system}` : browser
export const thisDevice = isIPhone || (isAndroid && /Mobile/.test(agent)) ? 'This phone' : isIPad || isAndroid ? 'This tablet' : 'This computer'

/** Jellyfin's own pages keep this device's ID under the same name. */
const KEY = '_deviceId2'
export function deviceId(): string {
  let id = local.get(KEY)
  if (!id) {
    id = crypto.randomUUID ? crypto.randomUUID() : Array.from(crypto.getRandomValues(new Uint8Array(16)), (n) => n.toString(16).padStart(2, '0')).join('')
    local.set(KEY, id)
  }
  return id
}
/** A sign-in ends the one before it on the same device, so those made here and those made on Jellyfin's pages need a name each. */
export const ownDevice = () => `${deviceId()}-bloom`
