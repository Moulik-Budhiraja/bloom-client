import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { wait } from './setup.mjs'
const { app, close, open, start, top, useAccount } = await import('../src/app.js')
const { Client, TICKS } = await import('../src/api.js')
const { Page } = await import('../src/ui.js')
const { SettingsPage } = await import('../src/settings.js')
const { WrappedPage } = await import('../src/wrapped.js')
const { hours, songQuiz } = await import('../src/wrapped/slides.js')

const account = { base: 'http://server', user: 'one', token: 'a', userName: 'Jo', version: '12.1.0' }
const until = async (ready) => { for (let i = 0; i < 200 && !ready(); i++) await wait(5); assert.ok(ready()) }
function begin(t) {
  const real = globalThis.fetch
  globalThis.fetch = async () => ({ ok: true, text: async () => JSON.stringify({ Items: [], TotalRecordCount: 0 }), json: async () => ({ Items: [], TotalRecordCount: 0 }) })
  useAccount(account)
  start(new Page())
  t.after(() => { start(new Page()); useAccount(null); globalThis.fetch = real })
}

test('the remote opens Wrapped in December and it can finish after New Year', async (t) => {
  begin(t)
  t.mock.timers.enable({ apis: ['Date'], now: new Date(2026, 11, 31, 23, 59, 59).getTime() })
  const settings = open(new SettingsPage())
  settings.key('up')
  while (settings.tab !== 'Account') settings.key('right')
  for (let i = 0; i < settings.lines.length && settings.line.el.firstChild.children[0]?.words !== 'Wrapped'; i++) settings.key('down')
  const wrapped = settings.line
  settings.key('ok')
  await until(() => top() !== settings)
  const page = top(), { story } = page
  assert.ok(page instanceof WrappedPage)
  assert.equal(story.host.name, 'Jo')
  // It fills the screen, though it's made before it's on it.
  assert.deepEqual([story.W, story.H, story.u], [1280, 720, 1.5])
  // Whoever has watched nothing yet gets a way back.
  await until(() => story.stage.choices)
  t.mock.timers.tick(1000)
  assert.ok(!story.isGone)
  page.key('ok')
  assert.equal(top(), settings)
  assert.ok(!settings.lines.includes(wrapped))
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
test('the remote’s Play and Pause do what they say, and one button for both takes turns', async (t) => {
  begin(t)
  const page = open(new WrappedPage()), { story } = page, did = []
  t.after(close)
  await until(() => story.stage.choices)
  story.enter({ ...hours({ seconds: 9 * 3600, longest: null }), silent: true })
  for (const key of ['play', 'pause', 'pause', 'play', 'playpause', 'playpause']) { page.plays(key); did.push(story.isPaused) }
  assert.deepEqual(did, [false, true, true, false, true, false])
})
test('big words fit their place while they count, when they come late, and after the screen was turned', async (t) => {
  begin(t)
  const all = (el) => [el, ...el.children.flatMap(all)], find = (el, name) => all(el).filter((x) => String(x.className).split(' ').includes(name)), letters = (el) => all(el).reduce((n, x) => n + (typeof x.words === 'string' ? x.words.length : 0), 0)
  const kind = Object.getPrototypeOf(document.createElement('div')), { innerWidth } = window
  Object.defineProperty(kind, 'scrollWidth', { configurable: true, get() { return letters(this) * parseFloat(this.style.fontSize) * 0.4 } })
  t.after(() => { delete kind.scrollWidth; window.innerWidth = innerWidth; close() })
  const { story } = open(new WrappedPage())
  await until(() => story.stage.choices)
  const number = () => find(find(story.layer, 'w-counting')[0], 'w-cutout')[0], size = () => Math.round(parseFloat(number().style.fontSize))
  story.enter({ ...hours({ seconds: 12345 * 3600, longest: null }), silent: true })
  const first = size(), draw = (ms) => story.stageOf.steps.forEach((run) => run(ms))
  assert.ok(first > 100 && first < 350, String(first))
  draw(700)
  assert.ok(letters(number()) > 0)
  assert.equal(size(), first)
  draw(9000)
  assert.equal(size(), first)
  window.innerWidth = 1440
  story.resized()
  assert.ok(size() > 100, String(size()))
  const item = (Id) => ({ Id, Name: Id, Type: 'Movie', ImageTags: { Primary: 'p' } }), quiz = songQuiz(item('right'), [item('one'), item('two')], { song: { name: 'A song with a name that goes on and on and on for much longer', by: 'Someone' } })
  const name = () => find(story.layer, 'w-cutout').find((x) => letters(x) > 40)
  story.enter(quiz)
  story.clock = quiz.ms - 4400
  story.frame(story.last || 0)
  assert.ok(parseFloat(name().style.fontSize) < 50)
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
