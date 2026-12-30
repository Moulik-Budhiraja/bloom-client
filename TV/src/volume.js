// How loud the TV itself is. With a receiver connected it may stay where it is, whatever it's told.
import { speaker } from './shell.js'

const audio = () => (window.tizen && window.tizen.tvaudiocontrol) || speaker()
const ask = (run, none) => { try { const it = audio(); return it ? run(it) : none } catch (e) { return none } }

export const canSet = () => ask((it) => it.getVolume() >= 0, false)
export const level = () => ask((it) => it.getVolume(), 100)
export const isMuted = () => ask((it) => it.isMute(), false)
export const set = (to) => ask((it) => it.setVolume(Math.max(0, Math.min(100, Math.round(to)))))
export const step = (way) => ask((it) => (way > 0 ? it.setVolumeUp() : it.setVolumeDown()))
export const mute = (on) => ask((it) => it.setMute(on))
/** Also for what's done with the TV's own remote. */
export const watch = (run) => ask((it) => it.setVolumeChangeListener(run))
