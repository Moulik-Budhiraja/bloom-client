# Bloom for Mac

The Mac app loads a separate Libmpv framework at runtime. It uses mpv and FFmpeg with GPL features disabled. The Mac build omits Samba, which FFmpeg requires GPLv3 to use. Bloom connects to Jellyfin over HTTP or HTTPS.

[Download the playback source code](https://files.moulik.dev/raw/gzyX9td) for this framework, including the library sources, patches, build instructions and licenses. The SHA-256 digest of the ZIP is `8e2bd4f802e0529f1121dd6e964e738245f6acd0d9b51a93fe9bd718f6ec3ee2`.

## Rebuild the library

On an Apple silicon Mac with Xcode 26.2, Homebrew Python 3.11, shaderc 2026.5 and NASM 3.02, run the following from this directory.

    ./rebuild.sh "$PWD/build"

The script checks the source archive, applies the Mac changes to MPVUI 0.12.0 and builds the arm64 framework. MPVUI records the source revisions, patches and dependencies in Build/Inputs.lock.json. Its native tests import and initialize the framework before the script copies the archive to build/Libmpv-LGPL.zip.

To change the library, edit the sources or patches in the build directory, update any changed patch checksums in Build/Inputs.lock.json and repeat the native build steps. The library needs the MPVUI extensions for Apple's video output, subtitles and media conversion.

## Use a replacement

Work on a copy of Bloom. Quit the copy, replace the Libmpv framework with a compatible one and sign the copy locally. For example, from a directory containing Bloom.app and a rebuilt Libmpv.xcframework, run

    ditto Libmpv.xcframework/macos-arm64/Libmpv.framework Bloom.app/Contents/Frameworks/Libmpv.framework
    codesign --force --sign - Bloom.app/Contents/Frameworks/Libmpv.framework
    codesign --force --sign - Bloom.app

A local signature changes the app's identity. macOS may ask for permissions again, and accounts saved by the original app may be unavailable. Installing an update replaces the framework.
