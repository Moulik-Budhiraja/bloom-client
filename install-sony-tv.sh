#!/bin/zsh
# Builds the app for Sony's and other Android TVs and installs it: ./install-sony-tv.sh <the TV's address>
# The TV has to be on, with USB debugging on in its developer options. It asks once whether this Mac may.
set -e
cd ${0:A:h}
[[ -n $1 ]] || { print "Usage: ./install-sony-tv.sh <the TV's address>"; exit 1 }
./build-tv.sh sony
adb=${ANDROID_HOME:-~/Library/Android/sdk}/platform-tools/adb
where=$1
[[ $where == *:* || $where == emulator-* ]] || where=$1:5555
[[ $where == emulator-* ]] || $adb connect $where
$adb -s $where wait-for-device
$adb -s $where install -r build/tv-sony/Bloom.apk
$adb -s $where shell am start -n dev.moulik.bloom.tv/.MainActivity
