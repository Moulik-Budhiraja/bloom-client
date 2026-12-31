// What this account's other devices ask of the TV: to play something, and to steer what's on.
import { app, close, open, trouble } from './app.js'
import { TICKS } from './api.js'
import { play, someoneIsThere } from './player.js'
import { listen } from './listen.js'
import { canListen, isTrack } from './listen-player.js'
import { prefs } from './preferences.js'
import { button } from './ui.js'
import * as volume from './volume.js'

/** The server writes the same ID with and without dashes. */
export const sameId = (a, b) => !!a && !!b && a.replace(/-/g, '').toLowerCase() === b.replace(/-/g, '').toLowerCase()
/** Only this account's own devices have a say in what plays here. The server lets administrators, and anyone it's told to, control everybody's. It leaves the name out when the request came from itself. */
const isOurs = ({ ControllingUserId: who }) => !/[^0-]/.test(who || '') || sameId(who, app.client.user)

/** What the server is told this TV can do. */
export const commands = () => ['PlayState', 'PlayNext', 'SetAudioStreamIndex', 'SetSubtitleStreamIndex'].concat(volume.canSet() ? ['SetVolume', 'VolumeUp', 'VolumeDown', 'Mute', 'Unmute', 'ToggleMute'] : [])

export function hear({ type, data }) {
  if (!app.client || !data || document.hidden) return
  // Also sent when another device starts or stops something.
  if (type === 'UserDataChanged') { app.devices.look(); return }
  if (!isOurs(data)) return
  if (type === 'Play') startFrom(data)
  else if (type === 'Playstate') steer(data)
  else if (type === 'GeneralCommand') obey(data.Name, data.Arguments || {})
}

let starts = 0
const current = () => app.player || app.listener
async function startFrom({ ItemIds: ids, StartIndex: first, StartPositionTicks: ticks, PlayCommand: how }) {
  const { client } = app, isAdded = how === 'PlayNext' || how === 'PlayLast', mine = isAdded ? starts : ++starts, at = isAdded ? 0 : first || 0
  if (!ids || !ids.length) return
  const all = await client.byId(ids.slice(at, at + 100)).catch(() => null)
  if (client !== app.client || mine !== starts || document.hidden) return
  const player = current(), audio = canListen() && (isAdded && player ? player === app.listener : all && all.length && isTrack(all[0]))
  const items = (all || []).filter((x) => audio ? isTrack(x) : x.MediaType === 'Video' || x.Type === 'TvChannel')
  if (!items.length) { if (!player) open(trouble(!all ? 'Couldn’t reach the server.' : canListen() ? 'This TV can’t play that.' : 'This TV only plays videos.', [button('Back', close)])); return }
  if (isAdded && player && player.group) { player.group.send('Queue', { ItemIds: items.map((x) => x.Id), Mode: how === 'PlayNext' ? 'QueueNext' : 'Queue' }); return }
  if (isAdded && player) { player.enqueue(items, how === 'PlayNext'); return }
  // The keyboard would stay in front of the video.
  if (document.activeElement && document.activeElement.blur) document.activeElement.blur()
  app.pressedAt = Date.now()
  const start = audio ? listen : play
  start(items[0], { from: (ticks || 0) / TICKS, queue: items.slice(1), local: true })
}

let line = Promise.resolve()
/** A title that's still opening can't be steered yet. What's asked meanwhile is done in that order once it's open. */
function whenOpen(run) {
  const player = current()
  if (!player) return
  line = line.then(async () => {
    for (let i = 0; i < 150 && current() === player && player.isOpening; i++) await new Promise((resolve) => setTimeout(resolve, 200))
    if (current() === player && !player.isGone) run(player)
  }).catch(() => {})
}

function steer({ Command: command, SeekPositionTicks: ticks }) {
  if (command === 'Stop') { starts++; if (current()) current().leave(); return }
  // The other device shows what came of it, so the controls here stay as they are.
  const steps = {
    Pause: (player) => player.toggle(false), Unpause: (player) => player.toggle(true), PlayPause: (player) => player.toggle(),
    NextTrack: (player) => { if (player.group || player.after) player.next() }, PreviousTrack: (player) => player.previous(),
    Seek: (player) => player.seek((ticks || 0) / TICKS), FastForward: (player) => player.seek(player.now + prefs.skipForward), Rewind: (player) => player.seek(player.now - prefs.skipBack),
  }
  if (steps[command]) whenOpen((player) => { someoneIsThere(); steps[command](player) })
}

function obey(name, values) {
  const key = Object.keys(values).find((x) => /^(volume|index)$/i.test(x)), number = key == null || values[key] === '' ? NaN : Number(values[key])
  const track = (list) => list.find((x) => x.Index === number)
  switch (name) {
    case 'SetVolume': if (number >= 0) { if (volume.isMuted() && number > 0) volume.mute(false); volume.set(number) } break
    case 'VolumeUp': volume.step(1); break
    case 'VolumeDown': volume.step(-1); break
    case 'Mute': volume.mute(true); break
    case 'Unmute': volume.mute(false); break
    case 'ToggleMute': volume.mute(!volume.isMuted()); break
    case 'SetAudioStreamIndex': if (app.player) whenOpen((player) => { const found = player.session && track(player.session.audios); if (found) { player.pickAudio(found); player.drawOptions() } }); return
    case 'SetSubtitleStreamIndex': if (app.player) whenOpen((player) => { const found = player.session && track(player.session.subtitles); if (found || number < 0) { player.pickSubtitle(found || null); player.drawOptions() } }); return
    default: return
  }
  if (current()) current().tellSoon()
}
