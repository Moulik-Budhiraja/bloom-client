// Talks to the programs that decode a film's sound. Each is a file of its own that runs beside the page, and is only fetched for a film that needs it.
import type { Decoded, Decoder, Packet } from './sound'

/** A time that no packet has. */
const UNKNOWN = -1_000_000

export interface Line { postMessage(message: unknown, given: Transferable[]): void; terminate(): void }

export class Program implements Decoder {
  private count = 0
  private waiting = new Map<number, { resolve: (data: any) => void; reject: (problem: Error) => void }>()
  private context = 0

  constructor(private readonly line: Line, private readonly name: string) {}

  /** What the program answered. */
  hear({ id, success, data, error }: { id: number; success: boolean; data: unknown; error?: unknown }) {
    const one = this.waiting.get(id)
    this.waiting.delete(id)
    if (success) one?.resolve(data); else one?.reject(new Error(String((error as Error)?.message ?? error)))
  }
  broke(reason: string) { for (const one of this.waiting.values()) one.reject(new Error(reason)); this.waiting.clear() }

  private ask(type: string, data: object, given: Transferable[] = []): Promise<any> {
    return new Promise((resolve, reject) => { const id = this.count++; this.waiting.set(id, { resolve, reject }); this.line.postMessage({ id, command: { type, data } }, given) })
  }
  async init(codec: string) { this.context = (await this.ask('init-decoder', { codec })).ctx }
  async decode(packets: Packet[]): Promise<Decoded[]> {
    const ctx = this.context, all = packets.map(({ data, time }) => ({ encodedData: data.buffer as ArrayBuffer, timestamp: time == null ? UNKNOWN : Math.round(time * 90000) }))
    // A packet that's damaged is left out, as every player does.
    const found: Decoded[] = this.name === 'truehd' ? await this.ask('decode', { ctx, packets: all }, all.map((one) => one.encodedData)).then((data) => data.chunks, () => [])
      : (await Promise.all(all.map((one) => this.ask('decode', { ctx, ...one }, [one.encodedData]).then((data) => data.chunks ?? [data], () => [])))).flat()
    return found.map((one) => ({ ...one, pts: one.pts == null || one.pts === UNKNOWN ? null : one.pts / 90000 }))
  }
  reset() { this.ask('flush-decoder', { ctx: this.context }).catch(() => {}) }
  close() { this.line.terminate() }
}
