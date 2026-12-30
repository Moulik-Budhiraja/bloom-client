#!/bin/zsh
# Builds the app for LG's TVs and installs it: ./install-lg-tv.sh <the TV's address> [passphrase]
# The TV has to be on, with LG's Developer Mode app open and signed in, and Dev Mode and Key Server on. The passphrase is in that app, and only needed the first time.
set -e
cd ${0:A:h}
[[ -n $1 ]] || { print "Usage: ./install-lg-tv.sh <the TV's address> [passphrase]"; exit 1 }
./build-tv.sh lg
tool=~/Library/Caches/Bloom-tv-lg
mkdir -p $tool
# LG's own tools.
[[ -x $tool/node_modules/.bin/ares-install ]] || npm install --prefix $tool --silent --no-fund --no-audit @webos-tools/cli@3.2.6
ares=$tool/node_modules/.bin
name=bloom-${1//./-}
if [[ -n $2 ]]; then
  $ares/ares-setup-device --remove $name >/dev/null 2>&1 || true
  $ares/ares-setup-device --add $name --info "{'host':'$1','port':'9922','username':'prisoner'}"
  $ares/ares-novacom --device $name --getkey --passphrase $2
fi
rm -f build/*.ipk(N)
$ares/ares-package --no-minify build/tv-lg --outdir build
$ares/ares-install --device $name build/dev.moulik.bloom.tv_*_all.ipk
$ares/ares-launch --device $name dev.moulik.bloom.tv
