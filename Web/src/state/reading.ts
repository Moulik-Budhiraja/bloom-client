// Where someone is in each book, from 0 to 1. It's kept in this browser, like the last page of a paper book.
import type { Item } from '../api/types'
import { dataOf } from './app'
import { read, write } from './storage'

const key = (item: Item) => `place/${item.Id}`
/** What the book viewer wrote down last: how far along, and the exact spot in whatever way the kind of book has. */
export interface Place { share: number; spot?: string }
export const placeIn = (item: Item) => read<Place>(key(item))
export const savedPlace = (item: Item) => placeIn(item)?.share ?? (dataOf(item)?.PlayedPercentage ?? 0) / 100
export const savePlace = (item: Item, place: Place) => write(key(item), place)
