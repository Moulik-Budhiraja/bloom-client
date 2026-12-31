// The settings. They follow the account to every device, in the same words as the other versions of Bloom, and a TV can keep any of them to itself.
import { read, remove, write } from './store.js'
import { LANGUAGES } from './text.js'

export const HOME_SECTIONS = { continueWatching: 'Continue watching and next up', recordings: 'Recording now', latest: 'Recently added', resumeAudio: 'Continue listening', liveTV: 'On now' }
export const SEGMENTS = { Intro: 'Intros', Recap: 'Recaps', Outro: 'Credits', Preview: 'Previews', Commercial: 'Ads' }
export const RATES = [0, 120, 80, 60, 40, 20, 10, 6, 5, 3, 1.5].map((x) => x * 1000000)
export const FONTS = [['', 'Bloom'], ['Helvetica Neue', 'Helvetica'], ['Avenir Next', 'Avenir'], ['Georgia', 'Georgia'], ['Verdana', 'Verdana'], ['Courier New', 'Courier']]
export const MODES = [['Default', 'Default'], ['Always', 'Always'], ['OnlyForced', 'Only foreign speech'], ['Smart', 'When the audio is foreign'], ['None', 'Never']]

/** What each setting is until someone changes it, on this TV or elsewhere. */
export const usual = {
  homeBitrate: 0, awayBitrate: 0, maxHeight: 0, hdr: 'automatic',
  playNext: true, stillWatchingAfter: 3, skipBack: 10, resumeRewind: 0, rememberSpeed: false, cinemaMode: false,
  // Here the TV did something else than the other devices before it had these settings, and it stays that way until someone chooses.
  skipForward: 10, showsRemainingTime: true, controlsSeconds: 4,
  'segmentActions.Intro': 'ask', 'segmentActions.Recap': 'ask', 'segmentActions.Outro': 'ask', 'segmentActions.Preview': 'ask', 'segmentActions.Commercial': 'ask',
  audioChannels: 0, musicBitrate: 0, showBackdropMusic: false, backdropMusicVolume: 40,
  subtitleSize: 100, subtitlePosition: 0, subtitleFont: '', subtitleColor: '#FFFFFF', subtitleBold: false, subtitleOutline: true, subtitleOpacity: 100, subtitleBackground: 0, burnInSubtitles: false,
  cardSize: 100, textSize: 100, showsNames: true, showsWatchedMarks: true, showsLogos: true,
  homeSections: Object.keys(HOME_SECTIONS), nextUpDays: 365, nextUpRewatching: false,
}
/** These are the server's own, which other apps for Jellyfin go by too. */
const server = { SubtitleMode: 'Default', SubtitleLanguagePreference: '', AudioLanguagePreference: '', PlayDefaultAudioTrack: true, RememberAudioSelections: true, RememberSubtitleSelections: true, DisplayMissingEpisodes: false }
const isServers = (name) => name in server

const choices = {
  homeBitrate: RATES, awayBitrate: RATES, maxHeight: [0, 2160, 1080, 720], hdr: ['automatic', 'off'], stillWatchingAfter: [0, 2, 3, 5], skipBack: [5, 10, 15, 30], skipForward: [5, 10, 15, 30, 60], resumeRewind: [0, 5, 10, 20],
  controlsSeconds: [2, 3, 4, 6, 10], audioChannels: [0, 2, 6], musicBitrate: [0, 320000, 192000, 128000], backdropMusicVolume: [20, 40, 75], nextUpDays: [30, 90, 365, 36500], subtitleFont: FONTS.map((x) => x[0]), SubtitleMode: MODES.map((x) => x[0]),
}
/** From the least to the most, and how far each step goes. */
export const ranges = { cardSize: [60, 180, 10], textSize: [80, 140, 5], subtitleSize: [30, 300, 10], subtitlePosition: [0, 60, 4], subtitleOpacity: [30, 100, 10], subtitleBackground: [0, 100, 10] }
const LIBRARY = 'hiddenLibraries.', SEGMENT = 'segmentActions.'

