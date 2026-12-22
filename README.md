# Bloom

A Jellyfin client for macOS, written in Swift and SwiftUI. It plays files with mpv through macOS's own video output, and asks the server to convert a file only when it can't play it or you pick a lower quality.

It needs macOS 15 and an Apple silicon Mac. It works with Jellyfin 10.8 and later, and I tested it against 10.8.10 and 12.4.0.

## What it does

- Movies, shows, collections, playlists, music, audiobooks, books, comics, photos, live TV and recordings
- Audio and subtitle tracks, a second subtitle track, timing for both, subtitle search and subtitle files
- Chapters, preview images, skip intro and credits, the next episode, a sleep timer and speeds from 0.25x to 4x
- Picture in picture, AirPlay, SyncPlay, and remote control in both directions
- Downloads that play without a connection
- Several servers and accounts, Quick Connect, and a passcode for an account

## Building

    brew install xcodegen
    ./build.sh
    ./test.sh

`build.sh` signs the debug build with the identity in `SIGN_IDENTITY`, and the app it makes has its own settings and accounts. `test.sh` runs the unit tests, including playback against a small server that runs inside them. `release.sh` leaves an unsigned release build in `build`.

## Code

- `App/API` talks to the server.
- `App/Playback` has the queue, the player and what the server is told about them.
- `App/UI` has the pages.
- `App/Support` has accounts, settings, downloads and the artwork cache.
- `Packages/MPVUI` is a copy of [MPVUI](https://github.com/LePips/MPVUI) with changes to Dolby audio seeking, audio sessions and subtitle placement.

## Licences

MPVUI is under the MIT licence. The libmpv build it downloads is under the GPL, which also covers any copy of the app given to other people. Instrument Sans is under the SIL Open Font License.
