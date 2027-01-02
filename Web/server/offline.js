// Installed only when someone asks to keep a download. Cache the app and its readers,
// never Jellyfin's pages, media requests or an answer belonging to an account.
const name = 'bloom-shell-BLOOM_VERSION'
const files = new Set(BLOOM_FILES)

self.addEventListener('install', (event) => event.waitUntil((async () => {
  const page = await fetch('/', { headers: { Accept: 'text/html' }, cache: 'reload', redirect: 'error' })
  if (!page.ok || !(await page.clone().text()).includes('/bloom/BLOOM_ENTRY')) throw Error('Bloom changed during installation.')
  const cache = await caches.open(name)
  await cache.addAll([...files].map((path) => new Request(path, { cache: 'reload' })))
  await cache.put('/', page)
})()))

self.addEventListener('activate', (event) => event.waitUntil((async () => {
  for (const key of await caches.keys()) if (key.startsWith('bloom-shell-') && key !== name) await caches.delete(key)
  await self.clients.claim()
})()))

self.addEventListener('fetch', (event) => {
  const { request } = event, { origin, pathname, search } = new URL(request.url)
  if (request.method !== 'GET' || origin !== location.origin || search || request.headers.has('Range')) return
  const cached = () => caches.open(name).then((cache) => cache.match(pathname, { ignoreVary: true }))
  if (pathname === '/' && request.mode === 'navigate') {
    event.respondWith(fetch(request).then(async (page) => page.status >= 500 ? await cached() ?? page : page, async () => await cached() ?? Response.error()))
  } else if (files.has(pathname)) event.respondWith(cached().then((file) => file ?? fetch(request)))
})
