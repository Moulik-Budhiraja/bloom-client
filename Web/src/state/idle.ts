/** Runs something once the browser has a moment, and not much later when it never does. Safari has no way to say when that is. */
export function idle(run: () => void, most = 250) { if ('requestIdleCallback' in globalThis) requestIdleCallback(run, { timeout: most }); else setTimeout(run, 24) }
