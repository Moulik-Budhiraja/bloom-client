// Files that the build puts next to the app, of which the code only gets the address.
declare module '*.wasm' { const address: string; export default address }
declare module '*.woff2' { const address: string; export default address }
