// Goes into Jellyfin's own pages at /web/ before anything else there.
// People who look after the server get those pages. Everyone who comes for films gets Bloom, which is at the front, also with an old bookmark or link.
// Jellyfin's apps show these pages inside themselves and stay in them. Some of those run on old devices, so this is written in the old way.
// front.js is the same thing in front of Bloom.
(function () {
  'use strict'
  var agent = navigator.userAgent, kept = 'bloom.native'
  function isApp() {
    try { if (window.top !== window.self) return true } catch (e) { return true }
    if (window.NativeShell || window.NativeInterface || window.ReactNativeWebView || window.ExpoAppInfo || window.jmpInfo || window.jmpNative || window.qt) return true
    // Apps for computers, Android and televisions name themselves. On an iPhone or iPad, every browser says "Safari" and apps don't, except for a page that someone put on their home screen.
    return /jellyfin|QtWebEngine|Electron|; wv\)|Tizen|Web0S|webOS|SMART-TV|SmartTV|Xbox|PlayStation|CrKey|AFT[A-Z]|BRAVIA/i.test(agent) || (/AppleWebKit/.test(agent) && !/Safari/.test(agent) && navigator.standalone !== true)
  }

  // Bloom keeps the sign-in of someone with a passcode to the tab where it was given. These pages only read it from where every tab can, so it's there while they're open in that tab, and at no other time.
  function hold(isOpen) {
    try {
      var read = function (name, empty) { return JSON.parse(localStorage.getItem(name) || empty) }
      var all = read('bloom.accounts', '[]'), here = read('bloom.server', '{}').Id, saved = read('jellyfin_credentials', '{}'), isChanged = false, isShut = false
      ;(saved.Servers || []).forEach(function (one) {
        if (one.Id !== here) return
        var user = one.UserId || sessionStorage.getItem('bloom.current')
        if (!all.some(function (account) { return !account.home && account.userId === user && account.sealed })) return
        var token = isOpen ? sessionStorage.getItem('bloom.open/' + user) : null
        isShut = isOpen && !token
        one.AccessToken = token
        one.UserId = token ? user : null
        isChanged = true
      })
      if (isChanged) localStorage.setItem('jellyfin_credentials', JSON.stringify(saved))
      return isShut
    } catch (e) { return false }
  }
  // Bloom asks for the passcode.
  if (hold(true)) return location.replace('/')
  addEventListener('pagehide', function () { hold(false) })
  addEventListener('pageshow', function (event) { if (event.persisted) hold(true) })

  // /web/?native stays with Jellyfin's pages until the tab is closed.
  var stays = /[?&]native\b/.test(location.search)
  try { if (stays) sessionStorage.setItem(kept, '1'); else stays = sessionStorage.getItem(kept) === '1' } catch (e) {}
  if (stays || isApp()) return

  /** Where in Bloom an address goes, or null for what only Jellyfin has. */
  function placeOf(hash) {
    var parts = hash.replace(/^#!?\/?/, '').split('?'), page = parts[0].replace(/\.html$/, '').toLowerCase(), found = {}
    if (/^(dashboard|metadata|configurationpage|wizard|userprofile|forgotpassword|forgotpasswordpin)(\/|$)/.test(page)) return null
    ;(parts[1] || '').split('&').forEach(function (one) { var at = one.indexOf('='); if (at > 0) found[one.slice(0, at)] = one.slice(at + 1) })
    function id(name) { var one = (found[name] || '').replace(/-/g, ''); return /^[0-9a-f]{32}$/i.test(one) ? one : '' }
    if (page === 'details' && id('id')) return '#/title/' + id('id')
    if (id('topParentId') || id('parentId')) return '#/library/' + (id('topParentId') || id('parentId'))
    if (page === 'search') return '#/search'
    if (page === 'quickconnect' || /^mypreferences/.test(page)) return '#/settings'
    return '#/'
  }
  var isLeaving = false
  function look() {
    if (isLeaving) return
    var place = placeOf(location.hash)
    if (place === null) return
    isLeaving = true
    // Going back from Bloom must not end up here again.
    location.replace('/' + place)
  }
  look()
  if (isLeaving) return
  // The pages move about without loading anew.
  ;['pushState', 'replaceState'].forEach(function (name) {
    var old = history[name]
    history[name] = function () { var answer = old.apply(this, arguments); look(); return answer }
  })
  addEventListener('hashchange', look)
  addEventListener('popstate', look)
})()
