// Goes before Bloom. Jellyfin's apps open the front page of the server and expect their own pages there, and a browser that's too old for Bloom can still show those.
// Apps that name themselves are sent there by the web server already. This is for the others, and has to run anywhere, so it's written in the old way.
(function () {
  'use strict'
  var isApp = window.NativeShell || window.NativeInterface || window.ReactNativeWebView || window.ExpoAppInfo || window.jmpInfo || window.jmpNative || window.qt
  if (isApp) return location.replace('/web/')
  if (!('noModule' in HTMLScriptElement.prototype) || !Array.prototype.findLast || !Object.hasOwn || !window.structuredClone || !('inert' in HTMLElement.prototype)) location.replace('/web/?native')
})()
