#!/bin/bash
# Builds an ad-hoc signed, universal Cafe.app next to this script.
# Override the bundle ID with: BUNDLE_ID=com.example.Cafe ./build.sh
set -euo pipefail
cd "$(dirname "$0")"

VERSION="1.3"
MIN_MACOS="13.0"
BUNDLE_ID="${BUNDLE_ID:-io.github.yc-codes.Cafe}"
OUTPUT="$PWD/Cafe.app"

if [[ ! "$BUNDLE_ID" =~ ^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$ ]]; then
    echo "Invalid BUNDLE_ID: $BUNDLE_ID" >&2
    exit 1
fi

# Build in a temporary folder so a failed build leaves the existing app alone.
work=$(mktemp -d)
cleanup() {
    if [[ -d "$work/previous.app" && ! -e "$OUTPUT" ]]; then
        mv "$work/previous.app" "$OUTPUT" || return
    fi
    rm -rf "$work"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

app="$work/Cafe.app"
resources="$app/Contents/Resources"
mkdir -p "$app/Contents/MacOS" "$resources"

for arch in arm64 x86_64; do
    echo "Compiling ${arch}…"
    swiftc -target "$arch-apple-macos$MIN_MACOS" -O main.swift -o "$work/Cafe-$arch"
done
lipo -create "$work/Cafe-arm64" "$work/Cafe-x86_64" -output "$app/Contents/MacOS/Cafe"

cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key>            <string>Cafe</string>
  <key>CFBundleDisplayName</key>     <string>Cafe</string>
  <key>CFBundleIdentifier</key>      <string>$BUNDLE_ID</string>
  <key>CFBundleVersion</key>         <string>$VERSION</string>
  <key>CFBundleShortVersionString</key> <string>$VERSION</string>
  <key>CFBundleIconFile</key>        <string>Cafe.icns</string>
  <key>CFBundlePackageType</key>     <string>APPL</string>
  <key>CFBundleExecutable</key>      <string>Cafe</string>
  <key>LSUIElement</key>            <true/>
  <key>LSMinimumSystemVersion</key>  <string>$MIN_MACOS</string>
</dict>
</plist>
PLIST
plutil -lint -s "$app/Contents/Info.plist"

echo "Creating icon…"
mkdir "$work/Cafe.iconset"
swift make-icon.swift "$work/Cafe.iconset"
iconutil -c icns "$work/Cafe.iconset" -o "$resources/Cafe.icns"

cp lid-session.sh LICENSE "$resources/"
chmod -R u+rwX,go+rX,go-w "$app"
chmod 755 "$app"

echo "Ad-hoc signing…"
xattr -cr "$app"
codesign --force --sign - "$app"

echo "Verifying…"
for arch in arm64 x86_64; do
    lipo "$app/Contents/MacOS/Cafe" -verify_arch "$arch"
done
codesign --verify --strict --all-architectures "$app"

if [[ -e "$OUTPUT" ]]; then
    mv "$OUTPUT" "$work/previous.app"
fi
mv "$app" "$OUTPUT"

echo "Built: $OUTPUT ($VERSION, $BUNDLE_ID)"
