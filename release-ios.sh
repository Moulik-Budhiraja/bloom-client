#!/bin/zsh
# Leaves an unsigned release archive of the iPhone and iPad app at build/Bloom-iOS.xcarchive. The release workflow sets VERSION and BUILD, then signs it.
set -e
cd ${0:A:h}
VERSION=${VERSION:-0.0.1} BUILD=${BUILD:-1}
command -v xcodegen >/dev/null || brew install xcodegen
xcodegen generate --quiet
rm -rf build/Bloom-iOS.xcarchive
xcodebuild archive -project Bloom.xcodeproj -scheme "Bloom iOS" -configuration Release -derivedDataPath build/release-ios -archivePath build/Bloom-iOS.xcarchive \
  -destination 'generic/platform=iOS' MARKETING_VERSION=$VERSION CURRENT_PROJECT_VERSION=$BUILD UPDATE_FEED="${UPDATE_FEED_IOS:-}" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY= -quiet
# The Lock Screen's download progress needs a signing profile of its own, which doesn't exist yet. Take this out once it does.
rm -rf build/Bloom-iOS.xcarchive/Products/Applications/Bloom.app/PlugIns
echo build/Bloom-iOS.xcarchive
