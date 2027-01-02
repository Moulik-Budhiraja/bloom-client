// The year in review. The show itself is the same on every device, and lives in Wrapped/.
import { app, close, open, top } from './app.js'
import { pause } from './art.js'
import { drop } from './player.js'
import { Page } from './ui.js'
import { isWrappedSeason } from './wrapped/season.js'
import moments from './wrapped/moments.json' with { type: 'json' }
import { Story } from './wrapped/story.js'

export class WrappedPage extends Page {
  constructor() {
    super('wrapped')
    const { client, account } = app
    pause('wrapped', true)
    // A TV plays one video at a time, so what a title's page had ready goes first.
    if (app.listener) app.listener.leave()
    drop(true)
    this.story = new Story(this.el, {
      user: client.user, name: account.userName, device: client.deviceId, moments, isTV: true,
      fetch: (path, query) => client.answer(path, query),
      remove: (path, query) => client.send('DELETE', path, query),
      picture: (path, query) => client.url(path, query),
      close: () => { if (top() === this) close() },
    })
  }
  key(key) { return this.story.key(key) }
  plays(key) { return this.story.key(key === 'playpause' ? 'space' : key) }
  shown() { this.story.wake() }
  /** Something plays over it, such as what another device sent here. */
  covered() { this.story.sleep() }
  closed() { pause('wrapped', false); this.story.destroy() }
}
// The date or the page can change while the show is loading.
export const openWrapped = (settings) => { if (top() === settings && isWrappedSeason()) open(new WrappedPage()) }
