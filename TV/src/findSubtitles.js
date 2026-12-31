// Search Jellyfin's subtitle providers for the version that's playing.
import { languageName } from './text.js'
import { button } from './ui.js'

const languages = ['eng', 'spa', 'fre', 'ger', 'ita', 'por', 'dut', 'pol', 'swe', 'dan', 'nor', 'fin', 'tur', 'ara', 'hin', 'jpn', 'kor', 'chi', 'rus', 'ukr', 'gre', 'heb', 'vie', 'tha', 'ind']

export class FindSubtitles {
  constructor(client, player, language) {
    this.client = client
    this.player = player
    this.language = languages.includes(language) ? language : 'eng'
  }
  choices() {
    return languages.map((code) => button(languageName(code), () => this.search(code), () => code === this.language))
  }
  results() {
    if (this.message) return [button(this.message, () => { if (!this.busy) this.player.openChoice('Find subtitles') })]
    return this.found.map((result) => button([result.Name || result.ProviderName || 'Subtitles', result.IsHashMatch && 'Exact match'].filter(Boolean).join(' · '), () => this.add(result)))
  }
  get path() { return `/Items/${this.player.item.Id}/RemoteSearch/Subtitles/` }
  get visible() { return !this.player.isGone && this.player.choice === 'Results' }
  redraw() {
    if (!this.visible) return
    this.player.usedAt = Date.now()
    this.player.openChoice('Results')
  }
  async search(code) {
    if (this.busy) return this.player.openChoice('Results')
    this.language = code
    this.message = 'Searching…'
    this.player.openChoice('Results')
    const turn = this.turn = {}
    try {
      const found = await this.client.get(this.path + code)
      if (this.turn !== turn || !this.visible) return
      this.found = found.filter((x) => x.Id)
      this.message = this.found.length ? '' : 'No subtitles found'
    } catch (e) {
      if (this.turn !== turn) return
      this.message = 'Couldn’t search for subtitles'
    }
    this.redraw()
  }
  async add(result) {
    if (this.busy || !this.visible) return
    this.busy = true
    this.message = 'Downloading…'
    this.redraw()
    const { player, client } = this, { session } = player
    try {
      await client.post(this.path + encodeURIComponent(result.Id))
      // The server doesn't list the file until it has scanned it.
      for (let i = 0; i < 8; i++) {
        if (i) await new Promise((resolve) => setTimeout(resolve, 1000))
        if (player.isGone || player.session !== session) break
        client.forget()
        const item = await client.item(session.item.Id)
        if (player.isGone || player.session !== session) break
        const source = (item.MediaSources || []).find((x) => x.Id === session.source.Id)
        const streams = ((source && source.MediaStreams) || []).filter((x) => x.Type === 'Subtitle')
        const added = streams.find((x) => x.IsExternal && !session.subtitles.some((y) => y.Index === x.Index))
        if (added) {
          session.subtitles = streams.concat(session.subtitles.filter((x) => x.localLines))
          if (this.visible) { player.pickSubtitle(added); player.openChoice('Subtitles') }
          else player.drawOptions()
          return
        }
      }
      this.message = 'The new track isn’t listed yet'
    } catch (e) { this.message = 'Couldn’t download those subtitles' }
    finally { this.busy = false }
    this.redraw()
  }
}
