export interface Moment { say?: string; from?: number; to?: number; of?: number; lead?: number; tail?: number; season?: number; episode?: number }
export interface Song { id?: number; name?: string; by?: string; preview?: string; title?: string }
export type Moments = Record<string, { title: string; year: number; moments: Moment[]; song?: Song }>
type Query = Record<string, string | number | boolean | null | undefined>
/** The app around the show. */
export interface Host {
  user: string
  name: string
  device: string
  moments: Moments
  isTV?: boolean
  /** Asks the server, and fails unless it says yes. */
  fetch(path: string, query?: Query): Promise<Response>
  remove(path: string, query?: Query): Promise<unknown>
  /** An address that works by itself. */
  picture(path: string, query?: Query): string
  save?(picture: Blob, name: string): Promise<unknown>
  /** Told when the show starts, right as Play is pressed. */
  began?(): void
  close(): void
}
export class Story {
  constructor(root: HTMLElement, host: Host)
  key(name: 'left' | 'right' | 'up' | 'down' | 'ok' | 'space' | 'play' | 'pause' | 'mute'): boolean
  pause(isPaused: boolean): void
  sleep(): void
  wake(): void
  destroy(): void
}
