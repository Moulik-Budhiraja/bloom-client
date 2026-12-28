import { batch, signal } from '@preact/signals'
import { TICKS, type RemoteSession } from '../api/types'

/** Something that was asked for here. It holds until the other device says the same, or has had the time to. */
class Wish<T> {
  private wanted: { value: T; until: number } | null = null
  make(value: T, now: number) { this.wanted = { value, until: now + 8000 } }
  settle(said: T, now: number): T {
    if (this.wanted && this.wanted.value !== said && now < this.wanted.until) return this.wanted.value
    this.wanted = null
    return said
  }
  isOpen(now: number) { return !!this.wanted && now < this.wanted.until }
  drop() { this.wanted = null }
}

/** What another device is playing. The server hears from it every ten seconds or so, and in between this counts on by itself. */
export class RemotePlayer {
  /** Whatever shows one of these is drawn again when it changes. */
  private kept
  /** Since when the server says that nothing is on, or 0. */
  missed = 0
  /** When it was at `place`, and what the server last said about that. */
  private since = 0
  private heard = 0
  private said = 0
  private wishes = this.noWishes()
  private noWishes() { return { pause: new Wish<boolean>(), mute: new Wish<boolean>(), volume: new Wish<number | undefined>(), audio: new Wish<number | undefined>(), subtitle: new Wish<number>(), place: new Wish<number>() } }

  constructor(session: RemoteSession, now = Date.now()) {
    this.kept = { session: signal(session), isPaused: signal(false), isMuted: signal(false), volume: signal<number | undefined>(undefined), audio: signal<number | undefined>(undefined), subtitle: signal(-1), place: signal(0) }
    this.begin(session, now)
  }
  get session() { return this.kept.session.value }
  private set session(to) { this.kept.session.value = to }
  get isPaused() { return this.kept.isPaused.value }
  private set isPaused(to) { this.kept.isPaused.value = to }
  get isMuted() { return this.kept.isMuted.value }
  private set isMuted(to) { this.kept.isMuted.value = to }
  get volume() { return this.kept.volume.value }
  private set volume(to) { this.kept.volume.value = to }
  get audio() { return this.kept.audio.value }
  private set audio(to) { this.kept.audio.value = to }
  /** Below zero for none. */
  get subtitle() { return this.kept.subtitle.value }
  private set subtitle(to) { this.kept.subtitle.value = to }
  private get place() { return this.kept.place.value }
  private set place(to) { this.kept.place.value = to }

  private begin(session: RemoteSession, now: number) {
    const state = session.PlayState
    this.session = session
    this.wishes = this.noWishes()
    this.isPaused = state?.IsPaused === true
    this.isMuted = state?.IsMuted === true
    this.volume = state?.VolumeLevel
    this.audio = state?.AudioStreamIndex
    this.subtitle = state?.SubtitleStreamIndex ?? -1
    this.said = this.place = (state?.PositionTicks ?? 0) / TICKS
    this.since = this.heard = now
  }

  get id() { return this.session.Id ?? '' }
  get item() { return this.session.NowPlayingItem }
  get deviceName() { return nameOf(this.session) }
  get duration() { return (this.item?.RunTimeTicks ?? 0) / TICKS }
  /** An app that isn't connected can be seen but not told anything. */
  get canControl() { return this.session.SupportsRemoteControl !== false }
  get canSeek() { return this.canControl && this.session.PlayState?.CanSeek !== false && this.duration > 0 }
  takes(command: string) { return this.canControl && this.session.SupportedCommands?.includes(command) === true }

  position(now = Date.now()) {
    const at = this.place + (this.isPaused ? 0 : Math.max(0, now - this.since) / 1000)
    return Math.max(0, this.duration > 0 ? Math.min(at, this.duration) : at)
  }

  /** Takes in what the server says now. */
  hear(session: RemoteSession, now = Date.now()) { batch(() => this.takeIn(session, now)) }
  private takeIn(session: RemoteSession, now: number) {
    if (session.NowPlayingItem?.Id !== this.item?.Id) return this.begin(session, now)
    const state = session.PlayState, told = (state?.PositionTicks ?? 0) / TICKS, guess = this.position(now), gap = (now - this.heard) / 1000
    const isPaused = this.wishes.pause.settle(state?.IsPaused === true, now)
    // The device hasn't heard of the new place yet, or its own is only a few seconds behind.
    const isSeeking = this.wishes.place.isOpen(now) && Math.abs(told - guess) > 5
    if (!isSeeking) this.wishes.place.drop()
    const isBehind = !isPaused && (told === this.said || (guess >= told - 1 && guess <= told + gap + 1.5))
    this.place = isSeeking || isBehind || isPaused !== (state?.IsPaused === true) ? guess : told
    this.since = this.heard = now
    this.said = told
    this.missed = 0
    this.session = session
    this.isPaused = isPaused
    this.isMuted = this.wishes.mute.settle(state?.IsMuted === true, now)
    this.volume = this.wishes.volume.settle(state?.VolumeLevel, now)
    this.audio = this.wishes.audio.settle(state?.AudioStreamIndex, now)
    this.subtitle = this.wishes.subtitle.settle(state?.SubtitleStreamIndex ?? -1, now)
  }

  // MARK: What's asked of it shows at once

  pause(on: boolean, now = Date.now()) { batch(() => { this.place = this.position(now); this.since = now; this.isPaused = on }); this.wishes.pause.make(on, now) }
  seek(to: number, now = Date.now()) { this.place = Math.max(0, this.duration > 0 ? Math.min(to, this.duration) : to); this.since = now; this.wishes.place.make(this.place, now) }
  setVolume(to: number, now = Date.now()) { this.volume = to; this.wishes.volume.make(to, now); if (to > 0 && this.isMuted) this.mute(false, now) }
  mute(on: boolean, now = Date.now()) { this.isMuted = on; this.wishes.mute.make(on, now) }
  pickAudio(index: number, now = Date.now()) { this.audio = index; this.wishes.audio.make(index, now) }
  pickSubtitle(index: number, now = Date.now()) { this.subtitle = index; this.wishes.subtitle.make(index, now) }
}

export const nameOf = (session: RemoteSession) => session.DeviceName ?? session.Client ?? 'Another device'
/** The server writes the same ID with and without dashes. */
export const sameId = (a?: string, b?: string) => !!a && !!b && a.replaceAll('-', '').toLowerCase() === b.replaceAll('-', '').toLowerCase()
