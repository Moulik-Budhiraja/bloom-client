// Whether a player still moves. A browser's own player can stand still, or stop for good, without saying a word.

/** How long it may stand still before that shows. */
const STILL = 1000
/** How long nothing may arrive before the stream is asked for again. Jellyfin sometimes waits forever for a piece it no longer makes, when Safari asks for two at once. */
export const STUCK = 45_000

export class Pulse {
  private place = -1
  private loaded = -1
  private movedAt = 0
  private heardAt = 0

  reset(now: number) { this.place = -1; this.loaded = -1; this.movedAt = this.heardAt = now }

  look({ time, loaded, isRunning }: { time: number; loaded: number; isRunning: boolean }, now: number): 'moves' | 'still' | 'stuck' {
    if (!isRunning || time !== this.place) { this.place = time; this.movedAt = this.heardAt = now }
    if (loaded !== this.loaded) { this.loaded = loaded; this.heardAt = now }
    return now - this.heardAt > STUCK ? 'stuck' : now - this.movedAt > STILL ? 'still' : 'moves'
  }
}
