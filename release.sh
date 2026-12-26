#!/bin/zsh
# Leaves an unsigned release build at build/Bloom.app. The release workflow sets VERSION and BUILD, then signs it.
set -e
cd ${0:A:h}
feed=https://apps.moulik.dev/bloom-mac/appcast.xml
VERSION=${VERSION:-0.0.1} BUILD=${BUILD:-1}
command -v xcodegen >/dev/null || brew install xcodegen
xcodegen generate --quiet
rm -rf build/Bloom.xcarchive build/Bloom.app
xcodebuild archive -project Bloom.xcodeproj -scheme Bloom -configuration Release -derivedDataPath build/release -archivePath build/Bloom.xcarchive \
  -destination 'generic/platform=macOS' ARCHS=arm64 MARKETING_VERSION=$VERSION CURRENT_PROJECT_VERSION=$BUILD \
  UPDATE_FEED="$feed" UPDATE_KEY="${UPDATE_KEY:-}" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY= -quiet
ditto build/Bloom.xcarchive/Products/Applications/Bloom.app build/Bloom.app
echo build/Bloom.app
