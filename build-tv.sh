#!/bin/zsh
# Builds the TV app: ./build-tv.sh for Samsung's TVs into build/tv, ./build-tv.sh lg into build/tv-lg, and ./build-tv.sh sony into build/tv-sony, which is for other Android TVs too. `./build-tv.sh test` runs its tests.
# It's built outside Documents, which macOS doesn't let its compiler read without asking.
set -e
cd ${0:A:h}
what=${1:-samsung}
[[ $what == (samsung|lg|sony|test) ]] || { print "Usage: ./build-tv.sh [samsung|lg|sony|test]"; exit 1 }
repo=$PWD
build=~/Library/Caches/Bloom-tv
mkdir -p $build
rsync -aL --delete --exclude node_modules --exclude 'build*/' --exclude .gradle TV/ $build
cd $build
npm ci --silent --no-fund --no-audit
if [[ $what == test ]]; then
  npm test
  # The same pages for the other makes have to come out too.
  node build.mjs lg
  node build.mjs android
  cd install && npm ci --silent --no-fund --no-audit && npm test
  exit
fi
mkdir -p $repo/build
if [[ $what == samsung ]]; then
  npm run --silent build
  rsync -a --delete build/ $repo/build/tv
elif [[ $what == lg ]]; then
  node build.mjs lg
  rsync -a --delete build-lg/ $repo/build/tv-lg
else
  export ANDROID_HOME=${ANDROID_HOME:-~/Library/Android/sdk}
  [[ -d $ANDROID_HOME/platforms ]] || { print "This needs Android's SDK in $ANDROID_HOME. Get it with Android Studio."; exit 1 }
  if [[ -z $JAVA_HOME ]]; then
    for one in /opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home "/Applications/Android Studio.app/Contents/jbr/Contents/Home"; do [[ -d $one ]] && export JAVA_HOME=$one && break; done
  fi
  # A TV only updates an app that was signed with the same key, so it's made once and kept.
  keys=~/Library/Application\ Support/Bloom\ TV
  mkdir -p $keys && chmod 700 $keys
  if [[ ! -f $keys/android.p12 ]]; then
    (umask 077; openssl rand -hex 24 > $keys/android-password)
    BLOOM_KEY_PASSWORD=$(<$keys/android-password) ${JAVA_HOME:+$JAVA_HOME/bin/}keytool -genkeypair -keystore $keys/android.p12 -storetype PKCS12 -storepass:env BLOOM_KEY_PASSWORD -alias bloom -keyalg RSA -keysize 3072 -validity 18250 -dname CN=Bloom 2>/dev/null
    chmod 600 $keys/android.p12
  fi
  node build.mjs android
  (cd android && BLOOM_KEY_PASSWORD=$(<$keys/android-password) ./gradlew -q assembleRelease -PbloomVersion=$(node -p "require('../package.json').version") -PbloomPages=$build/build-android -PbloomKey=$keys/android.p12)
  mkdir -p $repo/build/tv-sony
  cp android/app/build/outputs/apk/release/app-release.apk $repo/build/tv-sony/Bloom.apk
  print "The Android app is in $repo/build/tv-sony/Bloom.apk"
fi
