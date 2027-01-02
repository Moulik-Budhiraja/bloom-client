// Use the viewer's local calendar, just like the watch history.
export function isWrappedSeason(now = new Date()) {
  return now.getMonth() === 11
}

// Only while a menu that lists Wrapped is on screen. A sleeping TV can miss midnight.
export function watchWrappedSeason(onChange) {
  let showing = isWrappedSeason(), timer
  function check() {
    clearTimeout(timer)
    const now = new Date(), next = new Date(now)
    next.setHours(24, 0, 0, 0)
    timer = setTimeout(check, next.getTime() - now.getTime())
    if (showing !== isWrappedSeason(now)) {
      showing = isWrappedSeason(now)
      onChange(showing)
    }
  }
  check()
  document.addEventListener('visibilitychange', check)
  window.addEventListener('focus', check)
  return () => {
    clearTimeout(timer)
    document.removeEventListener('visibilitychange', check)
    window.removeEventListener('focus', check)
  }
}
