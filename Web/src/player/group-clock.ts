// Jellyfin schedules commands in its own UTC. Once measured, keep time from a
// monotonic clock so a change to the device's wall clock can't move the film.
import { date } from '../api/item'

export interface Timestamps { RequestReceptionTime: string; ResponseTransmissionTime: string }

export class GroupClock {
  private origin = Date.now() - performance.now()
  private samples: { delay: number; origin: number; at: number }[] = []

  now() { return this.origin + performance.now() }

  /** Before the first round trip even a rough time from a command beats a mis-set clock. */
  observe(emitted: number | undefined) {
    if (emitted && !this.samples.length) this.origin = emitted - performance.now()
  }

  /** The midpoint of the two server stamps corresponds to the midpoint of our round trip. */
  measure(sent: number, back: number, answer: Timestamps) {
    const received = date(answer.RequestReceptionTime)?.getTime(), replied = date(answer.ResponseTransmissionTime)?.getTime()
    if (!received || !replied || replied < received || back - sent > 2000) return
    const delay = Math.max(0, back - sent - (replied - received))
    const origin = (received + replied - sent - back) / 2
    // Prefer recent, short round trips. A suspended browser may have stopped its clock.
    this.samples = this.samples.filter((one) => back - one.at < 60_000 && Math.abs(one.origin - origin) <= 250 + delay / 2).slice(-7)
    this.samples.push({ delay, origin, at: back })
    const best = this.samples.reduce((a, b) => b.delay <= a.delay ? b : a)
    this.origin = best.origin
    return Math.round(best.delay / 2)
  }
}

/** A waiting decoder can look progressively further behind the group. Only
 * compare moving frames, and don't chase a single late clock reading. */
export class Drift {
  private last = -Infinity
  private position = -Infinity
  private errors: number[] = []
  private jumped = -Infinity
  private threshold = 0.45

  reset() {
    this.last = -Infinity
    this.errors = []
  }

  sample(target: number, position: number, rate: number, now: number): number | 'seek' {
    const moving = now - this.last <= 1000 && position > this.position
    this.last = now
    this.position = position
    if (!moving) { this.errors = []; return 1 }
    this.errors.push(target - position)
    if (this.errors.length < 3) return rate
    const error = [...this.errors].sort((a, b) => a - b)[1], distance = Math.abs(error)
    this.errors.shift()
    // If the seek itself cost time, make up that delay gradually. A second
    // seek to the same moving target would leave us just as far behind.
    if (now - this.jumped < 3000) this.threshold = Math.max(this.threshold, distance + 0.2)
    if (distance < 0.08) this.threshold = 0.45
    if (distance > this.threshold && now - this.jumped >= 3000) {
      this.jumped = now
      this.reset()
      return 'seek'
    }
    if (distance < (rate === 1 ? 0.08 : 0.035)) return 1
    return 1 + Math.sign(error) * 0.01
  }
}
