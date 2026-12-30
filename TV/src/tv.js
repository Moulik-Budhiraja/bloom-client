// Which TV this is, and the few things that each make does its own way. The players are in engines.js.
import { shell } from './shell.js'

const attempt = (work, otherwise) => { try { return work() } catch (e) { return otherwise } }
const palm = () => window.webOSSystem || window.PalmSystem || null
export const isSamsung = () => !!window.tizen
export const isLG = () => !!palm()

/** LG numbers its system by year since 2022. The browser in it says which one it is. */
export function lgVersion(agent = navigator.userAgent) {
  const chrome = Number((/Chrome\/(\d+)/.exec(agent) || [])[1]) || 0
  return [[132, 26], [120, 25], [108, 24], [94, 23], [87, 22], [79, 6], [68, 5], [53, 4]].reduce((found, [from, version]) => (!found && chrome >= from ? version : found), 0) || 3
}

/** The name the server and the other devices show. */
export const deviceName = () => (isLG() ? 'LG TV' : attempt(() => shell().name(), null) || 'Samsung TV')

/** Asks LG's system for something. Gives null when it doesn't answer. */
function askLG(address, body) {
  return new Promise((resolve) => {
    const Bridge = window.WebOSServiceBridge || window.PalmServiceBridge
    if (!Bridge) { resolve(null); return }
    const bridge = new Bridge(), timer = setTimeout(() => resolve(null), 3000)
    bridge.onservicecallback = (words) => { clearTimeout(timer); const answer = attempt(() => JSON.parse(words), null); resolve(answer && answer.returnValue !== false ? answer : null) }
    attempt(() => bridge.call(address, JSON.stringify(body)))
  })
}

let hasUHD = true
/** What has to be known before anything plays. LG's sets with a small panel don't read 4K either. */
export function learn() { if (isLG()) askLG('luna://com.webos.service.tv.systemproperty/getSystemInfo', { keys: ['UHD'] }).then((it) => { if (it && it.UHD != null) hasUHD = String(it.UHD) === 'true' }) }
export const lgWidth = () => (hasUHD ? 3840 : 1920)

/** The TV's own address in the home network. */
export async function ownAddress() {
  if (shell()) return attempt(() => shell().address(), '')
  if (!isLG()) return attempt(() => window.webapis.network.getIp(), window.TEST_IP || '')
  const it = await askLG('luna://com.palm.connectionmanager/getStatus', {}), found = it && [it.wired, it.wifi].find((x) => x && x.state === 'connected' && x.ipAddress)
  return found ? found.ipAddress : ''
}

export function quit() {
  if (shell()) return attempt(() => shell().exit())
  if (isLG()) return attempt(() => palm().platformBack(), null)
  return attempt(() => window.tizen.application.getCurrentApplication().exit())
}

/** The TV puts up its screen saver when nothing is pressed, unless it's told that something is on. LG's sees that by itself. */
export function keepAwake(is) {
  if (shell()) return attempt(() => shell().keepAwake(is))
  return attempt(() => { const { appcommon } = window.webapis; appcommon.setScreenSaver(is ? appcommon.AppCommonScreenSaverState.SCREEN_SAVER_OFF : appcommon.AppCommonScreenSaverState.SCREEN_SAVER_ON) })
}

/** Android only brings its keyboard by itself after a touch. */
export const showKeyboard = () => attempt(() => shell().showKeyboard())
