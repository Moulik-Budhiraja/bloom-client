#!/bin/zsh
set -eu
cd ${0:A:h}
../release.sh
./Player/notices.sh
python3 check.py ../build/Bloom.app
mkdir -p build
rm -rf build/Bloom.app
mv ../build/Bloom.app build/
cp ../App/Bloom.entitlements build/
