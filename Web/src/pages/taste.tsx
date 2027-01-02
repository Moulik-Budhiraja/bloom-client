import { useEffect, useState } from 'preact/hooks'
import { listed } from '../api/listing'
import type { Item } from '../api/types'
import { client } from '../state/accounts'
import { go, notice, open } from '../state/app'
import { revision, useIsActive, usePageTitle } from '../state/pages'
import { latestRequest, seerrUser } from '../state/seerr'
import { categoryId, isTaste, keyOf, likes, tasteRevision, tasteTiles, vote, type Category } from '../state/taste'
import { choices } from '../state/taste-feedback'
import type { Facts, Interest } from '../state/tasteRanking.js'
import type { CardProps } from '../ui/card'
import { metrics } from '../ui/metrics'
import { EmptyMessage, IconButton, PageTitle, RowTitle, Spinner } from '../ui/pieces'
import { CardGrid, Row, RowLink } from '../ui/rows'
import { PageScroll } from '../ui/scroll'
import '../styles/taste.css'

export function TasteButtons({ category }: { category: Category }) {
  if (!isTaste(category)) return null
  const value = likes(category)
  return (
    <div class="thumbs">
      <IconButton icon="thumbsUp" label="More like this" size={20} box={44} isOn={value === true} onClick={() => vote(category, value === true ? null : true)} />
      <IconButton icon="thumbsDown" label="Not for me" size={20} box={44} isOn={value === false} onClick={() => vote(category, value === false ? null : false)} />
    </div>
  )
}

interface Tile extends Item { category: Category; about: string }
/** A different still for each interest where possible. Keep using Jellyfin's own art without Seerr. */
function cards(interests: Interest[], facts: Facts): Tile[] {
  const used = new Set<string>(), list = new Intl.ListFormat('en-GB')
  return interests.slice(0, 60).map(({ category, examples }) => {
    const tile: Tile = { Id: 'taste/' + categoryId(category), Type: 'Taste', Name: category.name, category, about: '' }
    const names = examples.map((one) => {
      const info = facts.get(keyOf(one))
      return (one.Name || info?.title || info?.name || '').split(/:| – | - | & /)[0].trim()
    }).filter(Boolean)
    tile.about = list.format(new Set(names))
    if (category.kind === 'person') tile.Seerr = { id: 0, profilePath: category.picture }
    else {
      const pictures = examples.map((item) => ({ item, backdropPath: facts.get(keyOf(item))?.backdropPath })).filter(({ item, backdropPath }) => backdropPath || item.BackdropImageTags?.length || item.ImageTags?.Primary)
      const chosen = pictures.find(({ item }) => !used.has(item.Id)) ?? pictures[0]
      if (chosen) {
        const { item, backdropPath } = chosen
        used.add(item.Id)
        if (backdropPath) tile.Seerr = { id: 0, backdropPath }
        else {
          tile.ParentBackdropItemId = item.Id
          tile.ParentBackdropImageTags = item.BackdropImageTags
          tile.ParentPrimaryImageItemId = item.Id
          tile.ParentPrimaryImageTag = item.ImageTags?.Primary
        }
      }
    }
    return tile
  })
}

function useTiles() {
  const owner = client.value, active = useIsActive(), [tiles, setTiles] = useState<Tile[]>(), [loading, setLoading] = useState(true)
  useEffect(() => {
    if (!owner || !active) return
    let left = false
    setLoading(true)
    tasteTiles(owner, (found, facts) => setTiles(cards(found, facts)), () => !left).finally(() => { if (!left) setLoading(false) })
    return () => { left = true }
  }, [owner, active, revision.value, tasteRevision.value, latestRequest.value, seerrUser.value?.id])
  return { tiles: tiles ?? [], loading }
}

function show(category: Category) {
  if (category.kind === 'person' && seerrUser.peek()) {
    const person = listed({ id: Number(category.key), name: category.name, profilePath: category.picture, mediaType: 'person' })
    if (person) return open(person)
  }
  go({ page: 'category', category })
}
function card(item: Tile): CardProps {
  const person = item.category.kind === 'person'
  return { item, shape: person ? 'poster' : 'wide', subtitle: item.about, isNamed: true, hasMenu: false, isFromTop: person, action: () => show(item.category) }
}

export function TasteRow() {
  const tiles = useTiles().tiles.filter((one) => one.category.kind !== 'person' && (one.Seerr?.backdropPath || one.ParentBackdropImageTags?.length || one.ParentPrimaryImageTag)).slice(0, 16)
  const more = () => go({ page: 'taste' })
  return tiles.length ? <Row items={tiles} more={more} width={metrics.value.still} title={<RowLink text="Your taste" href="#/taste" onClick={more} />} card={card} /> : null
}

const groups = [['Themes', 'theme'], ['Genres', 'genre'], ['People', 'person'], ['Studios', 'studio'], ['Decades and languages', 'decade', 'language']]
export function TastePage() {
  usePageTitle('Your taste')
  const { tiles, loading } = useTiles(), disliked = choices().disliked.filter(isTaste)
  return (
    <PageScroll>
      <div class="taste-page stack inset-x">
        <PageTitle text="Your taste" />
        {!tiles.length && !disliked.length && (loading ? <div class="taste-loading"><Spinner /></div> : <EmptyMessage text="What you like shows up here once you've watched a few films and shows." />)}
        {groups.map(([name, ...kinds]) => {
          const items = tiles.filter((tile) => kinds.includes(tile.category.kind)), people = name === 'People'
          return items.length ? (
            <section class="taste-group" key={name}>
              <RowTitle text={name} />
              <CardGrid count={items.length} width={people ? metrics.value.person : metrics.value.still} shape={people ? 'poster' : 'wide'} card={(i) => card(items[i])} />
            </section>
          ) : null
        })}
        {!!disliked.length && <section class={notice.value?.answers.length ? 'with-notice' : ''}>
          <RowTitle text="Not for me" />
          {disliked.map((one) => (
            <div class="disliked" key={categoryId(one)}>
              <button type="button" onClick={() => show(one)}>{one.name}</button>
              <IconButton icon="close" label={`Allow ${one.name} again`} size={14} onClick={() => vote(one, null)} />
            </div>
          ))}
        </section>}
      </div>
    </PageScroll>
  )
}
