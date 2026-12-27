#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
resources=build/Bloom.app/Contents/Resources
licenses="$resources/Licenses"
mkdir -p "$licenses"
cat > "$resources/Credits.html" <<'HTML'
<p>Bloom plays media with libmpv and FFmpeg under the GNU Lesser General Public License, version 3. See Licenses in the app’s Resources folder for the license texts and instructions for replacing the library.</p>
<p><a href="https://files.moulik.dev/raw/gzyX9td">Download the playback libraries’ source code and build instructions</a></p>
<p>MPVUI © 2026 Ethan Pippin, MIT License.</p>
HTML
unzip -p Packages/MPVUI/Libmpv-LGPL.zip Libmpv.xcframework/SOURCE_NOTICES.txt > "$licenses/Libmpv.txt"
cp Packages/MPVUI/LICENSE "$licenses/MPVUI.txt"
cp build/release/SourcePackages/checkouts/Sparkle/LICENSE "$licenses/Sparkle.txt"
cp MacRelease/Player/README.md "$licenses/Playback.md"
cp MacRelease/Player/{lgpl.patch,rebuild.sh} "$licenses/"
cp MacRelease/Player/Licenses/* "$licenses/"
