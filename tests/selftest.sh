#!/bin/bash
# Hardware-free integration tests under Address + Undefined Behaviour Sanitizer.
# Headless: nothing is opened, clicked or typed. SIDEPOINTER_UI_TESTS=1 adds the menu tests,
# which show a temporary menu bar icon: only with the owner's go-ahead.
# Usage: tests/selftest.sh [all|replay|fuzz|state|settings|spoof]
set -euo pipefail
cd "$(dirname "$0")/.."
OUT=$(mktemp -d)
FLAGS=(-x objective-c++ -std=c++17 -g -O1 -Iinclude -Isrc -mmacosx-version-min=11.0
       -fsanitize=address,undefined -fno-sanitize-recover=all -Wno-unused-variable -Wno-unused-function)
# Redirect everything the app would post to the system into the test recorder.
CAPTURE=(-DCGEventPost=JCTestPost -DCGEventCreate=JCTestEventCreate)

clang++ "${FLAGS[@]}" -fno-objc-arc -c src/Joycon2BLEReceiver.mm -o "$OUT/receiver.o"
clang++ "${FLAGS[@]}" "${CAPTURE[@]}" -fobjc-arc -c src/MouseController.mm -o "$OUT/controller.o"
clang++ "${FLAGS[@]}" "${CAPTURE[@]}" -Dmain=sidepointer_main -fobjc-arc -c src/main_app.mm -o "$OUT/app.o"
clang++ "${FLAGS[@]}" -fobjc-arc -c tests/integration_check.mm -o "$OUT/test.o"

# Safety: refuse to run if app code could still post real input.
if nm -u "$OUT/controller.o" "$OUT/app.o" "$OUT/receiver.o" | grep -qE '^_CGEventPost$'; then
    echo "unsafe: real CGEventPost still referenced"; exit 2
fi

clang++ -fsanitize=address,undefined "$OUT"/{receiver,controller,app,test}.o \
    -framework Foundation -framework AppKit -framework CoreBluetooth -framework ApplicationServices \
    -weak_framework ServiceManagement -o "$OUT/sidepointer_selftest"
echo "running (app diagnostics go to $OUT/app.log)"
"$OUT/sidepointer_selftest" "${1:-all}" > "$OUT/app.log"
