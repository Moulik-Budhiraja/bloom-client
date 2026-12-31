#!/bin/zsh
# Runs the unit tests in several copies of the app at once, or only the given ones, as in `./test.sh -only-testing:BloomTests/ModelTests`.
# `./test.sh build` only builds them, for run-tests.py.
# They're built outside Documents, where macOS would ask before letting the app read its own files.
set -e
cd ${0:A:h}
xcodegen generate --quiet
data=~/Library/Caches/Bloom-tests
# Building over a copy that's still running would leave macOS with an app it doesn't recognise.
if pgrep -qf "$data/Build/Products/Debug/Bloom.app"; then echo "Other tests are still running from $data." >&2; exit 1; fi
build() {
  xcodebuild -project Bloom.xcodeproj -scheme Bloom -configuration Debug -derivedDataPath $data \
    -destination 'platform=macOS,arch=arm64' CODE_SIGN_IDENTITY="${SIGN_IDENTITY:--}" DEVELOPMENT_TEAM= CODE_SIGN_STYLE=Manual ENABLE_HARDENED_RUNTIME=NO \
    COMPILER_INDEX_STORE_ENABLE=NO -collect-test-diagnostics never $@
}
if [[ $# > 0 && $1 != build ]]; then build $@ test; exit; fi
build -quiet build-for-testing
[[ $1 == build ]] || ./run-tests.py $data
