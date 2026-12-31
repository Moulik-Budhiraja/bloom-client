// Starts Bloom, and turns the remote's buttons into what pages understand.
import { app, close, disconnect, top } from './app.js'
import { pause, waitWhile } from './art.js'
import { hold } from './motion.js'
import { accounts } from './accounts.js'
import { refreshAddress, resumeAccount } from './accountPages.js'
import { isStarting } from './engines.js'
import { drop, play } from './player.js'
import { usePointer } from './pointer.js'
import { isLG, learn, quit, showKeyboard } from './tv.js'
import './wrapped/wrapped.css'

const KEYS = {
  13: 'ok', 37: 'left', 38: 'up', 39: 'right', 40: 'down', 10009: 'back', 27: 'back', 8: 'back', 65385: 'back', 65376: 'done',
  10252: 'playpause', 32: 'playpause', 415: 'play', 19: 'pause', 413: 'stop', 417: 'forward', 412: 'rewind', 10233: 'next', 10232: 'previous', 427: 'channelup', 428: 'channeldown',
  // LG's own numbers, which the Android app sends too.
  461: 'back', 33: 'channelup', 34: 'channeldown',
}

let held = null, times = 0, okTimer = 0, okWaits = false

function press(key, count) {
  app.pressedAt = Date.now()
  if (app.player) return app.player.key(key, count)
  const page = top()
  if (page && page.mediaKey && page.mediaKey(key, count)) return
  if (app.listener && ['play', 'pause', 'playpause', 'next', 'previous', 'forward', 'rewind', 'stop'].includes(key)) return app.listener.key(key, count)
  if (!page) return
  if (key === 'back') { if (!(page.back && page.back()) && !close()) quit(); return }
  if (key === 'play' || key === 'pause' || key === 'playpause') {
    if (count) return
    // A page that plays something itself takes these as they are.
    if (page.plays) return page.plays(key)
    if (key !== 'pause' && page.line && page.line.play) return page.line.play()
    if (key !== 'pause') key = 'ok'
  }
  // Only what moves the focus repeats.
  if (count && (key === 'ok' || key === 'hold')) return
  if (['ok', 'hold', 'left', 'right', 'up', 'down'].includes(key)) page.key(key)
}

document.addEventListener('keydown', (event) => {
  const key = KEYS[event.keyCode], isTyping = document.activeElement && document.activeElement.tagName === 'INPUT'
  if (!key) return
  // While the keyboard is up it uses the arrows, and Backspace deletes.
  if (isTyping && (event.keyCode === 8 || event.keyCode === 32 || ((key === 'left' || key === 'right') && document.activeElement.value))) return
  event.preventDefault()
  // Done on the TV's keyboard goes on to the next step.
  if (key === 'done') { const line = top() && top().line; document.activeElement.blur(); if (isTyping && line && line.done) line.done(); return }
  if (isTyping && (event.keyCode === 65385 || event.keyCode === 461)) { document.activeElement.blur(); return }
  if (held === key) times++; else { held = key; times = 0 }
  hold(times > 0)
  pause('held', times > 1)
  const line = !app.player && top() && top().line
  // Where holding does the same as pressing there's nothing to wait for.
  if (key === 'ok' && line && line.hold && line.hold !== line.open) {
    if (times === 0) { okWaits = true; clearTimeout(okTimer); okTimer = setTimeout(() => { if (okWaits) { okWaits = false; press('hold', 0) } }, 550) }
    return
  }
  press(key, times)
})
document.addEventListener('keyup', (event) => {
  held = null
  times = 0
  hold(false)
  pause('held', false)
  if (KEYS[event.keyCode] === 'ok' && okWaits) { okWaits = false; clearTimeout(okTimer); press('ok', 0) }
})
const reconnect = () => refreshAddress()
window.addEventListener('online', reconnect)
if (navigator.connection && navigator.connection.addEventListener) navigator.connection.addEventListener('change', reconnect)
document.addEventListener('visibilitychange', () => {
  if (document.hidden) {
    if (app.player) app.player.sleep(); else drop(true)
    disconnect()
  } else if (app.client) refreshAddress(true)
  else if (top() && top().shown) top().shown(false)
})

// LG says when its keyboard goes.
document.addEventListener('keyboardStateVisibilityChange', (event) => { if (event.detail && !event.detail.visibility && document.activeElement) document.activeElement.blur() })
document.addEventListener('focusin', (event) => { if (event.target.tagName === 'INPUT') showKeyboard() })
if (isLG()) usePointer(press)
learn()
if (window.tizen) document.documentElement.classList.add('tizen')
try { window.tizen.tvinputdevice.registerKeyBatch(['MediaPlayPause', 'MediaPlay', 'MediaPause', 'MediaStop', 'MediaFastForward', 'MediaRewind', 'MediaTrackNext', 'MediaTrackPrevious', 'ChannelUp', 'ChannelDown']) } catch (e) { /* Not a TV. */ }

waitWhile(() => app.player || document.hidden || Date.now() - app.pressedAt < 1500)
// Looking for servers needs the TV's own scripts.
if (!accounts().list.length && isStarting()) window.onload = resumeAccount
else resumeAccount()
// For the web inspector.
window.bloom = { app, play, press, pause }
