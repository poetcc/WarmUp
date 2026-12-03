#!/bin/zsh
set -eu
cd "${0:A:h:h}"
export CLANG_MODULE_CACHE_PATH="$PWD/.build/module-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/module-cache"
swift build -c release --disable-sandbox
APP="$PWD/dist/WarmUp.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/WarmUp "$APP/Contents/MacOS/WarmUp.next"
mv -f "$APP/Contents/MacOS/WarmUp.next" "$APP/Contents/MacOS/WarmUp"
swift scripts/make-icon.swift "$PWD/.build/WarmUp.iconset"
python3 scripts/pack-icon.py "$PWD/.build/WarmUp.iconset" "$APP/Contents/Resources/WarmUp.icns"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>WarmUp</string>
<key>CFBundleIdentifier</key><string>local.warmup.mac</string>
<key>CFBundleIconFile</key><string>WarmUp</string>
<key>CFBundleName</key><string>WarmUp</string>
<key>CFBundleDisplayName</key><string>WarmUp</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.4.0</string>
<key>CFBundleVersion</key><string>4</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSSupportsAutomaticTermination</key><false/>
</dict></plist>
PLIST
codesign --force --sign - "$APP"
print "Built: $APP"
