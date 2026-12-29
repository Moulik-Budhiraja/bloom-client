import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { wait } from './setup.mjs'
const { app, close, open, start, top, useAccount } = await import('../src/app.js')
const { Client, TICKS } = await import('../src/api.js')
const { Page } = await import('../src/ui.js')
const { SettingsPage } = await import('../src/settings.js')
const { WrappedPage } = await import('../src/wrapped.js')
const { songQuiz } = await import('../src/wrapped/slides.js')

const account = { base: 'http://server', user: 'one', token: 'a', userName: 'Jo', version: '12.1.0' }
const until = async (ready) => { for (let i = 0; i < 200 && !ready(); i++) await wait(5); assert.ok(ready()) }
function begin(t) {
  const real = globalThis.fetch
  globalThis.fetch = async () => ({ ok: true, text: async () => JSON.stringify({ Items: [], TotalRecordCount: 0 }), json: async () => ({ Items: [], TotalRecordCount: 0 }) })
  useAccount(account)
  start(new Page())
  t.after(() => { start(new Page()); useAccount(null); globalThis.fetch = real })
}

test('the remote opens Wrapped from Account, and Back ends it', async (t) => {
  begin(t)
  const settings = open(new SettingsPage())
  settings.key('up')
  while (settings.tab !== 'Account') settings.key('right')
  settings.key('down')
  settings.key('ok')
  await until(() => top() !== settings)
  const page = top(), { story } = page
  assert.ok(page instanceof WrappedPage)
  assert.equal(story.host.name, 'Jo')
  // It fills the screen, though it's made before it's on it.
  assert.deepEqual([story.W, story.H, story.u], [1280, 720, 1.5])
  // Whoever has watched nothing yet gets a way back.
  await until(() => story.stage.choices)
  assert.ok(!story.isGone)
  page.key('ok')
  assert.equal(top(), settings)
  assert.ok(story.isGone)
})
test('what another device starts here comes first, and the show waits', (t) => {
  begin(t)
  const page = open(new WrappedPage()), did = []
  page.story.sleep = () => did.push('sleep')
  page.story.wake = () => did.push('wake')
  page.covered()
  page.shown(false)
  assert.deepEqual(did, ['sleep', 'wake'])
  close()
})
test('a question nobody answers goes on by itself, even if it had to be drawn anew', async (t) => {
  begin(t)
  const { story } = open(new WrappedPage()), item = (Id) => ({ Id, Name: Id, Type: 'Movie', ImageTags: { Primary: 'p' } }), { innerWidth } = window
  await until(() => story.stage.choices)
  const quiz = songQuiz(item('right'), [item('one'), item('two')], { song: { name: 'Song', by: 'Someone' } })
  story.enter(quiz)
  t.after(() => { window.innerWidth = innerWidth; close() })
  window.innerWidth = 1440
  const { stageOf } = story
  story.resized()
  assert.notEqual(story.stageOf, stageOf)
  assert.equal(quiz.answer, undefined)
  story.clock = quiz.ms - 4400
  story.frame(story.last || 0)
  assert.equal(quiz.answer.Name, 'right')
})
test('everything it asks for is asked in the name of the account', async (t) => {
  begin(t)
  const asked = []
  globalThis.fetch = async (url, { headers }) => { if (!url.includes('/DisplayPreferences/')) asked.push([url, headers.Authorization]); return { ok: !url.includes('gone'), status: 404, json: async () => ({ Items: [] }), text: async () => '' } }
  const { host } = open(new WrappedPage()).story
  asked.length = 0
  await host.fetch('/Items', { userId: 'one' })
  assert.deepEqual(asked, [['http://server/Items?userId=one', 'MediaBrowser Token="a"']])
  await assert.rejects(host.fetch('/gone'))
  assert.equal(host.picture('/Items/x/Images/Primary', { tag: 't' }), 'http://server/Items/x/Images/Primary?tag=t')
  close()
})
test('its styles and those of the TV leave each other alone', () => {
  const classes = (path) => new Set(Array.from(readFileSync(new URL(path, import.meta.url), 'utf8').replace(/\/\*[^]*?\*\//g, '').replace(/\{[^{}]*\}/g, '{}').matchAll(/\.([a-zA-Z][\w-]*)/g), (one) => one[1]))
  const mine = classes('../src/wrapped/wrapped.css'), all = classes('../app/style.css')
  assert.ok(mine.size > 40)
  assert.deepEqual([...mine].filter((name) => all.has(name)), [])
})
