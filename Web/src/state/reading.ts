// Where each person is in each book, from 0 to 1. It's kept in this browser only, so signing out leaves it for the next time.
import { signal } from '@preact/signals'
import type { Item } from '../api/types'
import { accountKey, current } from './accounts'
import { dataOf } from './app'
import { read, write } from './storage'

/** Goes up whenever a place is written down, so that pages which show one are drawn again. */
const saved = signal(0)
const key = (item: Item) => `place/${accountKey(current.value)}/${item.Id}`
/** What the book viewer wrote down last: how far along, and the exact spot in whatever way the kind of book has. */
export interface Place { share: number; spot?: string }
export const placeIn = (item: Item) => read<Place>(key(item))
export const savedPlace = (item: Item) => { saved.value; return placeIn(item)?.share ?? (dataOf(item)?.PlayedPercentage ?? 0) / 100 }
export const savePlace = (item: Item, place: Place) => { write(key(item), place); saved.value = saved.peek() + 1 }
