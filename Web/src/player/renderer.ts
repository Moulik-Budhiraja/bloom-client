// Subtitles that aren't plain text, such as ASS and the pictures from discs, are drawn by parts of their own. This is what the player gives them and wants from them.

export interface Rect { x: number; y: number; width: number; height: number }
export type EmbeddedKind = 'text' | 'ass' | 'pgs' | 'dvd'
/** Subtitles that are read straight out of the video's own file, a few at a time around the place that's being watched. A server needs minutes to get them out of a large film. */
export interface Embedded {
  readonly kind: EmbeddedKind | null
  /** What the file says once about all of them. */
  readonly setup: Uint8Array | null
  /** What's here so far, in order of time. For PGS each has all the segments of one moment, without the times that a .sup file puts before them. */
  blocks(): readonly { time: number; duration: number; data: Uint8Array }[]
  /** Another number whenever blocks have come or gone. */
  version(): number
}
export interface RendererOptions {
  /** The address of the subtitles, with the sign-in in it. */
  url: string
  /** Read instead of the address when it's there. */
  embedded?: Embedded
  isSecond?: boolean
  /** Covers the whole player, over the picture and under the controls. It takes no clicks. */
  host: HTMLElement
  /** Where the picture is inside the host right now, in CSS pixels. It leaves out black bars, and reaches past the host when the picture fills it. */
  box: () => Rect
  /** The size of the video itself, in its own pixels. */
  frame: () => { width: number; height: number }
  /** The time to draw, in seconds, with the delay that someone chose already in it. */
  time: () => number
  /** Whether time is passing. */
  isMoving: () => boolean
  /** Fonts that came with the file. */
  fonts?: { url: string; name: string }[]
  /** The file couldn't be read or drawn. The player then has the server draw them into the video. */
  onFailure: (error: unknown) => void
}
export interface Renderer {
  /** Something changed besides the time: a jump, a pause, the size of the window, how the picture fills it, or the delay. */
  refresh(): void
  destroy(): void
}
