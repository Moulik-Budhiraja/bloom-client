// Shared with TV. Category keys are part of the account format on all platforms.
import type { Item } from '../api/types'
import type { Category, Source } from './categories'
import type { SeerrTitle } from '../api/listing'

export const themes: Record<string, [number[], number]>
export const studios: Record<string, string>
export const genres: Record<string, [number | null, number | null, number]>
export function languageName(key: string): string
export function categoryId(category: Category): string
export function categories(item: Item, facts?: SeerrTitle): Category[]
export function sources(category: Category): Source[]