/** Whether the TV knows what to do with a value. Any other stays where it is, for the devices that do. */
function isValid(name, value) {
  if (name.startsWith(LIBRARY)) return name.length > LIBRARY.length && !name.includes('/') && typeof value === 'boolean'
  if (!(name in usual) && !isServers(name)) return false
  if (name.startsWith(SEGMENT)) return ['ask', 'skip', 'ignore'].includes(value)
  if (name === 'homeSections') return Array.isArray(value) && new Set(value).size === value.length && value.every((x) => typeof x === 'string' && HOME_SECTIONS[x])
  if (name === 'subtitleColor') return typeof value === 'string' && /^#[0-9a-f]{6}$/i.test(value)
  if (choices[name]) return choices[name].includes(value)
  if (ranges[name]) return typeof value === 'number' && value >= ranges[name][0] && value <= ranges[name][1]
  return typeof value === typeof (isServers(name) ? server : usual)[name]
}
function decode(name, words) {
  if (typeof words !== 'string') return undefined
  try { const value = JSON.parse(words); return isValid(name, value) ? value : undefined } catch (e) { return undefined }
}
const isDated = (entry) => !!entry && Number.isSafeInteger(entry.updated) && entry.updated >= 0
const isSame = (a, b) => JSON.stringify(a) === JSON.stringify(b)

const everything = () => Object.assign({}, usual, server)
/** Every setting by its name, as it is on this TV. */
export const prefs = everything()
let active = null
export const isLocal = (name) => !!active && name in active.own
export const isHidden = (library) => prefs[LIBRARY + library.Id] === true

function apply() {
  const next = everything()
  if (active) {
    for (const name of Object.keys(server)) { const value = Object.assign({}, active.configuration, active.edits)[name]; if (value != null && isValid(name, value)) next[name] = value }
    for (const [from, words] of [[active.shared, (x) => x && x.value], [active.own, (x) => x]]) {
      for (const name of Object.keys(from)) { if (from === active.shared && isServers(name)) continue; const value = decode(name, words(from[name])); if (value !== undefined) next[name] = value }
    }
  }
  const changed = Object.keys(Object.assign({}, prefs, next)).filter((name) => !isSame(prefs[name], next[name]))
  for (const name of changed) if (name in next) prefs[name] = next[name]; else delete prefs[name]
  if (changed.length && active && active.notify) active.notify(changed)
}

function keep() {
  const { id, shared, own, configuration, isOld } = active
  write(id, { shared, own, configuration, isOld })
  apply()
}

/** Keeps the present value here, or goes back to following the account. */
export function setLocal(name, local) {
  if (!active || local === isLocal(name)) return
  if (isServers(name)) active.isOld = false
  if (local) active.own[name] = JSON.stringify(prefs[name] === undefined ? false : prefs[name])
  else delete active.own[name]
  keep()
  if (!local) refreshPreferences()
}

export function setPref(name, value) {
  if (!active || isSame(prefs[name], value)) return
  if (isLocal(name)) active.own[name] = JSON.stringify(value)
  else if (isServers(name)) return tellServer(name, value)
  else {
    const previous = active.shared[name]
    active.shared[name] = { value: JSON.stringify(value), updated: Math.max(Date.now(), isDated(previous) ? previous.updated + 1 : 0) }
    active.edited = true
  }
  keep()
  if (!isLocal(name)) refreshPreferences()
}

/** The next whole step up or down, wherever an older choice left it. */
export function step(name, way) {
  const [least, most, by] = ranges[name], now = prefs[name], next = way > 0 ? (Math.floor(now / by) + 1) * by : (Math.ceil(now / by) - 1) * by
  return Math.min(most, Math.max(least, next))
}

