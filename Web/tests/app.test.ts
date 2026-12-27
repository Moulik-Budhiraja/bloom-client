import { current, entries, own, serve, tell, wait, type Asked } from './setup'
import assert from 'node:assert/strict'
import { after, test } from 'node:test'
import type { Item } from '../src/api/types'
import { playback } from '../src/player/playback'
import { sync } from '../src/player/syncplay'
import * as accounts from '../src/state/accounts'
import { actionsFor, addAccount, ask, book, closePhoto, isFavorite, isPlayed, leaveSignIn, notice, photo, play, playAll, setFavorite, setPlayed, show as say, startApp, userData, withdrawing } from '../src/state/app'
import { memoryOf, open, page, remember, route, startRouter } from '../src/state/router'

class Line {
  static OPEN = 1
  static all: Line[] = []
  readyState = 0
  onopen?: () => void; onclose?: () => void; onmessage?: (event: { data: string }) => void
  constructor() { Line.all.push(this); setTimeout(() => { this.readyState = 1; this.onopen?.() }) }
  send() {}
  say(MessageType: string, Data?: unknown) { this.onmessage?.({ data: JSON.stringify({ MessageType, Data }) }) }
  close() { this.readyState = 3; setTimeout(() => this.onclose?.()) }
}
globalThis.WebSocket = Line as never
const until = async (isSo: () => unknown) => { for (let i = 0; i < 500 && !isSo(); i++) await wait(10); assert.ok(isSo(), `it never came to ${isSo}`) }

const show: Item = { Id: 'show', Type: 'Series', Name: 'Show', IsFolder: true, UserData: { Played: false, UnplayedItemCount: 2 } }
let album: Item[] = [], asked: Asked[] = [], isRefusing = false, isAway = false
const song: Item = { Id: 'heard', Type: 'Audio', UserData: { IsFavorite: false } }
asked = serve(({ path, query, method }) => {
  if (isAway) return new Response(null, { status: 503 })
  if (isRefusing && path.includes('/UserPlayedItems/')) return new Response(null, { status: 500 })
  if (path === '/Users/Me') return { Id: 'ada', Name: 'Ada', Policy: {} }
  if (method !== 'GET') return new Response(null, { status: 204 })
  if (path !== '/Items') return { Items: [] }
  if (query.get('ids')) return { Items: [show, song].filter((one) => query.get('ids')!.split(',').includes(one.Id)) }
  return { Items: query.get('parentId') === 'album' ? album : [] }
})
// She was here before the page was loaded again.
own.set('bloom.pages', 'ada')
entries[0].hash = '#/favorites'
startRouter()
startApp()
accounts.add({ User: { Id: 'ada', Name: 'Ada' }, AccessToken: 'token-a' } as never)
after(() => { playback.stop(); accounts.showSignIn() })

