import { isPlayableFolder, title } from '../api/item'
import { client } from '../state/accounts'
import { canEditCollections, libraryChanged, play, playAll, show, type Action } from '../state/app'
import { useLoaded, usePageTitle } from '../state/pages'
import { collectionRequest } from '../state/requests'
import { lookUp } from '../state/router'
import type { Item } from '../api/types'
import { ActionLine } from '../ui/action-line'
import { reachingPlay } from '../ui/card'
import { metrics } from '../ui/metrics'
import { EmptyMessage, PageTitle, TextOption } from '../ui/pieces'
import { CardGrid } from '../ui/rows'
import { PageScroll } from '../ui/scroll'

/** Films and shows that belong together. */
export function CollectionPage({ id }: { id: string }) {
  const { value, failure, edit } = useLoaded(collectionRequest(id)), known = value?.item ?? lookUp(id), items = value?.items ?? [], { nav, isCompact, poster } = metrics.value
  usePageTitle(known?.Name)
  const remove = (item: Item) => {
    edit((old) => ({ ...old, items: old.items.filter((one) => one.Id !== item.Id) }))
    client.value?.removeFromCollection(id, [item.Id]).catch(() => { show("The server didn't remove that."); libraryChanged() })
  }
  const extra = (item: Item): Action[] => (canEditCollections.value ? [{ title: 'Remove from this collection', run: () => remove(item) }] : [])
  return (
    <PageScroll>
      <div class="inset-x">
        <div class="set-top">
          <div class="set-line">
            <PageTitle text={known ? title(known) : ''} />
            {items.length > 0 && known && (() => {
              const flat = items.every((one) => !one.IsFolder && !isPlayableFolder(one))
              return (
                <div class="tools">
                  <TextOption title="Play all" size={nav} {...reachingPlay(items[0])} onClick={() => (flat ? playAll(items) : play(value!.item))} />
                  <TextOption title="Shuffle" size={nav} onClick={() => (flat ? playAll(items, 0, true) : play(value!.item, { shuffled: true }))} />
                  <ActionLine item={value!.item} skips={['Play', 'Resume', 'Shuffle']} opensLeft={!isCompact} textSize={nav} size={20} box={38} />
                </div>
              )
            })()}
          </div>
          {value?.item.Overview && <p class="set-overview selectable">{value.item.Overview}</p>}
          {value && !items.length ? <EmptyMessage text="There's nothing in this collection yet." /> : !value && failure && <EmptyMessage text={failure} button="Try again" onClick={libraryChanged} />}
        </div>
        {items.length > 0 && <CardGrid count={items.length} width={poster} shape="poster" card={(i) => ({ item: items[i], shape: 'poster', extra: extra(items[i]) })} />}
      </div>
    </PageScroll>
  )
}
