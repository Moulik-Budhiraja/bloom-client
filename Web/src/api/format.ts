// Lengths, sizes and dates as words.

export function length(seconds: number): string {
  const minutes = Math.max(1, Math.round(seconds / 60))
  if (minutes < 60) return `${minutes}m`
  return minutes % 60 ? `${Math.floor(minutes / 60)}h ${minutes % 60}m` : `${minutes / 60}h`
}

export function left(seconds: number): string {
  const minutes = Math.max(1, Math.ceil(seconds / 60))
  if (minutes < 60) return `${minutes} min left`
  return minutes % 60 ? `${Math.floor(minutes / 60)} hr ${minutes % 60} min left` : `${minutes / 60} hr left`
}

const two = (n: number) => String(n).padStart(2, '0')
export function clock(seconds: number): string {
  const total = Math.floor(Math.max(0, Number.isFinite(seconds) ? seconds : 0)), hours = Math.floor(total / 3600)
  return hours ? `${hours}:${two(Math.floor(total / 60) % 60)}:${two(total % 60)}` : `${Math.floor(total / 60)}:${two(total % 60)}`
}

const decimals = (n: number, most: number) => n.toLocaleString('en', { maximumFractionDigits: most })
export function bytes(count: number): string {
  for (const [size, unit] of [[1e12, 'TB'], [1e9, 'GB'], [1e6, 'MB'], [1e3, 'KB']] as const) if (count >= size) return `${decimals(count / size, count / size < 100 ? 1 : 0)} ${unit}`
  return `${count} bytes`
}
export const bitrate = (bits: number) => (bits >= 1e6 ? `${decimals(bits / 1e6, 1)} Mbps` : `${Math.round(bits / 1000)} kbps`)

export const time = (date: Date) => date.toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' })
export const day = (date: Date) => date.toLocaleDateString([], { weekday: 'short', month: 'short', day: 'numeric' })
export const longDate = (date: Date, inUtc = true) => date.toLocaleDateString([], { year: 'numeric', month: 'long', day: 'numeric', timeZone: inUtc ? 'UTC' : undefined })
