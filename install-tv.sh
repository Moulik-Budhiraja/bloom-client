#!/bin/zsh
# Builds the Samsung TV app and installs it: ./install-tv.sh <the TV's address>
# The TV has to be on, with Developer mode on for this Mac (in Apps, press 1 2 3 4 5).
set -e
cd ${0:A:h}
[[ -n $1 ]] || { print "Usage: ./install-tv.sh <the TV's address>"; exit 1 }
./build-tv.sh
tool=~/Library/Caches/Bloom-tv-install
mkdir -p $tool
rsync -a --delete --exclude node_modules TV/install/ $tool
cd $tool
npm ci --silent --no-fund --no-audit
node install.js ~/Library/Caches/Bloom-tv/build "$@"
