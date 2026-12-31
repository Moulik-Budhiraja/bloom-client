// The names and TMDB numbers used by Category.swift and Themes.swift. Names are also account keys.
// Genre: movie number, show number and share of well-known titles. Theme: keywords and share per thousand.
export const genres = {
  'Action': [28, 10759, 0.234],
  'Adventure': [12, 10759, 0.187],
  'Animation': [16, 16, 0.135],
  'Comedy': [35, 35, 0.355],
  'Crime': [80, 80, 0.164],
  'Documentaries': [99, 99, 0.022],
  'Drama': [18, 18, 0.484],
  'Family': [10751, 10751, 0.101],
  'Fantasy': [14, 10765, 0.166],
  'History': [36, null, 0.036],
  'Horror': [27, null, 0.110],
  'Kids': [null, 10762, 0.019],
  'Music': [10402, null, 0.020],
  'Mystery': [9648, 9648, 0.113],
  'Reality': [null, 10764, 0.005],
  'Romance': [10749, null, 0.116],
  'Science fiction': [878, 10765, 0.174],
  'Thrillers': [53, null, 0.190],
  'War': [10752, 10768, 0.030],
  'Westerns': [37, 37, 0.013],
}
export const studios = {
  420: 'Marvel Studios',
  3: 'Pixar',
  6125: 'Disney Animation',
  10342: 'Studio Ghibli',
  521: 'DreamWorks Animation',
  6704: 'Illumination',
  2251: 'Sony Pictures Animation',
  41077: 'A24',
  3172: 'Blumhouse',
  1: 'Lucasfilm',
  297: 'Aardman',
  11537: 'Laika',
  9383: 'Blue Sky Studios',
}
export const themes = {
  'Superheroes': [[9715, 155030, 33637, 213104], 38.0],
  'Antiheroes': [[2095], 5.9],
  'Mutants': [[1852], 4.1],
  'Magic': [[2343, 177912, 282355, 5147], 28.7],
  'Witches': [[616, 40931], 11.5],
  'Vampires': [[3133], 11.0],
  'Werewolves': [[12564], 5.3],
  'Zombies': [[12377, 186565], 11.3],
  'Ghosts': [[162846, 10224], 13.2],
  'Haunted houses': [[3358], 6.1],
  'Demons': [[15001, 161261, 2626], 16.6],
  'Monsters': [[1299, 13031], 21.5],
  'Giant monsters': [[11100, 161791], 4.6],
  'Dragons': [[12554], 5.8],
  'Fairy tales': [[3205, 179411], 6.3],
  'Princesses': [[7376], 5.2],
  'Mythology': [[2035, 2036, 179101], 5.7],
  'Aliens': [[9951, 14909, 9739], 22.8],
  'Space': [[9882, 3801, 14626, 161176, 252634, 1612], 19.3],
  'Time travel': [[4379], 16.8],
  'Time loops': [[10854], 2.4],
  'Parallel worlds': [[336874, 243230, 33465], 5.6],
  'Robots': [[14544, 803, 679, 10046], 16.8],
  'Artificial intelligence': [[310], 8.1],
  'Virtual worlds': [[4563, 2423], 3.7],
  'Dystopias': [[4565], 20.8],
  'After the apocalypse': [[4458, 359337], 11.5],
  'Cyberpunk': [[12190], 5.2],
  'Dinosaurs': [[12616], 4.0],
  'Disasters': [[10617, 5096, 189411], 7.1],
  'Survival': [[10349, 3593], 20.4],
  'Pirates': [[12988], 2.9],
  'Treasure hunts': [[6956, 1454], 3.8],
  'Under the sea': [[14785, 339, 270], 6.8],
  'Sharks': [[15097, 2988], 3.5],
  'Samurai': [[1462, 155198], 2.9],
  'Ninjas': [[10278], 2.8],
  'Sword fights': [[9725, 10491, 234213], 7.5],
  'Martial arts': [[779, 780], 23.4],
  'Boxing': [[209476, 2792], 3.2],
  'Sports': [[6075], 16.8],
  'Basketball': [[6496], 3.1],
  'Football': [[13042], 3.3],
  'American football': [[579], 2.4],
  'Baseball': [[1480], 1.7],
  'Racing': [[830, 9666, 9571, 302340, 233981], 3.7],
  'Gambling': [[395, 585, 383], 6.4],
  'Heists': [[10051, 15363, 191845], 11.8],
  'Con artists': [[10453, 3202, 10454], 3.4],
  'Gangsters': [[10391, 3149, 10291, 11578], 21.2],
  'The drug trade': [[2231, 10175, 2149, 18026], 12.0],
  'Serial killers': [[10714], 23.4],
  'Whodunits': [[12570, 207046], 9.4],
  'Detectives': [[703, 155790, 15167], 27.4],
  'Courtroom': [[33519, 214780, 11038, 10909], 15.1],
  'Prison': [[378, 9777], 14.9],
  'Spies': [[470, 5265, 4289, 14555], 16.9],
  'Assassins': [[782, 2708, 177964], 14.6],
  'Revenge': [[9748, 232766], 33.3],
  'Kidnappings': [[1930, 1562], 19.5],
  'Conspiracies': [[10410, 11208], 13.2],
  'Cults': [[6158, 173162], 4.8],
  'Vigilantes': [[7002], 5.2],
  'World War II': [[1956], 15.0],
  'World War I': [[2504], 2.4],
  'The Vietnam War': [[2957], 2.9],
  'The Cold War': [[2106], 3.8],
  'The Holocaust': [[1739], 1.6],
  'Ancient Rome': [[5049, 1405], 2.6],
  'Ancient Egypt': [[157894], 1.0],
  'The Middle Ages': [[41406, 161257, 10466], 6.1],
  'Kings and queens': [[9920, 2471, 13084, 2011, 4833], 8.6],
  'Victorian England': [[8250], 2.2],
  'Cowboys': [[155291, 75, 9503], 6.1],
  'Period dramas': [[15060, 195013], 12.8],
  'True stories': [[9672], 45.8],
  'Biographies': [[5565, 360939], 24.3],
  'Based on books': [[818, 246466], 118.3],
  'Based on games': [[41645], 9.4],
  'Based on plays': [[10181], 8.6],
  'Anime': [[210024], 55.7],
  'Stop motion': [[10121], 3.0],
  'Found footage': [[163053], 8.7],
  'Mockumentaries': [[11800], 3.0],
  'Silent films': [[154802], 2.5],
  'Film noir': [[9807, 207268], 16.8],
  'Dark comedies': [[10123], 22.6],
  'Satire': [[8201], 11.9],
  'Parodies': [[9755, 11931], 11.2],
  'Slashers': [[12339], 12.1],
  'Body horror': [[283085], 5.5],
  'Psychological thrillers': [[12565, 295907], 14.4],
  'Musicals': [[4344], 18.1],
  'Musicians': [[4048, 10229, 18001, 2570, 3490], 11.3],
  'Dancing': [[1691, 246, 733, 10551], 7.3],
  'Coming of age': [[10683], 24.0],
  'High school': [[6270], 29.9],
  'College': [[3616, 13160], 8.7],
  'Teenagers': [[296608, 11870, 188237], 15.0],
  'Friendship': [[6054, 12392, 3230, 5248], 55.3],
  'Fathers and sons': [[240119], 10.6],
  'Fathers and daughters': [[240303], 11.2],
  'Mothers and daughters': [[240315], 8.7],
  'Siblings': [[380, 241738, 243959, 375255], 24.5],
  'Romantic comedies': [[9799, 389245], 15.9],
  'Weddings': [[13027], 9.2],
  'Christmas': [[207317, 386830], 13.6],
  'Halloween': [[3335], 20.4],
  'Road trips': [[7312], 9.8],
  'Talking animals': [[267848, 11477, 11478], 10.9],
  'Dogs': [[15162], 13.9],
  'Cats': [[977], 5.0],
  'Horses': [[2673], 3.0],
  'Toys': [[265589, 187065], 1.5],
  'Circuses': [[291], 1.9],
  'Politics': [[6078, 15134, 840, 6083], 15.2],
  'Journalists': [[736, 917, 12193, 918], 13.0],
  'Business': [[12094, 5636, 171068, 156338, 185507], 3.9],
  'Hackers': [[2157, 12361, 303918], 4.8],
  'Scientists': [[14760, 10125], 10.9],
  'Hospitals': [[11612, 13005, 208788], 20.0],
  'Teachers': [[10508, 41355], 10.1],
  'Cooking': [[1918, 18293, 1946], 6.8],
  'Writers': [[13028, 155251], 8.0],
  'Artists': [[2679, 437], 4.2],
  'Flying': [[3800, 3203, 10168, 249530], 9.8],
  'Trains': [[13008], 5.2],
  'Soldiers': [[13065, 162365, 3588, 4595], 15.1],
  'Queer stories': [[158718, 258533, 9833], 27.7],
  'Immigrants': [[2356, 1900], 3.0],
  'Addiction': [[6782, 1803, 7464], 12.5],
  'Memory loss': [[1453, 11469], 8.2],
  'Dreams': [[346773, 3030, 1566], 10.9],
  'Deadly games': [[295702, 285633, 220572], 3.7],
  'Body swaps': [[33721], 1.6],
  'Secret identities': [[1308], 5.3],
  'Small towns': [[1415], 16.3],
  'New York': [[242], 39.8],
  'Paris': [[391148, 254], 6.9],
  'London': [[382039, 392], 8.9],
  'Tokyo': [[233], 9.1],
  'Los Angeles': [[390856, 387], 9.1],
  'Las Vegas': [[14570], 3.4],
  'Nature': [[18330, 9902, 221355], 4.2],
}

