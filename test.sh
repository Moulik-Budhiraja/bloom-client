#!/bin/zsh
# Runs the unit tests. They're built outside Documents, where macOS would ask before letting the app read its own files.
set -e
cd ${0:A:h}
xcodegen generate --quiet
xcodebuild -project Bloom.xcodeproj -scheme Bloom -configuration Debug -derivedDataPath ~/Library/Caches/Bloom-tests \
  -destination 'platform=macOS,arch=arm64' CODE_SIGN_IDENTITY="${SIGN_IDENTITY:--}" DEVELOPMENT_TEAM= CODE_SIGN_STYLE=Manual ENABLE_HARDENED_RUNTIME=NO \
  -collect-test-diagnostics never $@ test
