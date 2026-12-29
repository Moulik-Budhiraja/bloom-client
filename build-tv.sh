#!/bin/zsh
# Builds the Samsung TV app into build/tv, or runs its tests with `./build-tv.sh test`.
# It's built outside Documents, which macOS doesn't let its compiler read without asking.
set -e
cd ${0:A:h}
build=~/Library/Caches/Bloom-tv
mkdir -p $build
rsync -aL --delete --exclude node_modules --exclude build TV/ $build
(cd $build && npm ci --silent --no-fund --no-audit && if [[ $1 == test ]]; then npm test && cd install && npm ci --silent --no-fund --no-audit && npm test; else npm run --silent build; fi)
[[ $1 == test ]] || rsync -a --delete $build/build/ build/tv
