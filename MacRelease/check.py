"""Check the release layout and the actual Mac bundle before signing."""
import hashlib
import json
import pathlib
import plistlib
import subprocess
import sys
import uuid
import zipfile

root = pathlib.Path(__file__).resolve().parent.parent
mac = json.loads((root / "MacRelease/apps.json").read_text())
mobile = json.loads((root / "apps.json").read_text())
if (mobile["app"], set(mobile["builds"])) != ("bloom", {"ios"}):
    sys.exit("The private Bloom entry must only publish iOS.")
if (mac["app"], set(mac["builds"])) != ("bloom-mac", {"mac"}):
    sys.exit("The public Bloom entry must only publish macOS.")

bundle = pathlib.Path(sys.argv[1])
expected = f'{mac["remote"]["url"]}/{mac["app"]}/appcast.xml'
info = plistlib.loads((bundle / "Contents/Info.plist").read_bytes())
if info.get("SUFeedURL") != expected or "BloomUpdateFeed" in info:
    sys.exit("The release must use the public Mac update feed.")

# Both platforms use the same framework name. Check what Xcode actually embedded.
archive = root / "Packages/MPVUI/Libmpv-LGPL.zip"
if hashlib.sha256(archive.read_bytes()).hexdigest() != "53cf18060708a7575f3220ed785b9aa798448ee54ba226a39ecae951b97748e2":
    sys.exit("Review the rebuilt Mac player before updating its checksum.")
with zipfile.ZipFile(archive) as package:
    record = json.loads(package.read("Libmpv.xcframework/build-record.json"))
    inputs = record["combinedInputs"]["macos/arm64"]
    if "Libsmbclient" in inputs or not {"mpv", "avcodec"} <= inputs.keys():
        sys.exit("Unexpected dependencies in the Mac player.")
    notices = package.read("Libmpv.xcframework/SOURCE_NOTICES.txt")
    original = package.read("Libmpv.xcframework/macos-arm64/Libmpv.framework/Versions/A/Libmpv")
resources = bundle / "Contents/Resources"
licenses = resources / "Licenses"
if (licenses / "Libmpv.txt").read_bytes() != notices:
    sys.exit("Missing or outdated playback licenses.")
for name in ("AVFoundation.md", "codecs.txt", "graphics.txt", "subtitles.txt", "tls.txt"):
    source = root / "MacRelease/Player/Licenses" / name
    if not source.stat().st_size or (licenses / name).read_bytes() != source.read_bytes():
        sys.exit(f"Missing or outdated license file: {name}")
for name in ("MPVUI.txt", "Sparkle.txt", "lgpl.patch", "rebuild.sh"):
    if not (licenses / name).stat().st_size:
        sys.exit(f"Missing playback or update information: {name}")
if (resources / "Fonts/InstrumentSans-OFL.txt").read_bytes() != (root / "App/Fonts/InstrumentSans-OFL.txt").read_bytes():
    sys.exit("Missing or outdated Instrument Sans license.")
for page in (resources / "Credits.html", licenses / "Playback.md"):
    if "https://files.moulik.dev/raw/gzyX9td" not in page.read_text():
        sys.exit(f"Missing playback source link in {page.name}.")
player = bundle / "Contents/Frameworks/Libmpv.framework/Libmpv"
binary = player.read_bytes()
# Stripping and signing change the bytes but preserve the Mach-O UUID.
identity = subprocess.check_output(["dwarfdump", "--uuid", player], text=True).split()[1]
if uuid.UUID(identity).bytes not in original:
    sys.exit("The embedded framework does not match the reviewed Mac build.")
if b"-Dgpl=false" not in binary or b"-Dgpl=true" in binary or b"libsmbclient" in binary:
    sys.exit("Bloom for Mac requires the LGPL build of libmpv.")
links = subprocess.check_output(["otool", "-L", bundle / "Contents/MacOS/Bloom"])
if b"@rpath/Libmpv.framework/" not in links:
    sys.exit("Bloom must load libmpv as a separate framework.")
for file in bundle.rglob("*"):
    if file.is_symlink() or not file.is_file():
        continue
    if file.suffix in {".ipa", ".mobileprovision"} or b"apps.moulik.dev/bloom/" in file.read_bytes():
        sys.exit(f"Private release content in {file.name}")
