#!/bin/bash
# Rebuild the macOS dynamic framework from MPVUI's locked sources.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
work=${1:?Pass an empty directory on a Mac with Xcode 26.2, shaderc 2026.5, nasm 3.02 and Homebrew python@3.11}
mkdir -p "$work"
cd "$work"
[[ -z $(ls -A) ]] || { echo 'Choose an empty build directory.' >&2; exit 1; }
curl -fLsS --retry 3 https://codeload.github.com/LePips/MPVUI/tar.gz/0.12.0 -o MPVUI.tar.gz
echo "1e656cec18c227d9d90fa5d036fbddecd16a72fc1e17692b229d019f38977a77  MPVUI.tar.gz" | shasum -a 256 -c -
tar -xzf MPVUI.tar.gz --strip-components 1
patch -p1 < "$here/lgpl.patch"
export DEVELOPER_DIR=${DEVELOPER_DIR:-$(xcode-select -p)}
swift build -c debug --package-path Build --scratch-path .build/tools -j 4
builder=.build/tools/debug/mpvbuild
"$builder" --root "$PWD" doctor --bootstrap
"$builder" --root "$PWD" build --slices macos --arch arm64 --jobs 6
store=.build/mpvbuild
ffmpeg="$store/products/ffmpeg/macos-arm64"
mpv="$store/products/mpv/macos-arm64"
grep -Fx '#define FFMPEG_LICENSE "LGPL version 3 or later"' "$ffmpeg"/*/config.h
for feature in GPL GPLV3 NONFREE LIBSMBCLIENT; do
    grep -Fx "#define CONFIG_$feature 0" "$ffmpeg"/*/config.h
done
grep -Fx '#define HAVE_GPL 0' "$mpv"/*/configuration.h
cp "$store/candidates/latest/Libmpv.xcframework.zip" Libmpv-LGPL.zip
echo "Built $PWD/Libmpv-LGPL.zip"
