import type { Item } from '../api/types'
import type { Category } from './categories'
import type { SeerrTitle } from '../api/listing'

export interface Choices { liked: Category[]; disliked: Category[] }
export interface Liked { item: Item; weight: number; date: number }
export interface Profile { started: Set<string>; liked: Liked[] }
export interface Interest { category: Category; examples: Item[]; score: number; sets: Map<string, number> }
export type Facts = Map<string, SeerrTitle>
export function keyOf(item: Item): string
export function viewing(items: Item[], history: Item[], requested: Map<string, number>, now?: number): Profile
export function interests(liked: Liked[], facts: Facts, choices: Choices): Interest[]
export class Shelf {
  constructor(items: Item[])
  similar(item: Item): Item[]
  suggestions(profile: Profile, choices: Choices, facts: Facts, now?: number): Promise<Item[]>
}
export function rankSeerr(items: Item[], liked: Liked[], facts: Facts, choices: Choices, taken: Set<string>, now?: number, boost?: Map<string, number>): Item[]
