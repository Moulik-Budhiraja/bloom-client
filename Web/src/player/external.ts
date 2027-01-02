// Opening an app is a local choice. A remote command or another person's settings must never launch it.
import { signal } from '@preact/signals'
import { isChannel, isProgram, isVideo } from '../api/item'
import type { Item } from '../api/types'
import { client } from '../state/accounts'
import { show } from '../state/app'
import { isIOS, isMac } from '../state/device'
import { read, write } from '../state/storage'
import { sync } from './syncplay'

const links = {
  Infuse: 'infuse://x-callback-url/play?url=',
  IINA: 'iina://weblink?url=',
  VLC: 'vlc-x-callback://x-callback-url/stream?url=',
}
type Player = keyof typeof links | 'Bloom'
export const players: Player[] = isMac ? ['Bloom', 'Infuse', 'IINA'] : isIOS ? ['Bloom', 'Infuse', 'VLC'] : ['Bloom']
export const player = signal(players.find((one) => one === read('externalPlayer')) ?? 'Bloom')
export function choosePlayer(next: Player) { player.value = next; write('externalPlayer', next) }

export function offerExternal(item: Item, source: string | undefined, here: () => void) {
  const name = player.peek(), owner = client.peek()
  if (name === 'Bloom' || !owner?.token || !isVideo(item) || isProgram(item) || isChannel(item) || sync.isActive.peek() || navigator.onLine === false) return false
  const inBloom = { title: 'Play in Bloom', run: () => { if (owner === client.peek()) here() } }
  show(`The link gives ${name} access to your Jellyfin account.`, [
    { title: `Open in ${name}`, run: () => {
      if (owner !== client.peek() || sync.isActive.peek() || navigator.onLine === false) return
      const url = owner.streamUrl(item, false, source ? { Id: source } : undefined)
      show(`If ${name} didn't open, you can watch here.`, [inBloom], 8)
      location.assign(links[name] + encodeURIComponent(url))
    } },
    inBloom, { title: 'Cancel', run: () => {} },
  ])
  return true
}
