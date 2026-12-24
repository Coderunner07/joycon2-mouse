#!/bin/bash
# Headless test of tools/check_dist.sh using tiny throwaway apps.
set -euo pipefail
cd "$(dirname "$0")/.."
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
FAILED=0

make_app() { # name, extra C string compiled into the binary
    local app="$T/$1/Probe.app"
    mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
    printf 'const char *s = "%s"; int main(void){ return s[0] == 0; }\n' "$2" > "$T/$1/p.c"
    clang "$T/$1/p.c" -o "$app/Contents/MacOS/Probe"
    cp app/Info.plist "$app/Contents/Info.plist"
    plutil -replace CFBundleExecutable -string Probe "$app/Contents/Info.plist"
    echo "$app"
}
expect() { # want(accept|refuse), label, app, signer, [reason]
    codesign --force --sign "$4" "$3" 2>/dev/null
    local zip="$3.zip" out got=accept
    ditto -c -k --keepParent "$3" "$zip"
    out=$(tools/check_dist.sh "$zip") || got=refuse
    if [ "$got" = "$1" ] && [[ $out == *"${5:-}"* ]]; then echo "  ok: $2"; else echo "  FAIL: $2 -> $out"; FAILED=1; fi
}

expect accept "clean ad-hoc app"          "$(make_app clean hello)" -
A=$(make_app mail hello); echo "contact someone@example.org" > "$A/Contents/Resources/note.txt"
expect refuse "email in a resource"       "$A" - "email address"
expect refuse "email inside the binary"   "$(make_app binmail someone@example.org)" - "email address"
A=$(make_app path hello); echo "/Users/someone/project" > "$A/Contents/Resources/note.txt"
expect refuse "/Users/ path in a resource" "$A" - "/Users/"
expect refuse "/Users/ path in the binary" "$(make_app binpath /Users/someone/src/x.c)" - "/Users/"
A=$(make_app wide hello); printf 'someone@example.org' | iconv -f ASCII -t UTF-16LE > "$A/Contents/Resources/note.txt"
expect refuse "email in UTF-16 text"      "$A" - "email address"
A=$(make_app two hello); codesign --force --sign - "$A"; mkdir "$T/pair"; cp -R "$A" "$T/pair/One.app"; cp -R "$A" "$T/pair/Two.app"
ditto -c -k "$T/pair" "$T/two.zip"
if out=$(tools/check_dist.sh "$T/two.zip"); then echo "  FAIL: two apps accepted"; FAILED=1
elif [[ $out == *"more than the one app"* ]]; then echo "  ok: two apps in one zip"; else echo "  FAIL: two apps -> $out"; FAILED=1; fi
A=$(make_app broken hello); codesign --force --sign - "$A"; ditto -c -k --keepParent "$A" "$T/b0.zip"
echo tampered > "$A/Contents/Resources/late.txt"; ditto -c -k --keepParent "$A" "$T/broken.zip"
if tools/check_dist.sh "$T/broken.zip" >/dev/null; then echo "  FAIL: tampered app accepted"; FAILED=1; else echo "  ok: tampered app"; fi
DEV=$(security find-identity -v -p codesigning | sed -n 's/.*"\(Apple Development: [^"]*\)".*/\1/p' | head -1)
if [ -n "$DEV" ]; then expect refuse "development certificate" "$(make_app dev hello)" "$DEV" "development certificate"
else echo "  skipped: no development certificate on this Mac"; fi

[ $FAILED = 0 ] && echo "dist check test ok"
exit $FAILED
