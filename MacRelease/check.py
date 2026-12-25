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
if (bundle / "Contents/Resources/Licenses/Libmpv.txt").read_bytes() != notices:
    sys.exit("Missing or outdated playback licenses.")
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