export function usePreferences(account, client, notify) {
  if (!account) { active = null; apply(); return undefined }
  const id = `settings ${account.server || account.base}/${account.user}`, kept = read(id) || {}
  active = { id, client, shared: kept.shared || {}, own: kept.own || {}, configuration: kept.configuration || null, edits: {}, isOld: !!kept.isOld }
  if (kept.local) { Object.assign(active.own, renewed(kept.local)); active.isOld = true }
  // Only the first account on this TV inherits what it had before there were accounts to keep it with. Anything already on the server wins.
  const old = read('prefs')
  if (old) {
    const before = renewed(old)
    for (const name of Object.keys(before)) {
      if (isServers(name)) { active.own[name] = before[name]; active.isOld = true }
      else if (!active.shared[name] && before[name] !== JSON.stringify(usual[name])) active.shared[name] = { value: before[name], updated: 0 }
    }
    remove('prefs')
  }
  if (active.isOld) adopt(active.shared)
  if (kept.local || old) keep(); else apply()
  active.notify = notify
  return refreshPreferences()
}

// What the TV had before it knew the same settings as the other devices

const OLD_SIZES = { subtitleSize: [80, 100, 130, 150], posters: [80, 100, 120] }, OLD_ACTIONS = { ask: 'ask', always: 'skip', never: 'ignore' }, OLD_MODES = { off: 'None', always: 'Always' }
const isLanguage = (code) => LANGUAGES.some((x) => x[0] && x[0] === code)
/** Turns old choices into new ones. Where one was about several things that are apart now, it's still about all of them. */
function renewed(old) {
  const own = {}, put = (name, value) => { if (isValid(name, value)) own[name] = JSON.stringify(value) }
  if (old.subtitleSize != null) put('subtitleSize', OLD_SIZES.subtitleSize[old.subtitleSize])
  if (old.posters != null) put('cardSize', OLD_SIZES.posters[old.posters])
  if (old.next != null) put('playNext', old.next)
  if (old.bitrate != null) { put('homeBitrate', old.bitrate * 1000000); put('awayBitrate', old.bitrate * 1000000) }
  if (old.intros != null) for (const kind of ['Intro', 'Recap', 'Preview', 'Commercial']) put(SEGMENT + kind, OLD_ACTIONS[old.intros])
  if (OLD_MODES[old.subtitles]) put('SubtitleMode', OLD_MODES[old.subtitles])
  if (isLanguage(old.subtitleLanguage)) put('SubtitleLanguagePreference', old.subtitleLanguage)
  // It came before the file's own default, which has a setting of its own now.
  if (isLanguage(old.audioLanguage)) { put('AudioLanguagePreference', old.audioLanguage); put('PlayDefaultAudioTrack', false) }
  return own
}
/** TVs shared these among themselves, and nothing else went by them. They stay as this TV's own, because the account may have something else. */
function adopt(entries) {
  const old = {}
  for (const key of ['subtitles', 'subtitleLanguage', 'audioLanguage']) { const entry = entries[`tv.${key}`]; if (isDated(entry)) try { old[key] = JSON.parse(entry.value) } catch (e) { /* Then it's as if it wasn't there. */ } }
  const found = renewed(old)
  for (const name of Object.keys(found)) if (!(name in active.own)) active.own[name] = found[name]
}
/** Once it's known what the account has, whatever is the same there can follow it. */
function settle(owner) {
  if (!owner.isOld || !owner.configuration || !owner.hasAdopted) return
  owner.isOld = false
  for (const name of Object.keys(server)) if (name in owner.own && owner.own[name] === JSON.stringify(owner.configuration[name] == null ? server[name] : owner.configuration[name])) delete owner.own[name]
}

// To and from the server

// The cached timestamps also cover edits made offline, even if the TV was switched off before the next try.
export function refreshPreferences() {
  if (!active) return Promise.resolve()
  if (!active.sending) { const owner = active; owner.sending = Promise.all([exchange(owner), refreshConfiguration(owner), locate(owner)]).then(() => { owner.sending = null; if (active === owner && owner.edited) return refreshPreferences(); return undefined }) }
  return active.sending
}

