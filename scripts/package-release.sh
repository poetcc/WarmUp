#!/bin/zsh
set -eu
cd "${0:A:h:h}"

app="$PWD/dist/WarmUp.app"
plist="$app/Contents/Info.plist"
feed="https://github.com/poetcc/WarmUp/releases/latest/download/appcast.xml"
account="${WARMUP_SPARKLE_ACCOUNT:-local.warmup.mac}"

codesign --verify --deep --strict "$app"
signing_details=$(codesign --display --verbose=4 "$app" 2>&1)
if [[ "$signing_details" != *"Authority=Developer ID Application: "* ]]; then
  print -u2 'WarmUp.app needs a Developer ID Application signature for public distribution.'
  exit 1
fi
notary_profile="${WARMUP_NOTARY_PROFILE:?Set WARMUP_NOTARY_PROFILE to a stored notarytool profile.}"
sign_identity="${WARMUP_SIGN_IDENTITY:?Set WARMUP_SIGN_IDENTITY to the Developer ID Application signing identity.}"
signing_tools=(.build/artifacts/*/Sparkle/bin/generate_keys(N))
sparkle_bin="${signing_tools[1]:h}"
bundle_key=$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' "$plist")
if [[ "$("$sparkle_bin/generate_keys" --account "$account" -p)" != "$bundle_key" ||
      "$(/usr/libexec/PlistBuddy -c 'Print :SUFeedURL' "$plist")" != "$feed" ||
      "$(/usr/libexec/PlistBuddy -c 'Print :SURequireSignedFeed' "$plist")" != true ]]; then
  print -u2 'The app update key, feed, or signed-feed configuration does not match the release.'
  exit 1
fi
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist")
tag="v$version"
output="$PWD/dist/releases/$tag"
if [[ -e "$output" ]]; then
  print -u2 "Release files already exist at $output"
  exit 1
fi

staging=$(mktemp -d "$PWD/dist/.release.XXXXXX")
trap 'rm -rf -- "$staging"' EXIT
mkdir "$staging/payload" "$staging/assets"
payload="$staging/payload"
assets="$staging/assets"

notarize() {
  local archive="$1" response
  response=$(xcrun notarytool submit "$archive" --keychain-profile "$notary_profile" --wait --output-format json)
  python3 -c 'import json, sys; result = json.load(sys.stdin); print(result); sys.exit(result.get("status") != "Accepted")' <<< "$response"
}

ditto "$app" "$payload/WarmUp.app"
ditto -c -k --keepParent "$payload/WarmUp.app" "$staging/notarize-app.zip"
notarize "$staging/notarize-app.zip"
xcrun stapler staple "$payload/WarmUp.app"
xcrun stapler validate "$payload/WarmUp.app"
codesign --verify --deep --strict "$payload/WarmUp.app"

# Keep the existing website download URL working.
cp LICENSE "$payload/LICENSE"
ditto -c -k "$payload" "$assets/WarmUp-macOS.zip"
ln -s /Applications "$payload/Applications"
dmg="$assets/WarmUp-macOS.dmg"
hdiutil create -volname WarmUp -srcfolder "$payload" -format UDZO "$dmg"
codesign --force --timestamp --sign "$sign_identity" "$dmg"
notarize "$dmg"
xcrun stapler staple "$dmg"
xcrun stapler validate "$dmg"
codesign --verify --strict "$dmg"

# Build the feed from the final notarized bytes. The ZIP is the website download.
mkdir "$staging/feed"
ln "$dmg" "$staging/feed/${dmg:t}"
"$sparkle_bin/generate_appcast" --account "$account" --maximum-deltas 0 \
  --download-url-prefix "https://github.com/poetcc/WarmUp/releases/download/$tag/" "$staging/feed"
mv "$staging/feed/appcast.xml" "$assets/appcast.xml"
mkdir -p "${output:h}"
mv "$assets" "$output"
print "$output"
