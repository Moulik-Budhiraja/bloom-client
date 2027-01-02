// Only the buttons and the timeline can land a little beside the exact time. The group clock, chapters and frame steps can't.
export class Landing {
  private owed = 0
  private last = -Infinity
  constructor(readonly keys: Float64Array) {}

  reset() { this.owed = 0; this.last = -Infinity }

  /** Choose the nearer key frame. When going back it's better to see a little more than miss a line. */
  near(target: number, duration: number, before: number, after = before) {
    if (!this.keys.length || target <= 0 || target >= duration - 5) return target
    let low = 0, high = this.keys.length
    while (low < high) {
      const middle = (low + high) >> 1
      if (this.keys[middle] < target) low = middle + 1
      else high = middle
    }
    const left = this.keys[low - 1], right = this.keys[low]
    const earlier = target - left <= before, later = right - target <= after
    return earlier && (!later || target - left <= right - target) ? left : later ? right : target
  }

  skip(from: number, step: number, duration: number, now: number) {
    const slack = Math.min(4, Math.abs(step) / 5), after = step < 0 ? slack / 2 : slack
    // Carry a short landing into the next press, so holding the key doesn't accumulate an error.
    const target = Math.max(0, Math.min(duration - 0.5, from + step + (now - this.last < 4000 ? this.owed : 0)))
    const place = this.near(target, duration, slack, after)
    this.last = now
    this.owed = target - place
    const next = target + step
    return { place, next: next > 0 && next < duration - 1 ? this.near(next, duration, slack, after) : null }
  }
}
