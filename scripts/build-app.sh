#!/bin/zsh
set -eu
cd "${0:A:h:h}"
export CLANG_MODULE_CACHE_PATH="$PWD/.build/module-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/module-cache"
version="${WARMUP_VERSION:-0.4.2}"
build_number="${WARMUP_BUILD_NUMBER:-6}"
sign_identity="${WARMUP_SIGN_IDENTITY:--}"
update_key="${WARMUP_UPDATE_PUBLIC_KEY:-}"
update_feed="${WARMUP_UPDATE_FEED_URL:-}"
if [[ -n "$update_key" && -z "$update_feed" ]]; then
  update_feed="https://github.com/poetcc/WarmUp/releases/latest/download/appcast.xml"
fi
python3 - "$version" "$build_number" "$update_feed" "$update_key" <<'PY'
import base64
import binascii
import re
import sys
from urllib.parse import urlsplit

version, number, feed, key = sys.argv[1:]
if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version) or not re.fullmatch(r"[1-9][0-9]*", number):
    sys.exit("Use a three-part WARMUP_VERSION and a positive WARMUP_BUILD_NUMBER.")
if feed or key:
    url = urlsplit(feed)
    try:
        valid_key = len(base64.b64decode(key, validate=True)) == 32
    except binascii.Error:
        valid_key = False
    if url.scheme != "https" or not url.hostname or url.username or url.password or not valid_key:
        sys.exit("Updates require an HTTPS feed and a 32-byte Sparkle EdDSA public key.")
PY

swift build -c release --disable-sandbox
mkdir -p dist
destination="$PWD/dist/WarmUp.app"
staging=$(mktemp -d "$PWD/dist/.warmup.XXXXXX")
trap 'if [[ -d "$staging/previous.app" && ! -e "$destination" ]]; then mv "$staging/previous.app" "$destination"; fi; rm -rf "$staging"' EXIT
APP="$staging/WarmUp.app"
framework="$APP/Contents/Frameworks/Sparkle.framework"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp .build/release/WarmUp "$APP/Contents/MacOS/WarmUp"
ditto .build/release/Sparkle.framework "$framework"
sparkle_licenses=(.build/artifacts/*/Sparkle/LICENSE(N))
cp "${sparkle_licenses[1]}" "$APP/Contents/Resources/Sparkle-LICENSE.txt"
swift scripts/make-icon.swift "$PWD/.build/WarmUp.iconset"
python3 scripts/pack-icon.py "$PWD/.build/WarmUp.iconset" "$APP/Contents/Resources/WarmUp.icns"
plist="$APP/Contents/Info.plist"
cat > "$plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>WarmUp</string>
<key>CFBundleIdentifier</key><string>local.warmup.mac</string>
<key>CFBundleIconFile</key><string>WarmUp</string>
<key>CFBundleName</key><string>WarmUp</string>
<key>CFBundleDisplayName</key><string>WarmUp</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$version</string>
<key>CFBundleVersion</key><string>$build_number</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSSupportsAutomaticTermination</key><false/>
</dict></plist>
PLIST
if [[ -n "$update_feed" ]]; then
  python3 - "$plist" "$update_feed" "$update_key" <<'PY'
import plistlib
import sys
from pathlib import Path

path, feed, key = sys.argv[1:]
plist_path = Path(path)
settings = plistlib.loads(plist_path.read_bytes())
settings.update(
    SUFeedURL=feed,
    SUPublicEDKey=key,
    SUEnableAutomaticChecks=True,
    SUAllowsAutomaticUpdates=True,
    SUAutomaticallyUpdate=False,
    SUVerifyUpdateBeforeExtraction=True,
    SURequireSignedFeed=True,
    SUSignedFeedFailureExpirationInterval=0,
)
plist_path.write_bytes(plistlib.dumps(settings))
PY
fi
if [[ "$sign_identity" == "-" ]]; then
  codesign --force --sign - "$APP"
else
  sparkle="$framework/Versions/Current"
  for service in "$sparkle"/XPCServices/*.xpc(N); do
    codesign --force --options runtime --timestamp --preserve-metadata=entitlements --sign "$sign_identity" "$service"
  done
  for component in "$sparkle/Autoupdate" "$sparkle/Updater.app" "$framework" "$APP"; do
    codesign --force --options runtime --timestamp --sign "$sign_identity" "$component"
  done
fi
codesign --verify --deep --strict "$APP"
if [[ -e "$destination" ]]; then mv "$destination" "$staging/previous.app"; fi
mv "$APP" "$destination"
print "Built: $destination"
