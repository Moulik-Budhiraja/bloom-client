// Has everything ready that goes before the first picture of something, before anyone plays it: what the server says about it, and the first seconds of the film itself.
import type { Client } from '../api/client'
import { resumePosition } from '../api/item'
import type { Item, PlaybackInfo } from '../api/types'
import type { Film } from './film'
import type { Built } from './queue'

/** How long what was looked up holds. The server says when someone's place in it changes. */
const KNOWN_FOR = 900_000
const MOST_KNOWN = 8

/** What a film was opened with. One that was opened for something else is of no use. */
export type Way = ConstructorParameters<typeof Film>[0]
export interface Asked { owner: Client; queue: Promise<Built | null>; /** What plays before it. */ intros: Promise<Item[]> | null; full: Promise<Item | null>; info: Promise<PlaybackInfo | null> }
interface Ready extends Asked { item: Item; /** What the answers depend on besides the item. */ key: string; made: number; opening: Promise<void> | null; film: Film | null; way: Way | null; resolvedQueue?: Built | null; resolvedFull?: Item | null }

interface Ways {
  key: () => string
  ask: (owner: Client, item: Item) => Asked
  /** How the film itself would be opened, or nothing when only the server can play it. */
  way: (owner: Client, item: Item, full: Item | null, info: PlaybackInfo) => Way | null
  open: (way: Way) => Film
}

export class Readiness {
  /** The newest last. At most one of them has its film open, because that takes memory. */
  private all: Ready[] = []
  constructor(private readonly ways: Ways) {}

  private find(owner: Client, item: Item) {
    const key = this.ways.key()
    return this.all.findLast((one) => {
      if (one.owner !== owner || one.item.Id !== item.Id || one.key !== key || Date.now() - one.made >= KNOWN_FOR) return false
      if (!item.UserData) return true
      if (one.item.UserData) return Math.abs(resumePosition(one.item) - resumePosition(item)) < 1
      if (one.resolvedFull !== undefined) return Math.abs(resumePosition(one.resolvedFull ?? one.item) - resumePosition(item)) < 1
      return true
    })
  }
  /** Whether anything is known about it, and whether its film is open. */
  state(owner: Client, item: Item) { const ready = this.find(owner, item); return { isKnown: !!ready, isOpen: !!ready?.film } }

  /** Looks up all that's needed to play something. With `opens` it also reads the first seconds, so that playing it only means showing them. It's done when the first of them are here. */
  prepare(owner: Client, item: Item, opens: boolean): Promise<void> {
    let ready = this.find(owner, item)
    if (!ready) {
      this.forget((one) => one.item.Id === item.Id || Date.now() - one.made >= KNOWN_FOR)
      if (this.all.length >= MOST_KNOWN) { const oldest = this.all.find((one) => !one.opening); this.forget((one) => one === oldest) }
      const made: Ready = ready = { ...this.ways.ask(owner, item), item, key: this.ways.key(), made: Date.now(), opening: null, film: null, way: null }
      made.queue.then((built) => { made.resolvedQueue = built }, () => {})
      made.full.then((detail) => { made.resolvedFull = detail }, () => {})
      this.all.push(made)
      // An answer that never came is asked for again the next time.
      made.info.then((info) => { if (!info) this.forget((one) => one === made) })
    }
    if (!opens) return Promise.resolve()
    return ready.opening ?? this.open(ready)
  }
  private open(ready: Ready): Promise<void> {
    for (const other of this.all) if (other !== ready) this.shut(other)
    const isWanted = () => this.all.includes(ready) && ready.opening === job
    const job: Promise<void> = ready.opening = (async () => {
      const [info, intros] = await Promise.all([ready.info, ready.intros])
      // A trailer goes before the film, so the film itself can wait.
      if (!isWanted() || !info || intros?.length) return
      // Don't let a slow /Items/:id response stall opening the film when the card already carries UserData.
      let full: Item | null = ready.resolvedFull ?? null
      if (ready.resolvedFull === undefined) {
        if (!ready.item.UserData) full = await ready.full
        else full = await Promise.race([ready.full, new Promise<null>((resolve) => setTimeout(() => resolve(null), 60))])
      }
      if (!isWanted()) return
      const way = this.ways.way(ready.owner, ready.item, full, info)
      if (!way) return
      const film = ready.film = this.ways.open(way)
      ready.way = way
      film.on.failed = () => { if (ready.film === film) ready.film = null }
      await film.ready.catch(() => {})
    })()
    return job
  }

  /** What was asked about an item that's played now. */
  known(owner: Client, item: Item): (Asked & { resolvedQueue?: Built | null; resolvedFull?: Item | null }) | undefined { return this.find(owner, item) }
  /** Hands over what's there. It's good for one time, as the server knows each by its own number. */
  take(owner: Client, item: Item): (Asked & { resolvedFull?: Item | null; film: (way: Way) => Film | null; /** Lets go of the film when it wasn't taken. */ drop: () => void }) | undefined {
    const ready = this.find(owner, item)
    if (!ready) return undefined
    this.all.splice(this.all.indexOf(ready), 1)
    return {
      ...ready,
      drop: () => this.shut(ready),
      film: (way) => {
        const { film, way: made } = ready
        ready.film = null
        if (!film || !made) return null
        if (made.url !== way.url || made.sound !== way.sound || made.most !== way.most) { film.close(); return null }
        film.begin(way.start)
        return film
      },
    }
  }

  private shut(ready: Ready) { ready.opening = null; ready.film?.close(); ready.film = null }
  /** Lets go of the film that's open, and keeps what was looked up. */
  close() { for (const one of this.all) this.shut(one) }
  forget(isOld: (one: Pick<Ready, 'item' | 'made'>) => boolean = () => true) { this.all = this.all.filter((one) => { if (!isOld(one)) return true; this.shut(one); return false }) }
}
