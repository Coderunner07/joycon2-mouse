#!/bin/bash
# Builds dist/SidePointer.app (Apple silicon + Intel) and a zip.
# A sellable build needs a "Developer ID Application" certificate and a stored
# notary login:  xcrun notarytool store-credentials sidepointer
# then:          NOTARY_PROFILE=sidepointer ./release.sh
set -euo pipefail
cd "$(dirname "$0")"

# TODO before selling: change com.example.sidepointer in app/Info.plist to
# nl.nyasb.sidepointer, only once nyasb.nl is owned. Do it BEFORE customers
# install: macOS ties permissions and settings to the id.
PLACEHOLDERS=$(grep -cE 'com\.example|&lt;OWNER&gt;' app/Info.plist || true)

APP=dist/SidePointer.app
OBJ=dist/obj
rm -rf dist
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$OBJ"
trap 'rm -rf "$OBJ"' EXIT   # test binaries and objects do not stay in dist/
tests/hygiene_check.sh
env -u SIDEPOINTER_UI_TESTS tests/selftest.sh all   # headless: includes spoof and attack tests

FLAGS=(-x objective-c++ -std=c++17 -O2 -Wall -Wno-unused-variable -Wno-unused-function -mmacosx-version-min=11.0 -Iinclude -Isrc)
LIBS=(-framework Foundation -framework AppKit -framework CoreBluetooth -framework ApplicationServices -weak_framework ServiceManagement)

# Memory-checked parser test before anything is packaged.
clang++ "${FLAGS[@]}" -fsanitize=address -fno-objc-arc src/Joycon2BLEReceiver.mm tests/parser_check.mm "${LIBS[@]}" -o "$OBJ/parser_check"
"$OBJ/parser_check"
clang++ "${FLAGS[@]}" -fsanitize=address tests/mapping_check.mm -o "$OBJ/mapping_check"
"$OBJ/mapping_check"
clang++ "${FLAGS[@]}" -fsanitize=address tests/feel_check.mm -o "$OBJ/feel_check"
"$OBJ/feel_check"

for ARCH in arm64 x86_64; do
    clang++ "${FLAGS[@]}" -arch $ARCH -fno-objc-arc -c src/Joycon2BLEReceiver.mm -o "$OBJ/receiver-$ARCH.o"
    clang++ "${FLAGS[@]}" -arch $ARCH -fobjc-arc    -c src/MouseController.mm   -o "$OBJ/controller-$ARCH.o"
    clang++ "${FLAGS[@]}" -arch $ARCH -fobjc-arc    -c src/main_app.mm          -o "$OBJ/main-$ARCH.o"
    clang++ -arch $ARCH -mmacosx-version-min=11.0 "$OBJ"/*-$ARCH.o "${LIBS[@]}" -o "$OBJ/SidePointer-$ARCH"
done
lipo -create "$OBJ/SidePointer-arm64" "$OBJ/SidePointer-x86_64" -output "$APP/Contents/MacOS/SidePointer"

cp app/Info.plist "$APP/Contents/Info.plist"
textutil -convert rtf app/Credits.txt -output "$APP/Contents/Resources/Credits.rtf"
cp -R LICENSES "$APP/Contents/Resources/LICENSES"

identity() { security find-identity -v -p codesigning | sed -n "s/.*\"\($1: [^\"]*\)\".*/\1/p" | head -1; }
DEVID=$(identity "Developer ID Application")
VERSION=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' app/Info.plist)

if [ -n "$DEVID" ]; then
    codesign --force --options runtime --timestamp --sign "$DEVID" "$APP"
    ZIP="dist/SidePointer-$VERSION.zip"
else
    # Local testing only. Ad-hoc by default: a development certificate puts the owner's email
    # in the app. LOCAL_DEV_SIGN=1 uses it anyway, so macOS keeps the app's permissions
    # across rebuilds; never share such a build.
    LOCAL=""
    if [ -n "${LOCAL_DEV_SIGN:-}" ]; then LOCAL=$(identity "Apple Development"); fi
    # Hardened runtime: blocks other code from being injected to borrow Accessibility.
    codesign --force --options runtime --sign "${LOCAL:--}" "$APP"
    ZIP="dist/SidePointer-$VERSION-TEST-ONLY.zip"
fi
codesign --verify --strict "$APP"
grep -q 'flags=.*runtime' <(codesign -dvv "$APP" 2>&1)   # hardened runtime must be on
ARCHS=" $(lipo -archs "$APP/Contents/MacOS/SidePointer") "
[[ $ARCHS == *" arm64 "* && $ARCHS == *" x86_64 "* ]]

# A zip only appears in dist/ after tools/check_dist.sh accepts it.
make_zip() {
    ditto -c -k --keepParent "$APP" "$OBJ/candidate.zip"
    if tools/check_dist.sh "$OBJ/candidate.zip"; then mv "$OBJ/candidate.zip" "$ZIP"; else rm -f "$OBJ/candidate.zip"; return 1; fi
}
if ! make_zip; then
    echo "NO ZIP WRITTEN. $APP is for testing on this Mac only; do not share it."
    [ -z "$DEVID" ] && exit 0   # expected for a local development build
    exit 1
fi

if [ -n "$DEVID" ] && [ -n "${NOTARY_PROFILE:-}" ] && [ "$PLACEHOLDERS" = 0 ]; then
    xcrun notarytool submit "$ZIP" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$APP"     # fails if Apple rejected the app
    spctl --assess --type execute "$APP"
    rm -f "$ZIP"; make_zip          # re-zip with the ticket, and check again
    echo "SELLABLE BUILD: $ZIP"
else
    echo "NOT FOR SALE (needs Developer ID certificate, NOTARY_PROFILE, and no placeholders: $PLACEHOLDERS line(s) left): $ZIP"
fi
