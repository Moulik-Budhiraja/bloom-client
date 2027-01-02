import { signal } from '@preact/signals'
import { addLayer, dropLayer } from './router'

/** Open with the picture already on the page, then fetch the full version. */
export const enlarged = signal<{ title: string; preview: string; original: string; spot: HTMLElement } | null>(null)

export function originalArt(url: string) {
  const image = new URL(url, location.origin)
  if (image.hostname === 'image.tmdb.org') image.pathname = image.pathname.replace(/^\/t\/p\/w\d+\//, '/t/p/original/')
  else if (image.pathname.includes('/Images/')) for (const key of ['maxWidth', 'maxHeight', 'fillWidth', 'fillHeight']) image.searchParams.delete(key)
  return image.href
}

export function enlarge(title: string, spot: HTMLElement) {
  if (enlarged.peek()) return
  const image = spot.querySelector<HTMLImageElement>('img:not(.blur)')
  if (!image?.naturalWidth) return
  const preview = image.currentSrc || image.src
  addLayer('enlarged', () => { enlarged.value = null })
  enlarged.value = { title, preview, original: originalArt(preview), spot }
}
export function shrink() {
  if (!enlarged.peek()) return
  enlarged.value = null
  dropLayer('enlarged')
}
