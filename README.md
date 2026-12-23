# Bloom

A Jellyfin client for the Mac, iPhone and iPad, written in Swift and SwiftUI. It plays files with mpv through the system's own video output, and asks the server to convert a file only when it can't play it or you pick a lower quality.

It needs macOS 15 on an Apple silicon Mac, or iOS 18. It works with Jellyfin 10.8 and later, and I tested it against 10.8.10 and 12.4.0.

## What it does

- Movies, shows, collections, playlists, music, audiobooks, books, comics, photos, live TV and recordings
- Audio and subtitle tracks, a second subtitle track, timing for both, subtitle search and subtitle files
- Chapters, pictures along the timeline for every file, skip intro and credits, the next episode, a sleep timer and speeds from 0.25x to 4x
- Picture in picture, AirPlay, SyncPlay, and remote control in both directions
- Downloads that play without a connection
- Several servers and accounts, Quick Connect, and a passcode for an account
- On the iPhone and iPad, gestures in the player: double-tap to skip, drag to scrub or change brightness and volume, pinch to fill, hold for 2x

## Building

    brew install xcodegen
    ./build.sh
    ./test.sh
    ./build-ios.sh
    ./build-ios.sh test

`build.sh` signs the debug build with the identity in `SIGN_IDENTITY`, and the app it makes has its own settings and accounts. `test.sh` runs the unit tests, including playback against a small server that runs inside them. `build-ios.sh` does the same for the iPhone and iPad app in the simulator. To put that app on a device, open `Bloom.xcodeproj`, pick your team for the `BloomMobile` target and run the `Bloom iOS` scheme. `release.sh` leaves an unsigned release build of the Mac app in `build`.

Pushing a tag like `v1.2.3` on `main` releases both apps to [apps.moulik.dev](https://apps.moulik.dev). `release.yml` signs them and `apps.json` describes the builds, using `release.sh` for the Mac and `release-ios.sh` for iOS. The tag's message is the release notes. Installed copies on the Mac, iPhone and iPad then offer the new version.

## Code

- `App/API` talks to the server.
- `App/Playback` has the queue, the player and what the server is told about them.
- `App/UI` has the pages, which the Mac, iPhone and iPad share.
- `App/Mac` and `App/Mobile` have what only one of them needs: windows, menus and updates on the Mac, and the tab bar and touch controls on iOS.
- `App/Support` has accounts, settings, downloads, the artwork cache and what is fetched ahead of time.
- `Packages/MPVUI` is a copy of [MPVUI](https://github.com/LePips/MPVUI) with changes to Dolby audio seeking, audio sessions and subtitle placement, and a way to take single pictures from a file.

## Licences

MPVUI is under the MIT licence. The libmpv build it downloads is under the GPL, which also covers any copy of the app given to other people. Instrument Sans is under the SIL Open Font License.
