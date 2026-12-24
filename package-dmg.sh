#!/bin/bash
# Builds Cafe.app, then a drag-to-Applications disk image for local testing.
# The app is ad-hoc signed and not notarized. The window design is in dmg/.
# The first run downloads two pinned Python packages into .dmg-tools/.
set -euo pipefail
cd "$(dirname "$0")"

VOLUME_NAME="Install Cafe"

tools="$PWD/.dmg-tools"
if ! cmp -s dmg/requirements.txt "$tools/requirements.txt"; then
    echo "Installing packaging tools…"
    rm -rf "$tools"
    python3 -m venv "$tools"
    echo '*' > "$tools/.gitignore"
    "$tools/bin/pip" install --quiet --disable-pip-version-check \
        --require-hashes --only-binary :all: -r dmg/requirements.txt
    # Copied last, so an interrupted install is repeated.
    cp dmg/requirements.txt "$tools/requirements.txt"
fi

./build.sh

version=$(plutil -extract CFBundleShortVersionString raw Cafe.app/Contents/Info.plist)
output="$PWD/dist/Cafe-$version-Compact.dmg"

work=$(mktemp -d)
mounted=
cleanup() {
    if [[ -n "$mounted" ]]; then
        # Never delete the work folder while the image is still mounted in it.
        hdiutil detach "$work/mount" -quiet ||
            hdiutil detach "$work/mount" -force -quiet || return
    fi
    rm -rf "$work"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

mkdir "$work/contents" "$work/mount"
ditto Cafe.app "$work/contents/Cafe.app"
ln -s /Applications "$work/contents/Applications"

echo "Drawing window background…"
mkdir "$work/contents/.background"
swift dmg/background.swift "$work/contents/.background/background.tiff"
"$tools/bin/python" dmg/layout.py write "$work/contents" "$VOLUME_NAME"

echo "Creating disk image…"
hdiutil create -quiet -volname "$VOLUME_NAME" -srcfolder "$work/contents" \
    -fs HFS+ -format UDZO "$work/Cafe.dmg"

echo "Verifying disk image…"
hdiutil verify -quiet "$work/Cafe.dmg"
hdiutil attach -quiet -readonly -nobrowse -noautoopen \
    -mountpoint "$work/mount" "$work/Cafe.dmg"
mounted=1
codesign --verify --strict --all-architectures "$work/mount/Cafe.app"
[[ "$(readlink "$work/mount/Applications")" == /Applications ]]
"$tools/bin/python" dmg/layout.py check "$work/mount" "$VOLUME_NAME"
cmp "$work/contents/.background/background.tiff" "$work/mount/.background/background.tiff"
hdiutil detach -quiet "$work/mount"
mounted=

mkdir -p dist
mv -f "$work/Cafe.dmg" "$output"
echo "Packaged: $output"
