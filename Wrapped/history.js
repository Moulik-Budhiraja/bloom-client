// What an account watched, year by year, out of what Jellyfin keeps: the last time each title was played, and how often in all.

export const TICKS = 10000000
export const MONTHS = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December']
export const seconds = (item) => Math.max(0, (item.RunTimeTicks || 0) / TICKS)
const byName = (a, b) => (a.Name || '').localeCompare(b.Name || '') || a.Id.localeCompare(b.Id)
const words = (text) => (text || '').trim()

export function lastPlay(stamp) {
  if (!stamp || !/^\d{4}-\d{2}-\d{2}(T|$)/.test(stamp) || stamp.startsWith('0001-')) return null
  // Date takes February 30 for a day in March.
  if (new Date(stamp.slice(0, 10)).getUTCDate() !== Number(stamp.slice(8, 10))) return null
  const isWhole = stamp.length === 10, date = new Date(isWhole ? stamp + 'T00:00:00Z' : /(Z|[+-]\d\d:?\d\d)$/.test(stamp) ? stamp : stamp + 'Z')
  return Number.isFinite(date.getTime()) ? date : null
}

/** Everything that was watched, as `{ year, plays: [{ item, at }] }` with the latest year first. `get` asks the server. */
export async function loadYears(get, user, isWanted = () => true, now = Date.now()) {
  const years = new Map(), seen = new Set()
  let start = 0, total
  for (;;) {
    const page = await get('/Items', {
      userId: user, recursive: true, includeItemTypes: 'Movie,Episode', isPlayed: true, collapseBoxSetItems: false,
      fields: 'Genres,ProviderIds', enableImageTypes: 'Primary,Backdrop', sortBy: 'DatePlayed,SortName', sortOrder: 'Descending,Ascending',
      startIndex: start, limit: 500, enableTotalRecordCount: true,
    })
    if (!isWanted()) return []
    const items = page.Items || []
    if (page.TotalRecordCount != null) total = page.TotalRecordCount
    if (!items.length && start >= (total || 0)) break
    const before = seen.size
    for (const item of items) {
      if (!item.Id || seen.has(item.Id)) continue
      seen.add(item.Id)
      if (!item.UserData || !item.UserData.Played || (item.Type !== 'Movie' && item.Type !== 'Episode')) continue
      const at = lastPlay(item.UserData.LastPlayedDate)
      if (!at || at > now) continue
      const year = at.getFullYear()
      if (!years.has(year)) years.set(year, { year, plays: [] })
      years.get(year).plays.push({ item, at })
    }
    // Half a year would look like a whole one when the server ignores the offset or stops early.
    if (seen.size === before) throw new Error('Couldn’t load the rest of your watch history.')
    start += items.length
    if (total != null && start >= total) break
  }
  return Array.from(years.values()).sort((a, b) => b.year - a.year)
}

/** Whoever ticks off a whole shelf at once didn't watch it that day. Those count, but not towards a month. */
export function tickedOff(plays) {
  const all = plays.slice().sort((a, b) => a.at - b.at), found = new Set()
  let run = []
  const close = () => { if (run.length >= 4) run.forEach((play) => found.add(play.item.Id)); run = [] }
  for (const play of all) {
    if (run.length && play.at - run[run.length - 1].at > 180000) close()
    run.push(play)
  }
  close()
  return found
}

function countBy(list, names) {
  const counts = new Map()
  for (const one of list) for (const name of new Set(names(one))) if (name) counts.set(name, (counts.get(name) || 0) + 1)
  return Array.from(counts).sort((a, b) => b[1] - a[1] || a[0].localeCompare(b[0]))
}

