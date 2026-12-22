#!/bin/zsh
# Builds a signed debug copy into build/. Pass "release" for an optimised one.
set -e
cd ${0:A:h}
config=Debug; [[ $1 == release ]] && config=Release
xcodegen generate --quiet
xcodebuild -project Bloom.xcodeproj -scheme Bloom -configuration $config -derivedDataPath build/derived \
  -destination 'platform=macOS,arch=arm64' CODE_SIGN_IDENTITY="${SIGN_IDENTITY:-Developer ID Application}" DEVELOPMENT_TEAM=242F463YCQ CODE_SIGN_STYLE=Manual \
  -quiet ${@:2} build
echo "build/derived/Build/Products/$config/Bloom.app"
