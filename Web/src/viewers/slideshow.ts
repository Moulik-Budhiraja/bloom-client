/** Hold the current picture until the next one is ready. After a miss try it again first,
 * then look further ahead. This way an outage doesn't send the slideshow racing ahead. */
export async function nextSlide(place: number, count: number, load: (index: number) => Promise<boolean>, signal: AbortSignal, stay = 5000) {
  const end = performance.now() + stay
  const wait = (ms: number) => new Promise<void>((resolve) => {
    function finish() { clearTimeout(timer); signal.removeEventListener('abort', finish); resolve() }
    const timer = setTimeout(finish, ms)
    signal.addEventListener('abort', finish)
  })
  for (let reach = 1; count > 1 && !signal.aborted; reach = Math.min(reach + 1, 20, count - 1)) {
    for (let step = 1; step <= reach && !signal.aborted; step++) {
      const next = (place + step) % count
      if (await load(next)) {
        const left = end - performance.now()
        if (!signal.aborted && left > 0) await wait(left)
        return signal.aborted ? null : next
      }
    }
    if (!signal.aborted) await wait(stay)
  }
  return null
}