export const categoryId = ({ kind, key }) => kind + '/' + key
const byWord = new Map(), byTag = new Map(), byGenre = new Map(), byStudio = new Map()
for (const name of Object.keys(themes)) {
  for (const id of themes[name][0]) byWord.set(id, (byWord.get(id) || []).concat(name))
  byTag.set(name.toLowerCase(), name)
  byTag.set(name.toLowerCase().replace(/s$/, ''), name)
}
for (const name of Object.keys(genres)) byGenre.set(name.toLowerCase(), name)
for (const [alias, name] of [['documentary', 'Documentaries'], ['sci-fi', 'Science fiction'], ['thriller', 'Thrillers'], ['western', 'Westerns']]) byGenre.set(alias, name)
for (const id of Object.keys(studios)) byStudio.set(studios[id].toLowerCase(), id)
byStudio.set('pixar animation studios', '3')
byStudio.set('walt disney animation studios', '6125')
byStudio.set('blumhouse productions', '3172')
const languages = { en: 'English', ja: 'Japanese', ko: 'Korean', zh: 'Chinese', cn: 'Cantonese', fr: 'French', es: 'Spanish', it: 'Italian', de: 'German', tr: 'Turkish', hi: 'Hindi', ta: 'Tamil', pt: 'Portuguese', pl: 'Polish', ar: 'Arabic', sv: 'Swedish', da: 'Danish', ru: 'Russian', no: 'Norwegian', nl: 'Dutch', th: 'Thai', fi: 'Finnish' }

