import './setup'
import assert from 'node:assert/strict'
import { test } from 'node:test'
import { until } from './setup'
import { inTurn, whenSeen } from '../src/ui/in-turn'

const at = (top: number, height = 200) => ({ getBoundingClientRect: () => ({ top, bottom: top + height }) }) as Element

test('what is needed soon has its turn first, and what is gone has none', async () => {
  const ran: string[] = []
  inTurn(() => ran.push('later'))
  const leave = inTurn(() => ran.push('gone'))
  inTurn(() => ran.push('soon'), true)
  leave()
  assert.deepEqual(ran, [])
  await until(() => ran.length > 1)
  assert.deepEqual(ran, ['soon', 'later'])
})
test('only what is on the screen is told so, and before anything is drawn', async () => {
  const seen: string[] = []
  whenSeen(at(100), () => seen.push('top'))
  whenSeen(at(850), () => seen.push('edge'))
  whenSeen(at(900), () => seen.push('below'))
  whenSeen(at(-200), () => seen.push('above'))
  whenSeen(at(-100), () => seen.push('partly'))
  whenSeen(at(300), () => seen.push('gone'))()
  await Promise.resolve()
  assert.deepEqual(seen, ['top', 'edge', 'partly'])
})
