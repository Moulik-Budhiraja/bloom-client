#!/bin/zsh
# Builds the iPhone and iPad app for the simulator, or runs its tests in several simulators at once with `./build-ios.sh test`.
# It's built outside Documents, which macOS doesn't let the simulator read without asking.
set -e
cd ${0:A:h}
xcodegen generate --quiet
build=~/Library/Caches/Bloom-ios
if [[ $1 == test ]]; then
  ./run-tests.py --prepare $build "${SIMULATOR:-iPhone 17 Pro}" &
  xcodebuild -project Bloom.xcodeproj -scheme "Bloom iOS" -configuration Debug -derivedDataPath $build ARCHS=arm64 CODE_SIGN_IDENTITY=- \
    -destination 'generic/platform=iOS Simulator' -quiet build-for-testing
  wait $!
  ./run-tests.py $build BloomMobileTests ${COPIES:-3} --simulators
else
  xcodebuild -project Bloom.xcodeproj -scheme "Bloom iOS" -configuration Debug -derivedDataPath $build ARCHS=arm64 CODE_SIGN_IDENTITY=- \
    -destination 'generic/platform=iOS Simulator' -quiet build
  echo "$build/Build/Products/Debug-iphonesimulator/Bloom.app"
fi
