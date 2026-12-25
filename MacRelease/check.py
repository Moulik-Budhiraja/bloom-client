"""Check the release layout and the actual Mac bundle before signing."""
import json
import pathlib
import plistlib
import sys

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
for file in bundle.rglob("*"):
    if file.is_symlink() or not file.is_file():
        continue
    if file.suffix in {".ipa", ".mobileprovision"} or b"apps.moulik.dev/bloom/" in file.read_bytes():
        sys.exit(f"Private release content in {file.name}")
