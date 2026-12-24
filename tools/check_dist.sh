#!/bin/bash
# Exit 0 only if a release zip may be handed to someone else. Fails closed.
# Usage: tools/check_dist.sh path/to.zip
set -euo pipefail
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
refuse() { echo "REFUSED: $1"; exit 1; }

ditto -x -k "$1" "$T" || refuse "cannot unpack the zip"
APP=$(find "$T" -maxdepth 1 -name '*.app' | head -1)
[ -n "$APP" ] || refuse "no app in the zip"
[ "$(ls -A "$T" | wc -l)" -eq 1 ] || refuse "zip holds more than the one app" # only that one gets its signature checked
codesign --verify --strict "$APP" 2>/dev/null || refuse "signature missing or broken"
SIGNER=$(codesign -dvv "$APP" 2>&1) || refuse "cannot read the signature"
if grep -qE '^Authority=(Apple Development|Mac Developer|iPhone Developer)' <<<"$SIGNER"; then
    refuse "signed with a development certificate"
fi
# Raw bytes of every file, so signatures and compiled-in strings are searched too.
EMAIL='[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}'
# <(...) rather than pipes: with pipefail, grep -q quitting early could turn a match into a miss.
if grep -qE "$EMAIL" <(cd "$T" && find .); then refuse "contains an email address"; fi
while IFS= read -r -d '' f; do
    # Second pass drops NUL bytes so UTF-16 text is searched too.
    if LC_ALL=C grep -qaE "$EMAIL" "$f" || LC_ALL=C grep -qaE "$EMAIL" <(LC_ALL=C tr -d '\000' < "$f"); then
        refuse "contains an email address"
    fi
    if LC_ALL=C grep -qaF '/Users/' "$f" || LC_ALL=C grep -qaF '/Users/' <(LC_ALL=C tr -d '\000' < "$f"); then
        refuse "contains a /Users/ path"
    fi
done < <(find "$T" -type f -print0)
echo "release check ok"
