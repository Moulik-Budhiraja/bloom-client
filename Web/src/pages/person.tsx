import { longDate } from '../api/format'
import { date, title } from '../api/item'
import type { Item } from '../api/types'
import { client } from '../state/accounts'
import { isFavorite, setFavorite } from '../state/app'
import { useLoaded, usePageTitle } from '../state/pages'
import { personRequest } from '../state/requests'
import { lookUp } from '../state/router'
import { pixels, poster } from '../ui/art'
import { LongText } from '../ui/long-text'
import { metrics } from '../ui/metrics'
import { Cover } from '../ui/picture'
import { IconButton, PageTitle } from '../ui/pieces'
import { Row } from '../ui/rows'
import { PageScroll } from '../ui/scroll'
import { watch } from './home'
import { NotThere } from './library'

function life(item: Item): string {
  const born = date(item.PremiereDate), died = date(item.EndDate)
  return !born ? '' : died ? `${longDate(born)} to ${longDate(died)}` : `Born ${longDate(born)}`
}
export function PersonPage({ id }: { id: string }) {
  const { value, failure } = useLoaded(personRequest(id)), item = value?.item ?? lookUp(id), all = metrics.value, owner = client.value, width = all.poster * 1.15
  usePageTitle(item?.Name)
  if (!item) return <NotThere failure={failure} />
  return (
    <PageScroll>
      <div class="stack">
        <div class="person-top inset-x" style={{ gap: all.gap * 1.6 }}>
          {owner && item.ImageTags?.Primary && <span class="picture" style={{ width, height: width * 1.5 }}><Cover item={item} art={poster(item, owner, pixels(width))} position="top" isEager /></span>}
          <div>
            <div class="person-name"><PageTitle text={title(item)} /><IconButton icon={isFavorite(item) ? 'heartFilled' : 'heart'} label="Favorite" size={23} box={48} isOn={isFavorite(item)} onClick={() => setFavorite(!isFavorite(item), item)} /></div>
            {life(item) && <p class="soft">{life(item)}</p>}
            {item.Overview && <LongText text={item.Overview} />}
          </div>
        </div>
        {!!value?.movies.length && <Row title="Movies" items={value.movies} width={all.poster} card={(one) => ({ item: one, shape: 'poster', width: all.poster })} />}
        {!!value?.shows.length && <Row title="Shows" items={value.shows} width={all.poster} card={(one) => ({ item: one, shape: 'poster', width: all.poster })} />}
        {!!value?.episodes.length && <Row title="Episodes" items={value.episodes} width={all.still} card={(one) => watch(one, all.still)} />}
      </div>
    </PageScroll>
  )
}
