#!/bin/zsh
# Builds the web version into build/web, or checks its types and runs its tests with `./build-web.sh test`.
# It's built outside Documents, which macOS doesn't let its compiler read without asking.
set -e
cd ${0:A:h}
if [[ $1 == test ]]; then node Web/check-mac.mjs; fi
build=~/Library/Caches/Bloom-web
mkdir -p $build
# Wrapped/ is linked into both this one and the TV's, and has to come along.
rsync -aL --delete --exclude node_modules --exclude build Web/ $build
(cd $build && npm ci --silent --no-fund --no-audit && if [[ $1 == test ]]; then npm run --silent check && npm test --silent; else npm run --silent build; fi)
[[ $1 == test ]] || rsync -a --delete $build/build/web/ build/web