export const languageName = (language) => languages[language] || language.toUpperCase()

/** A movie or show as Jellyfin knows it, plus what Seerr knows about it. Only TMDB IDs can be shared with other devices. */
export function categories(item, facts = {}) {
  const found = new Map(), add = (kind, key, name = key, picture) => {
    if (!key || !name) return
    const category = { kind, key: String(key), name }
    if (picture) category.picture = picture
    found.set(categoryId(category), category)
  }
  const genreIds = facts.genreIds || (facts.genres || []).map((x) => x.id)
  if (genreIds.length) for (const name of Object.keys(genres)) {
    const id = genres[name][item.Type === 'Series' ? 1 : 0]
    if (id && genreIds.includes(id)) add('genre', name)
  }
  for (const genre of item.Genres || []) {
    if (genre === 'Action & Adventure') { add('genre', 'Action'); add('genre', 'Adventure') }
    else if (genre === 'Sci-Fi & Fantasy') { add('genre', 'Science fiction'); add('genre', 'Fantasy') }
    else add('genre', byGenre.get(genre.toLowerCase()))
  }
  for (const tag of item.Tags || []) add('theme', byTag.get(tag.toLowerCase()))
  for (const word of facts.keywords || []) for (const name of byWord.get(word.id) || []) add('theme', name)
  for (const studio of item.Studios || []) {
    const id = byStudio.get((studio.Name || '').toLowerCase())
    if (id) add('studio', id, studios[id])
  }
  for (const studio of facts.productionCompanies || []) if (studios[studio.id]) add('studio', studio.id, studios[studio.id])
  const credits = facts.credits || {}, makers = item.Type === 'Series' ? facts.createdBy || [] : (credits.crew || []).filter((x) => x.job === 'Director')
  for (const person of (credits.cast || []).slice(0, 4).concat(makers)) add('person', person.id, person.name, person.profilePath || person.profile_path)
  for (const person of item.People || []) if (person.ProviderIds && ['Actor', 'Director', 'Creator'].includes(person.Type)) add('person', person.ProviderIds.Tmdb, person.Name)
  const year = item.ProductionYear || Number((facts.releaseDate || facts.firstAirDate || '').slice(0, 4)), language = facts.originalLanguage || item.OriginalLanguage
  if (year) { const start = 10 * Math.floor(year / 10); add('decade', start, start + 's') }
  if (language) add('language', language, 'In ' + languageName(language))
  return Array.from(found.values())
}

/** One page for films and one for shows, where both exist. */
export function sources({ kind, key }) {
  if (kind === 'person') return /^\d+$/.test(key) ? [{ path: '/person/' + key + '/combined_credits' }] : []
  const result = []
  for (const type of ['movie', 'tv']) {
    const film = type === 'movie', query = { sortBy: 'vote_count.desc' }
    if (kind === 'language') query.language = key
    else if (kind === 'theme' && Array.isArray(themes[key])) query.keywords = themes[key][0].join('|')
    else if (kind === 'studio' && film) query.studio = key
    else if (kind === 'genre' && genres[key] && genres[key][film ? 0 : 1]) query.genre = genres[key][film ? 0 : 1]
    else if (kind === 'decade' && /^\d{4}$/.test(key)) {
      const date = film ? 'primaryReleaseDate' : 'firstAirDate'
      query[date + 'Gte'] = key + '-01-01'
      query[date + 'Lte'] = (Number(key) + 9) + '-12-31'
    } else continue
    result.push({ type, path: film ? '/discover/movies' : '/discover/tv', query })
  }
  return result
}
