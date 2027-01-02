import { tell } from './setup'
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { selection } from '../src/state/app'
import { onEscape, startKeys, takeKeys } from '../src/ui/keys'

Object.assign(globalThis, { HTMLElement: class {}, Element: class {} })
startKeys()

test('Escape closes overlays and selection before the most recently opened part of a page', () => {
  const escape = () => {
    let stopped = false
    tell('keydown', { key: 'Escape', preventDefault() { stopped = true } })
    return stopped
  }
  const closed: string[] = []
  const filters = onEscape(() => closed.push('filters'))
  const more = onEscape(() => closed.push('more'))
  selection.value = [{ Id: 'one' }]
  const dismiss = takeKeys(() => { closed.push('dialog'); return true })
  assert.ok(escape())
  dismiss()
  assert.equal(selection.value.length, 1)
  assert.ok(escape())
  assert.equal(selection.value.length, 0)
  assert.ok(escape())
  more()
  assert.ok(escape())
  filters()
  assert.deepEqual(closed, ['dialog', 'more', 'filters'])
  assert.equal(escape(), false)
})

test('only the installed web app takes over browser shortcuts, and it leaves text editing alone', async () => {
  const { Client } = await import('../src/api/client')
  const { client } = await import('../src/state/accounts')
  const { route, parse, hashOf } = await import('../src/state/router')
  const original = globalThis.matchMedia
  class Field { type = 'search' }
  Object.assign(globalThis, { HTMLElement: Field, HTMLInputElement: Field })
  client.value = new Client('token', 'me')
  const command = (key: string, target?: Field) => {
    let stopped = false
    tell('keydown', { key, metaKey: true, target, preventDefault() { stopped = true } })
    return stopped
  }
  try {
    assert.equal(command('f'), false)
    assert.equal(command('2'), false)
    Object.assign(globalThis, { matchMedia: (query: string) => ({ matches: query === '(display-mode: standalone)' }) })
    assert.equal(command('ArrowLeft', new Field()), false)
    assert.equal(command('f'), true)
    await Promise.resolve()
    assert.deepEqual(route.peek(), { page: 'search', focus: true })
    assert.deepEqual(parse(hashOf({ page: 'settings', account: true })), { page: 'settings', account: true })
  } finally { client.value = null; globalThis.matchMedia = original }
})
