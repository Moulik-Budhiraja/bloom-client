// Makes build/web: index.html for the front of the server, and everything it loads in bloom/, under names that change with what's in them.
// With --tests it makes the tests in build/tests instead.
import { build } from 'esbuild'
import { cpSync, mkdirSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs'
import { basename } from 'node:path'

const here = (path) => new URL(path, import.meta.url).pathname
const version = process.env.VERSION || JSON.parse(readFileSync(here('package.json'))).version
// Runs beside the page and turns the server's streams into what the browser takes. It has to be a file of its own.
const worker = `hls.worker-${JSON.parse(readFileSync(here('node_modules/hls.js/package.json'))).version}.js`
const shared = {
  bundle: true,
  format: 'esm',
  jsx: 'automatic',
  jsxImportSource: 'preact',
  define: { VERSION: JSON.stringify(version), HLS_WORKER: JSON.stringify('/bloom/' + worker) },
  logLevel: 'warning',
}

export async function buildApp({ minify = true } = {}) {
  const out = here('build/web/')
  rmSync(out, { recursive: true, force: true })
  mkdirSync(out + 'bloom', { recursive: true })
  const result = await build({
    ...shared,
    entryPoints: { bloom: here('src/main.tsx') },
    outdir: out + 'bloom',
    splitting: true,
    minify,
    sourcemap: minify ? false : 'inline',
    metafile: true,
    target: ['chrome100', 'safari15.4', 'firefox110'],
    entryNames: '[name]-[hash]',
    chunkNames: '[name]-[hash]',
    assetNames: '[name]-[hash]',
    publicPath: '/bloom',
    loader: { '.woff2': 'file', '.wasm': 'file' },
  })
  const files = Object.keys(result.metafile.outputs).map((path) => basename(path))
  const named = (start, end) => files.find((name) => name.startsWith(start) && name.endsWith(end))
  cpSync(here('node_modules/hls.js/dist/hls.worker.js'), out + 'bloom/' + worker)
  // What index.html and the manifest ask for by a name that stays the same.
  cpSync(here('app/static/'), out + 'bloom/', { recursive: true })
  const page = readFileSync(here('app/index.html'), 'utf8')
    .replaceAll('BLOOM.js', named('bloom-', '.js')).replaceAll('BLOOM.css', named('bloom-', '.css')).replaceAll('FONT.woff2', named('InstrumentSans-', '.woff2'))
  writeFileSync(out + 'index.html', page)
  return { out, version, metafile: result.metafile }
}

async function buildTests() {
  const out = here('build/tests/')
  rmSync(out, { recursive: true, force: true })
  const tests = readdirSync(here('tests/')).filter((name) => /\.test\.tsx?$/.test(name))
  await build({ ...shared, entryPoints: tests.map((name) => here('tests/' + name)), outdir: out, platform: 'node', packages: 'bundle', target: 'node22', loader: { '.woff2': 'empty', '.css': 'empty', '.wasm': 'empty' } })
}

if (process.argv[1] === here('build.mjs')) {
  if (process.argv.includes('--tests')) await buildTests()
  else { const { out } = await buildApp(); console.log(`Bloom ${version} for the web is in ${out}`) }
}
