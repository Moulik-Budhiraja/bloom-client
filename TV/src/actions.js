// Actions shared by title pages and their cards.
import { app, changed, close, open, top, trouble } from './app.js'
import { button, Buttons, h, Menu, Page } from './ui.js'
import { Input } from './pages.js'
import { play } from './player.js'
import { shuffle } from './listen-player.js'

const tell = (words) => open(trouble(words, [button('OK', close)]))
const queues = new WeakMap()

function queue(client) {
  if (!queues.has(client)) queues.set(client, [])
  return queues.get(client)
}

export function queueActions(item, target) {
  const { client } = app, list = queue(client)
  return [
    ['Add to queue', () => { list.push(target); tell(target.Name + ' added to the queue.') }],
    list.length && ['Queue (' + list.length + ')', () => open(new Menu('Queue', '', [
      ['Play queue', () => { const next = list.shift(); if (next) play(next, { queue: list.splice(0) }) }],
      ['Clear queue', () => { list.length = 0 }],
      ...list.map((entry, i) => ['Remove ' + entry.Name, () => list.splice(i, 1)]),
    ], close))],
    item.Type === 'Series' && ['Shuffle', () => playFolder(item, true)],
  ]
}

export async function playFolder(item, random) {
  const { client } = app, page = top(), all = []
  try {
    do {
      const { Items, TotalRecordCount } = await client.items({ parentId: item.Id, recursive: true, includeItemTypes: 'Episode,Movie,Video,MusicVideo', isMissing: false,
        startIndex: all.length, limit: 200, sortBy: 'PremiereDate,ParentIndexNumber,IndexNumber,SortName' })
      if (client !== app.client || top() !== page) return
      all.push(...Items)
      if (!Items.length || all.length >= TotalRecordCount || !TotalRecordCount) break
    } while (true)
    if (!all.length) return tell('Nothing to play.')
    const items = random ? shuffle(all) : all
    play(items[0], { queue: items.slice(1) })
  } catch (e) { if (client === app.client && top() === page) tell(e.message) }
}

export function collectionAction(item) {
  if (!['Movie', 'Series', 'Video', 'Book', 'MusicAlbum'].includes(item.Type) || !app.client.canEditCollections) return null
  return ['Add to collection', async () => {
    const { client } = app, page = top()
    const save = async (id, name) => {
      if (client !== app.client) return
      try {
        await client.post(id ? '/Collections/' + id + '/Items' : '/Collections', undefined, { ids: item.Id, name })
        if (app.client === client) { changed(); if (page === top()) { page.load(); tell('Added to collection.') } }
      } catch (e) { if (page === top()) tell(e.message) }
    }
    const create = () => {
      const form = new Page('middle')
      form.scroll.appendChild(h('h1', '', 'New collection'))
      const input = form.add(new Input('Name', () => {}, () => {
        const value = input.el.value.trim()
        if (value) { close(); save(null, value) }
      }))
      form.add(new Buttons([button('Create', input.done)]))
      open(form)
    }
    try {
      const { Items } = await client.items({ recursive: true, includeItemTypes: 'BoxSet', sortBy: 'SortName' })
      if (page === top() && client === app.client) open(new Menu('Add to collection', item.Name, [['New collection', create], ...Items.map((x) => [x.Name, () => save(x.Id)])], close))
    } catch (e) { if (page === top()) tell(e.message) }
  }]
}