async function exchange(owner) {
  await null
  try {
    do {
      const theirs = await owner.client.settings()
      // A broken answer isn't written over, and asking again right away wouldn't help.
      if (active !== owner || !theirs || typeof theirs !== 'object' || Array.isArray(theirs)) { owner.edited = false; return }
      let send = false, received = false
      for (const name of Object.keys(Object.assign({}, theirs, owner.shared))) {
        const mine = owner.shared[name], other = theirs[name]
        if (mine && other && mine.updated === other.updated && mine.value === other.value) continue
        if (mine && (!isDated(other) || mine.updated > other.updated)) { if (decode(name, mine.value) !== undefined) { theirs[name] = mine; send = true } }
        else if (isDated(other) && decode(name, other.value) !== undefined) { owner.shared[name] = other; received = true }
      }
      owner.edited = false
      if (owner.isOld && !owner.hasAdopted) { adopt(theirs); owner.hasAdopted = received = true; settle(owner) }
      if (received) keep()
      if (send) await owner.client.saveSettings(theirs)
    } while (active === owner && owner.edited)
  } catch (e) { owner.edited = false /* It's tried again on the next change, reconnect or visit. */ }
}

async function refreshConfiguration(owner) {
  if (!owner.client.me) return
  try {
    const { Configuration } = await owner.client.me()
    // Something that was chosen meanwhile is newer.
    if (active !== owner || owner.telling || !Configuration) return
    owner.configuration = known(Configuration)
    settle(owner)
    keep()
  } catch (e) { /* What was known stays. */ }
}
const known = (configuration) => { const all = {}; for (const name of Object.keys(server)) if (configuration[name] != null) all[name] = configuration[name]; return all }

/** Who hears of it when the server refuses. */
export const refused = { tell: null }
function tellServer(name, value) {
  const owner = active
  owner.edits = Object.assign({}, owner.edits, { [name]: value })
  apply()
  if (!owner.telling) owner.telling = sendEdits(owner)
}
async function sendEdits(owner) {
  try {
    while (Object.keys(owner.edits).length) {
      const { edits } = owner
      // All of them are sent back together, so another device's changes have to be in there too.
      const all = Object.assign({}, (await owner.client.me()).Configuration, edits)
      for (const name of ['SubtitleLanguagePreference', 'AudioLanguagePreference']) if (all[name] === '') all[name] = null
      await owner.client.saveConfiguration(all)
      owner.configuration = known(all)
      const left = {}
      for (const name of Object.keys(owner.edits)) if (!isSame(owner.edits[name], edits[name])) left[name] = owner.edits[name]
      owner.edits = left
    }
    owner.telling = null
    if (active === owner) keep()
  } catch (e) {
    owner.edits = {}
    owner.telling = null
    if (active !== owner) return
    apply()
    if (refused.tell) refused.tell('The server didn’t save that.')
  }
}

// Where the TV is

/** Whether it's on the server's own network. */
export const isAtHome = () => !active || active.isAway !== true
async function locate(owner) {
  if (!owner.client.isAtHome) return
  try { owner.isAway = !(await owner.client.isAtHome()) } catch (e) { /* It hasn't moved, as far as anyone knows. */ }
}
/** The most that may be streamed here, in bits per second, or 0 for as much as the file has. */
export const usualRate = () => prefs[isAtHome() ? 'homeBitrate' : 'awayBitrate']
export const rateName = (rate) => (rate ? `${rate / 1000000} Mbps` : 'Original')
/** A cap that was chosen elsewhere may be between the player's usual choices. */
export function ratesIncluding(rate, rates = [40, 20, 10, 5, 2].map((x) => x * 1000000)) {
  if (rate && !rates.includes(rate)) rates = rates.concat(rate).sort((a, b) => b - a)
  return [0].concat(rates).map((value) => [value, rateName(value)])
}
