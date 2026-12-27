import { libraryChanged, showsBack } from '../state/app'
import { useLoaded, usePageTitle } from '../state/pages'
import { favoritesRequest } from '../state/requests'
import { shapeOf } from '../ui/art'
import { cardWidth, isCompact, metrics } from '../ui/metrics'
import { EmptyMessage, PageTitle } from '../ui/pieces'
import { Row } from '../ui/rows'
import { PageScroll } from '../ui/scroll'
import { watch } from './home'

export function FavoritesPage() {
  const { value, failure } = useLoaded(favoritesRequest), all = metrics.value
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
