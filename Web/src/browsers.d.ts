// The types go as far as every browser that Bloom is built for does, so that something newer doesn't get in by accident. These two came later than the rest of what's used, and front.js looks for them.
interface Array<T> {
  findLast(predicate: (value: T, index: number, all: T[]) => unknown): T | undefined
  findLastIndex(predicate: (value: T, index: number, all: T[]) => unknown): number
}
