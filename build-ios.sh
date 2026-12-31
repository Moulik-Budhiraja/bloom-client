#!/bin/zsh
# Builds the iPhone and iPad app for the simulator, or runs its tests with `./build-ios.sh test`.
# `./build-ios.sh test quick` leaves out those in Tests/nightly.txt. They're slow, and the Mac's tests have them too.
# It's built outside Documents, which macOS doesn't let the simulator read without asking.
set -e
cd ${0:A:h}
xcodegen generate --quiet
build=~/Library/Caches/Bloom-ios
if [[ $1 == test ]]; then
  simulator=${SIMULATOR:-iPhone 17 Pro} skipped=()
  [[ $2 == quick ]] && skipped=(-skip-testing:BloomMobileTests/${^${(f)"$(<Tests/nightly.txt)"}})
  # It takes most of a minute to start, which it can do while the tests are built.
  xcrun simctl boot $simulator 2>/dev/null &
  xcodebuild -project Bloom.xcodeproj -scheme "Bloom iOS" -configuration Debug -derivedDataPath $build ARCHS=arm64 CODE_SIGN_IDENTITY=- COMPILER_INDEX_STORE_ENABLE=NO \
    -destination "platform=iOS Simulator,name=$simulator" -parallel-testing-enabled NO -collect-test-diagnostics never $skipped test
else
  xcodebuild -project Bloom.xcodeproj -scheme "Bloom iOS" -configuration Debug -derivedDataPath $build ARCHS=arm64 CODE_SIGN_IDENTITY=- \
    -destination 'generic/platform=iOS Simulator' -quiet build
  echo "$build/Build/Products/Debug-iphonesimulator/Bloom.app"
fi
