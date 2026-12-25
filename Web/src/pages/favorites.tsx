import type { Client } from '../api/client'
import type { Item, ItemsResult } from '../api/types'
import { libraryChanged, showsBack } from '../state/app'
import { useLoaded, usePageTitle } from '../state/pages'
import { shapeOf } from '../ui/art'
import { cardWidth, isCompact, metrics } from '../ui/metrics'
import { EmptyMessage, PageTitle } from '../ui/pieces'
import { Row } from '../ui/rows'
import { PageScroll } from '../ui/scroll'
import { watch } from './home'

interface Shelf { name: string; items: Item[] }
const KINDS = [['Movies', 'Movie'], ['Shows', 'Series'], ['Episodes', 'Episode'], ['Collections', 'BoxSet'], ['Videos', 'Video,MusicVideo'], ['Albums', 'MusicAlbum'], ['Artists', ''], ['Songs', 'Audio'], ['Playlists', 'Playlist'], ['Books', 'Book,AudioBook'], ['Photos', 'Photo'], ['Channels', ''], ['People', '']] as const
async function load(from: Client): Promise<Shelf[]> {
  const found = await Promise.all(KINDS.map(async ([name, includeItemTypes]): Promise<Shelf> => {
    const none = () => [] as Item[]
    switch (name) {
      case 'Artists': return { name, items: await from.artists(undefined, false, { isFavorite: true }).then((all) => all.Items, none) }
      case 'Channels': return { name, items: await from.channels(true).catch(none) }
      case 'People': return { name, items: await from.get<ItemsResult>('/Persons', { userId: from.userId, isFavorite: true }).then((all) => all.Items, none) }
      default: return { name, items: (await from.items({ filters: 'IsFavorite', recursive: true, includeItemTypes, sortBy: 'SortName', limit: 200 })).Items }
    }
  }))
  return found.filter((one) => one.items.length)
}
export function FavoritesPage() {
  const { value, failure } = useLoaded<Shelf[]>({ key: 'favorites', fetch: load }), all = metrics.value
  usePageTitle('Favorites')
  return (
    <PageScroll>
      <div class="stack">
        {(!isCompact.value || showsBack.value) && <div class="inset-x"><PageTitle text="Favorites" /></div>}
        {value?.length === 0 ? <div class="inset-x"><EmptyMessage text="Anything you mark with a heart shows up here." /></div> : !value && failure && <div class="inset-x"><EmptyMessage text={failure} button="Try again" onClick={libraryChanged} /></div>}
        {value?.map(({ name, items }) => {
          const shape = name === 'Episodes' || name === 'Videos' ? 'wide' : shapeOf(items[0]), width = name === 'People' ? all.person : cardWidth(shape)
          return <Row key={name} title={name} items={items} width={width} card={(item) => (item.Type === 'Episode' ? watch(item, width) : { item, shape, width, plays: item.Type === 'Video' || item.Type === 'MusicVideo', isFromTop: name === 'People', isNamed: name === 'People', context: () => items })} />
        })}
      </div>
    </PageScroll>
  )
}
