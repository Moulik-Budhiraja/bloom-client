// The smaller build has the same types, which it doesn't come with.
declare module 'hls.js/light' {
  export * from 'hls.js'
  export { default } from 'hls.js'
}
declare module '*.css'