/** What there is to tell about a year. */
export function summarize({ year, plays }) {
  const items = plays.map((play) => play.item), movies = items.filter((x) => x.Type === 'Movie'), episodes = items.filter((x) => x.Type === 'Episode')
  const often = (item) => (item.UserData && item.UserData.PlayCount) || 0
  const months = MONTHS.map(() => []), skipped = tickedOff(plays)
  for (const { item, at } of plays) if (!skipped.has(item.Id)) months[at.getMonth()].push(item)
  const shows = new Map()
  for (const item of episodes) {
    if (!item.SeriesId || !words(item.SeriesName)) continue
    if (!shows.has(item.SeriesId)) shows.set(item.SeriesId, { item: { Id: item.SeriesId, Name: item.SeriesName, Type: 'Series', ImageTags: {} }, episodes: [] })
    const show = shows.get(item.SeriesId)
    show.episodes.push(item)
    if (item.SeriesPrimaryImageTag) show.item.ImageTags.Primary = item.SeriesPrimaryImageTag
    if (item.ParentBackdropImageTags && item.ParentBackdropImageTags.length && item.ParentBackdropItemId === item.SeriesId) show.item.BackdropImageTags = item.ParentBackdropImageTags
  }
  const dated = movies.filter((x) => x.ProductionYear > 1880).sort((a, b) => a.ProductionYear - b.ProductionYear || byName(a, b))
  return {
    year, movies: movies.sort((a, b) => often(b) - often(a) || byName(a, b)), episodes, months, dated,
    seconds: items.reduce((sum, item) => sum + seconds(item), 0),
    longest: movies.filter((x) => seconds(x) > 0).sort((a, b) => seconds(b) - seconds(a) || byName(a, b))[0] || null,
    genres: countBy(items, (item) => (item.Genres || []).map(words)),
    shows: Array.from(shows.values()).sort((a, b) => b.episodes.length - a.episodes.length || byName(a.item, b.item)),
    favorite: movies.length && often(movies[0]) > 1 ? { item: movies[0], plays: often(movies[0]) } : null,
  }
}

const inParts = (list, size) => { const parts = []; for (let i = 0; i < list.length; i += size) parts.push(list.slice(i, i + size)); return parts }

/** Who was in the most of these movies. Between two of them it's the one with the bigger parts. */
export async function findCast(get, user, movies, isWanted = () => true) {
  // Listing who's in a movie costs a server half a second. So a part of them says who it could be, a few at a time, and then it only has to say what else those were in.
  const people = new Map(), byId = new Map(movies.map((x) => [x.Id, x])), count = Math.min(48, movies.length), some = Array.from({ length: count }, (_, i) => movies[Math.floor(i * movies.length / count)])
  for (const part of inParts(some, 8)) {
    const page = await get('/Items', { userId: user, ids: part.map((x) => x.Id).join(), fields: 'People', enableImages: false, enableUserData: false })
    if (!isWanted()) return []
    for (const { Id, People } of page.Items || []) {
      const cast = (People || []).filter((x) => x.Type === 'Actor' && words(x.Name)), here = new Set()
      cast.forEach((person, place) => {
        const key = person.Id || person.Name
        if (here.has(key) || !byId.has(Id)) return
        here.add(key)
        if (!people.has(key)) people.set(key, { id: person.Id, name: person.Name, image: person.PrimaryImageTag, movies: [], places: 0 })
        const one = people.get(key)
        one.movies.push(byId.get(Id))
        one.places += Math.min(place, 20)
      })
    }
  }
  const inOrder = (list) => list.sort((a, b) => b.movies.length - a.movies.length || a.places / a.movies.length - b.places / b.movies.length || a.name.localeCompare(b.name)), all = inOrder(Array.from(people.values()))
  if (count === movies.length) return all
  const best = all.filter((x) => x.id).slice(0, 8)
  for (const one of best) {
    const page = await get('/Items', { userId: user, recursive: true, includeItemTypes: 'Movie', isPlayed: true, personIds: one.id, personTypes: 'Actor', enableImages: false, enableUserData: false })
    if (!isWanted()) return []
    const found = (page.Items || []).map((x) => byId.get(x.Id)).filter(Boolean)
    // The bigger part still counts by the movies that were looked at.
    if (found.length >= one.movies.length) Object.assign(one, { places: one.places / one.movies.length * found.length, movies: found })
  }
  return inOrder(best)
}
