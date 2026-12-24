#!/bin/bash
# The app must not print or log anything: Bluetooth device names and ids would leak that way.
set -euo pipefail
cd "$(dirname "$0")/.."
if grep -nE 'std::(cout|cerr|clog)|(^|[^A-Za-z_])(printf|fprintf|puts|NSLog|os_log)[[:space:]]*\(' src/*.h src/*.mm include/*.h; then
    echo "hygiene check FAILED: output or logging call in app source"; exit 1
fi
# The pairing deadline must not follow the wall clock (setting it back would extend the window).
if grep -nE 'CFAbsoluteTimeGetCurrent|NSDate|gettimeofday|CLOCK_REALTIME' src/Joycon2BLEReceiver.mm; then
    echo "hygiene check FAILED: wall clock used in the receiver"; exit 1
fi
echo "hygiene check ok"
