# Bloom

A Jellyfin client for the Mac, iPhone, iPad, web browsers, and Samsung, LG and Sony TVs. The Mac and iOS apps are written in Swift and SwiftUI and play files with mpv through the system's own video output. The web version looks like the Mac app and plays files with the browser's own player. The TV app is a small web app that plays files with the TV's own player, or with ExoPlayer on Sony's and other Android TVs. All of them ask the server to convert a file only when they can't play it or you pick a lower quality.

It needs macOS 15 on an Apple silicon Mac, iOS 18, a Samsung TV from 2018 or later, an LG TV from 2020 or later, or a Sony or other TV with Android TV or Google TV 6 or later. It works with Jellyfin 10.8 and later, and I tested it against 10.8.10 and 12.4.0. The web version needs Jellyfin 10.9 or later, and I tested that one against 12.1.0. Requests need Seerr, which I tested at 3.4.1.

## What it does

- Movies, shows, collections, playlists, music, audiobooks, books, comics, photos, live TV and recordings
- Audio and subtitle tracks, a second subtitle track, timing for both, subtitle search and subtitle files
- Chapters, pictures along the timeline for every file, skip intro and credits, the next episode, a sleep timer and speeds from 0.25x to 4x
- Faster skips and scrubbing. Bloom keeps video on both sides of the playhead and uses your recent skips or the motion of your finger or pointer to fetch likely destinations. It keeps less when space or memory runs low and fetches less on mobile data. To show a picture sooner, a skip can land on a nearby key frame, up to a fifth of the step or four seconds away, whichever is less.
- Picture in picture, AirPlay and SyncPlay
- What your other devices are playing, in a bar at the bottom of every page. Open it to pause, skip, seek, change the volume, subtitles or sound, or choose "Play here" to continue on this device from the same place. "Play on" sends what you choose to another device. Both only show devices signed in to the same Jellyfin account, and Bloom ignores playback commands from other accounts.
- Downloads that play without a connection, show their speed, and carry on while the iPhone app is closed. The Lock Screen and the Dynamic Island show how far they are. When the system or a lost connection stops one, it goes on by itself. A film that's playing from the server gets the connection first.
- Smaller downloads from 480p to 4K, with an estimate of the space each one takes. The device makes them itself with its video hardware while the original comes in, so the server needs no transcoding. HDR stays HDR at 4K and 1440p, and smaller sizes are SDR.
- Explore, with [Seerr](https://github.com/seerr-team/seerr) beside Jellyfin: rows of films and shows that go on for as long as you scroll, and a search through every title there is. "See more" at the end of a row opens everything of that kind, for movies, shows or both. Without Seerr it searches your library and suggests what to watch from it.
- Your taste, worked out from what you watched, favorited and asked for: themes, genres, people, studios, decades and languages. It decides what Explore and the suggestions show first. A thumbs up or down on any of them changes it, and is kept with your account on the server.
- Requests for titles you don't have, by season for shows. The app finds Seerr by itself and signs in through Quick Connect.
- Downloads shows what’s saved on this device. The arrow in the bar fills as files arrive. Server downloads are in Settings under Account.
- Suggestions based on what you've watched, from your library and from what isn't in it. "More like this" on a title has both, and a plus on the cover marks what you don't have.
- Recent searches, and a way to take something out of Continue watching or Next up without marking it as watched. Both are kept with your account on the server, so every device shows the same.
- Settings that follow your Jellyfin account. Choose the cloud beside a setting to change it on just this device. Choose the device icon to go back to the shared value or use yours everywhere. On the TV, switch between “All devices” and “This TV” at the end of the row.
- In December, you can open Wrapped in the account menu, or in Settings under Account on the TV. It plays your year as a show of about three minutes, with your movies, shows, hours, genres and the actor you saw most. It has short scenes from your own files, songs from the soundtracks and two questions to guess, and at the end you can save a poster. The scenes come from a list of well-known moments in about 600 titles. The songs are 30-second previews from iTunes, which each device gets from Apple. Jellyfin gives each watched item one last play date, so watching it again in a later year moves it to that year.
- Several servers and accounts, Quick Connect, and a passcode for an account
- More than one address for a server, such as one at home and one from outside. The app measures them when it opens and when the network changes, and uses the quickest one that takes your sign-in.
- On the iPhone and iPad, a swipe to the right anywhere on a page goes back. Photos, trailers, books and the playing song close when they're pulled down.
- On the iPhone and iPad, gestures in the player: double-tap to skip, drag to scrub or change brightness and volume, pinch to fill, hold for 2x and swipe down from the middle to close the video

On the web, press Command-K or Ctrl-K for Quick Search, or / to search in Explore. When you install Bloom as a web app, Command or Ctrl with 1 goes Home and 2 through 9 open your libraries. In a regular tab the browser keeps its tab, find and zoom shortcuts.

Bloom can play MKV and MP4 files directly in the browser, including Dolby and DTS audio. The server repackages or converts files the browser can't play. The browser controls hardware decoding and audio output.

To watch offline, choose “Save offline” and keep Bloom open until it finishes. Open Downloads in the same browser and account to play what you saved. This takes HTTPS and browser support for local files and service workers. The browser can clear saved files when it runs out of space. Smaller copies use H.264 and AAC where the browser can make them. Choose Original to keep HDR and all the audio tracks. Interrupted conversions start over.

On a TV, press OK on a movie or an episode to open its page. Details shows the full description, genres, studios and the picture, sound and subtitles of each version. Press Down for seasons, cast, extras, collections and similar titles. The Play button on the remote starts a video straight from its row. Choose Play on to send it to another device.

The TV app also plays music and audiobooks, opens books, comics and photos, and has a guide for live TV. Downloads saves the original file when the TV has room and can play it offline. Smaller copies, AirPlay and picture in picture are available on Apple devices. Supported speeds, passcodes, subtitle files and book formats depend on the TV. Samsung's player offers 2× and 4× on compatible direct streams. Links and online trailers open by scanning a code, and local trailers play on the TV.

TVs can use Seerr through Bloom’s web server for Explore, search, related titles, requests and their progress. The web client itself searches Jellyfin only.

To watch together, open SyncPlay beside Search and start or join a group. Bloom uses the Jellyfin server's clock to keep the players together. Play, pause and seeking affect everyone. To step away, select the arrow or title above the video, swipe down from the middle on a phone or tablet, or press Back on the TV. The others can keep watching. Open SyncPlay again to return to the video or leave the group.

## Building

    brew install xcodegen
    ./build.sh
    ./test.sh
    ./build-ios.sh
    ./build-ios.sh test

`build.sh` signs the debug build with the identity in `SIGN_IDENTITY`, and the app it makes has its own settings and accounts. `test.sh` runs the unit tests in several copies of the app at once, including playback against a small server that runs inside them. `build-ios.sh` does the same for the iPhone and iPad app in the simulator, one test at a time. With `test quick` it leaves out the ones in `Tests/nightly.txt`, which are slow and run on the Mac too. Pull requests do that, and all of them run every night. To put that app on a device, open `Bloom.xcodeproj`, pick your team for the `BloomMobile` target and run the `Bloom iOS` scheme. `release.sh` leaves an unsigned release build of the Mac app in `build`.

Pushing a tag like `v1.2.3` on `main` releases both apps. A tag like `v-mac-1.2.3` releases just the Mac app. The tag's message is the release notes.

The [Mac download](https://apps.moulik.dev/bloom-mac/) and its update feed use `MacRelease/apps.json`. The iPhone and iPad build uses the private Bloom listing in the root `apps.json`. Run `apps status` from the corresponding directory to check a release.

## Library downloads

In Settings → Account → Server downloads, Bloom on Mac, iPhone and iPad shows the download, import and library scan for each title. The speed and time left refer to the current step. Without the companion Bloom shows the progress Seerr has.

On Media, request managers with access to the whole library can choose Prioritize download from a title’s menu to give it first access to disk space and bandwidth. A lightning bolt marks high priority. The same menu restores normal priority. A manual pause or a lack of space can still hold up a download.

`Downloads` contains the optional companion for my Linux server. It uses Python 3.11 or later. The paths, mounts and local ports in `collector.py` and `server.py` match my setup. Run `python3 -B -m unittest discover -s Downloads` to test it.

I install the two Python files in `/srv/media-apps/hosting/bloom-transfers` and the user service in `~/.config/systemd/user` under the account that runs the media apps. Set `BLOOM_BIND` in `~/.config/bloom-transfers.env` to the address the web server can reach. Run `systemctl --user daemon-reload` and `systemctl --user enable --now bloom-transfers`. Set `BLOOM_TRANSFERS` to that address and port 8766 in the web deployment's Compose environment and deploy the web server. The app asks the Jellyfin address for `/bloom/transfers` with its existing sign-in.

## Web

    ./build-web.sh
    ./build-web.sh test
    ./deploy-web.sh
    ./deploy-web.sh back

These need Node. `build-web.sh` puts the pages in `build/web`. To work on them, run `JELLYFIN=http://your-server:8096 npm run dev` in `Web` and open `http://localhost:8100`.

Before the first deploy, set the SSH command, the directory on the web server and the Jellyfin address the container can reach. For example,

    git config --local bloom.webSSH 'ssh deploy@web.example.org'
    git config --local bloom.webFolder /srv/bloom-web
    git config --local bloom.webJellyfin http://jellyfin.example.org:8096

You can override these for a single deploy or rollback with `BLOOM_WEB_SSH`, `BLOOM_WEB_FOLDER` and `BLOOM_WEB_JELLYFIN`.

Host Bloom at the same address as the first Jellyfin server. Viewers can add other servers and addresses over HTTPS if those servers allow requests from Bloom's origin (CORS). `Web/server` has an nginx server for that, which runs beside the reverse proxy in Docker. The proxy sends it `/`, `/bloom/` and the first page of `/web/`, and sends everything else to Jellyfin as before. `Web/server/proxy.conf` is what goes into the proxy for that. While Bloom's server is off, Jellyfin's own pages come up instead. `deploy-web.sh` builds the pages, puts them on that machine and checks that they come up, and `deploy-web.sh back` returns to the version before.

To enable Seerr on the web and TVs, set `BLOOM_WEB_SEERR` to the Seerr address reachable from the web server when you run `./deploy-web.sh`. It remembers the address for later deployments. Set it to `off` to disable requests. Add the address that serves Bloom to the Jellyfin account on the TV, even if the TV usually connects over a local address. Each viewer signs in to Seerr through Jellyfin Quick Connect.

People sign in with their Jellyfin account. Administrators find "Admin dashboard" in the menu under their picture, which opens Jellyfin's own dashboard at `/web/`. Everything else at `/web/` leads to Bloom, so old bookmarks and links still work. `/web/?native` opens Jellyfin's own pages until the tab is closed. Jellyfin's apps, TVs and browsers that are too old for Bloom get Jellyfin's pages too.

I tested it in Chrome, in Safari on the iPhone simulator, and in the WebKit and Firefox builds that Playwright has. In the iPhone's own full screen player, picture subtitles don't show and styled ones lose their styles.

## Samsung TV

    ./build-tv.sh
    ./build-tv.sh test
    ./install-tv.sh 192.168.1.20

These need Node. `install-tv.sh` signs the app and puts it on the TV at that address. The TV first needs Developer mode: open Apps, press 1 2 3 4 5, turn it on, enter the address of the Mac you install from, and hold the power button until the TV restarts. TVs from 2023 on only accept a certificate from Samsung, so the script asks you to sign in to a Samsung account in a browser on that Mac. It keeps the certificates in `~/Library/Application Support/Bloom TV`, because the TV only updates an app that the same author signed.

On the remote, left and right move through a film, down goes to the subtitles and other options, and Back goes one step back. Hold OK on something in Continue watching or Next up to start it over, mark it as watched or take it out of the row. Hold it on an episode to mark it as watched, or on a recent search to remove it. Channel up and down change the channel in live TV.

I tested it on a 2021 QN90A and on Samsung's Tizen 10 emulator.

## LG TV

    ./build-tv.sh lg
    ./install-lg-tv.sh 192.168.1.20 PASSPHRASE

The first makes `build/tv-lg`, and the second packages it and puts it on the TV at that address. The TV first needs LG's Developer Mode app: install it from the TV's app store, sign in with an LG developer account, turn on Dev Mode and, after the restart, Key Server. The passphrase is in that app and only needed the first time. Dev Mode runs out after a while, and LG then removes the app, so extend it there now and then.

The remote's pointer works too. It highlights what it's on, a click opens it, holding it opens the menu, and the wheel scrolls. In a film, click the timeline to go to a place.

I haven't had it on an LG TV yet. I tested it in Chromium 68, the browser in LG's TVs from 2020, with a stand-in for the TV's own functions.

## Sony TV

    ./build-tv.sh sony
    ./install-sony-tv.sh 192.168.1.20

This needs Android's SDK and Java 17. It makes `build/tv-sony/Bloom.apk`, which also runs on other TVs with Android TV or Google TV. The TV first needs USB debugging: in Settings, open System, then About, press OK on the build number seven times, and turn it on in the developer options. The script keeps the key it signs with in `~/Library/Application Support/Bloom TV`, because the TV only updates an app that was signed with the same one.

I haven't had it on a Sony TV yet. I tested it on Google's Android TV 14 emulator.

## Code

- `App/API` talks to Jellyfin and Seerr.
- `App/Playback` has the queue, the player, what the server is told about them, and what other devices are playing. `Reserve` keeps the parts of a film that are needed soon, and `Foresight` decides which those are.
- `App/UI` has the pages, which the Mac, iPhone and iPad share.
- `App/Mac` and `App/Mobile` have what only one of them needs: windows, menus and updates on the Mac, and the tab bar and touch controls on iOS.
- `Activity` draws the downloads on the Lock Screen and in the Dynamic Island.
- `App/Convert` makes smaller copies of videos while they download.
- `App/Support` has accounts, settings, recent searches, requests, recommendations, downloads, the artwork cache and what is fetched ahead of time.
- `Web/src` is the web version, and `Web/server` is what serves it. Its folders have the same parts as the apps: `api`, `player`, `pages`, `ui`, and `state` for accounts and settings. `Web/src/viewers` opens books, photos and trailers.
- `TV/src` is the TV app, and `TV/install` signs it and puts it on a Samsung TV. `TV/lg` has what LG's package needs, and `TV/android` is the Android app around the same pages, with the player.
- `Wrapped` is the year in review. The apps, the web version and the TV app all show this one, and `moments.json` has its scenes and songs.
- `Packages/MPVUI` is a copy of [MPVUI](https://github.com/LePips/MPVUI) with changes to HDR brightness, Dolby audio seeking, audio sessions and subtitle placement, seeks that replace the one before, and a way to take single pictures from a file.

## Licences

MPVUI is under the MIT licence. The Mac app uses a [replaceable build of libmpv](MacRelease/Player/README.md) with GPL features disabled in mpv and FFmpeg. The iOS app still uses MPVUI's GPL build. Instrument Sans and Londrina Solid are under the SIL Open Font License.

The Android TV app contains ExoPlayer from AndroidX Media3, which is under the Apache License 2.0. The TV app comes with Arimo, Nunito Sans, Gelasio and Courier Prime for subtitles, which are under the SIL Open Font License, and with DejaVu Sans, which has [its own licence](TV/app/fonts/LICENSES.txt).

The web version contains hls.js and PDF.js, which are under the Apache License 2.0, Preact, fflate and libarchive.js, which are under the MIT licence, and libass as JASSUB builds it, which is under the LGPL 2.1 or later. Its decoders for Dolby and DTS sound come from Mediabunny, which is under the Mozilla Public License 2.0, and contain FFmpeg's, which are under the LGPL 2.1 or later. The Liberation Sans font that comes with it is under the SIL Open Font License.