test('someone who loads the page again is still where they were', () => {
  assert.deepEqual(route.value, { page: 'favorites' })
})
test("someone else's marks in another tab aren't this person's", async () => {
  await until(() => Line.all[0]?.readyState === 1)
  Line.all[0].say('UserDataChanged', { UserId: 'leo', UserDataList: [{ ItemId: 'film', Played: true }] })
  assert.equal('film' in userData.value, false)
  Line.all[0].say('UserDataChanged', { UserId: 'ada', UserDataList: [{ ItemId: 'film', Played: true }] })
  assert.equal(userData.value.film.Played, true)
})
test("a show isn't watched anymore once one of its episodes isn't", async () => {
  const episode: Item = { Id: 'last', Type: 'Episode', SeriesId: 'show', UserData: { Played: true } }
  await setPlayed(true, show)
  assert.equal(isPlayed(show), true)
  show.UserData = { Played: true, UnplayedItemCount: 0 }
  await wait(600)
  assert.equal(isPlayed(show), true)
  await setPlayed(false, episode)
  show.UserData = { Played: false, UnplayedItemCount: 1 }
  await until(() => !isPlayed(show))
  assert.equal(isPlayed(episode), false)
})
test('pictures and books open in their viewers when Play is pressed for them', async () => {
  const sea: Item = { Id: 'sea', Type: 'Photo' }, hill: Item = { Id: 'hill', Type: 'Photo' }, novel: Item = { Id: 'novel', Type: 'Book' }, song: Item = { Id: 'song', Type: 'Audio' }
  playAll([sea, hill])
  assert.deepEqual([photo.value?.items.map((one) => one.Id), photo.value?.index, playback.isActive.value], [['sea', 'hill'], 0, false])
  closePhoto()
  await wait(20)
  album = [hill, sea]
  play({ Id: 'album', Type: 'PhotoAlbum', IsFolder: true })
  await until(() => photo.value)
  assert.deepEqual(photo.value?.items.map((one) => one.Id), ['hill', 'sea'])
  closePhoto()
  await wait(20)
  // Among other things they're left out.
  playAll([novel, song, sea], 1)
  await wait(20)
  assert.deepEqual([playback.queue.value.map((one) => one.item.Id), playback.index.value], [['song'], 0])
  playback.stop()
  playAll([novel])
  assert.equal(book.value?.Id, 'novel')
})
test("a server that's away isn't the same as nothing to play", async () => {
  const said = async (run: () => void) => { say(''); run(); await until(() => notice.value?.text); return notice.value!.text }
  const set: Item = { Id: 'set', Type: 'BoxSet', IsFolder: true }, act = (title: string) => () => { actionsFor(set).find((one) => one.title === title)!.run!() }
  album = []
  for (const run of [() => play(set), act('Add to queue')]) assert.equal(await said(run), "There's nothing to play here.")
  isAway = true
  try { for (const run of [() => play(set), act('Add to queue')]) assert.equal(await said(run), "Can't reach the server.") } finally { isAway = false }
})
test('what someone marked stays after a while without a connection', async () => {
  await setFavorite(true, song)
  // The server can't say yet, and then it does.
  isAway = true
  tell('online')
  await wait(600)
  assert.equal(isFavorite(song), true)
  isAway = false
  const saved: Item = { ...song }
  song.UserData = { IsFavorite: true, PlayCount: 3 }
  tell('online')
  await until(() => userData.value.heard?.PlayCount === 3)
  assert.equal(isFavorite(saved), true)
  // Taken away on another device in the meantime.
  song.UserData = { IsFavorite: false }
  tell('online')
  await until(() => !isFavorite(saved))
})
test('Back from "Add account" goes back one step', async () => {
  open({ page: 'favorites' })
  await wait(20)
  open({ page: 'settings' })
  await wait(20)
  addAccount()
  await wait(20)
  assert.equal(accounts.client.value, null)
  leaveSignIn()
  await wait(40)
  assert.equal(accounts.current.value?.userId, 'ada')
  assert.deepEqual([route.value, entries[current].hash, entries[current].state.layer], [{ page: 'settings' }, '#/settings', 0])
})
test('a connection that comes back brings its group back', async () => {
  await until(() => Line.all.at(-1)!.readyState === 1)
  const line = Line.all.at(-1)!
  await wait(20)
  line.say('SyncPlayGroupUpdate', { Type: 'GroupJoined', Data: { GroupId: 'group', GroupName: 'Group', Participants: ['Ada', 'Leo'] } })
  assert.equal(sync.isActive.value, true)
  line.close()
  await until(() => asked.some((one) => one.path === '/SyncPlay/Join'))
  assert.deepEqual(asked.filter((one) => one.path === '/SyncPlay/Join').map((one) => one.body), [{ GroupId: 'group' }])
})
test('someone who signs in anew is still in their group', async () => {
  const lines = Line.all.length, before = asked.filter((one) => one.path === '/SyncPlay/Join').length
  Line.all.at(-1)!.say('SyncPlayGroupUpdate', { Type: 'GroupJoined', Data: { GroupId: 'group', GroupName: 'Group', Participants: ['Ada', 'Leo'] } })
  accounts.add({ User: { Id: 'ada', Name: 'Ada' }, AccessToken: 'token-b' } as never)
  await until(() => asked.filter((one) => one.path === '/SyncPlay/Join').length > before)
  assert.deepEqual([Line.all.length, sync.isActive.value], [lines + 1, true])
  assert.match(asked.findLast((one) => one.path === '/SyncPlay/Join')!.headers.Authorization, /token-b/)
  sync.reset()
})
test("the last person's page isn't there for a moment when someone else comes in", async () => {
  open({ page: 'search' })
  await wait(20)
  const { key } = page.value
  remember(key, { words: 'secret' })
  accounts.add({ User: { Id: 'leo', Name: 'Leo' }, AccessToken: 'token-l' } as never)
  assert.deepEqual([route.value, memoryOf(key)], [{ page: 'home' }, {}])
  addAccount()
  await wait(20)
  accounts.add({ User: { Id: 'ada', Name: 'Ada' }, AccessToken: 'token-a' } as never)
  assert.deepEqual(route.value, { page: 'home' })
  await wait(40)
  assert.deepEqual([entries[current].hash, entries[current].state.layer], ['#/', 0])
})
test("an Undo or a question doesn't outlast the person it was for", async () => {
  const leo = { User: { Id: 'leo', Name: 'Leo' }, AccessToken: 'token-l' } as never, ada = { User: { Id: 'ada', Name: 'Ada' }, AccessToken: 'token-a' } as never
  const film: Item = { Id: 'film', Type: 'Movie', UserData: { PlaybackPositionTicks: 500 } }, places = () => asked.filter((one) => one.path === '/UserItems/film/UserData').map((one) => [one.headers.Authorization.includes('token-a'), one.body.PlaybackPositionTicks])
  withdrawing(film, 'Continue watching')[0].run!()
  const [undo] = notice.value!.answers, said = () => notice.value?.text ?? null
  assert.equal(undo.title, 'Undo')
  accounts.add(leo)
  assert.equal(said(), null)
  // Someone who was quicker still changes only their own.
  undo.run()
  await wait(20)
  assert.deepEqual(places(), [[true, 0], [true, 500]])
  ask('New playlist', 'Name', () => {})
  accounts.showSignIn()
  assert.equal(said(), null)
  // A message that only says something stays.
  accounts.add(ada)
  say('Your sign-in has expired.')
  accounts.expire()
  assert.equal(said(), 'Your sign-in has expired.')
})
test("what one person couldn't save doesn't end up with the next one", async () => {
  accounts.add({ User: { Id: 'ada', Name: 'Ada' }, AccessToken: 'token-a' } as never)
  isRefusing = true
  const saving = setPlayed(true, { Id: 'film', Type: 'Movie', UserData: { Played: false, PlaybackPositionTicks: 500 } })
  accounts.add({ User: { Id: 'leo', Name: 'Leo' }, AccessToken: 'token-l' } as never)
  await saving
  isRefusing = false
  assert.equal('film' in userData.value, false)
})
