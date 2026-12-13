#!/usr/bin/env bash
# Build the Phase 0 probe extension and install it into an ISOLATED LibreOffice
# profile (never the user's normal profile).
#
# Usage: build.sh <profile-dir>
#   <profile-dir>  directory for the throwaway LibreOffice user profile
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
PROFILE_DIR="${1:?usage: build.sh <profile-dir>}"
LO="${LO_PROGRAM:-/c/Program Files/LibreOffice/program}"
SDK="${LO_SDK:-/c/Program Files/LibreOffice/sdk}"
OUT="$HERE/out"
# SDK tools load sal3.dll etc. (and the UCRT) from the office program folder.
export PATH="$LO:$PATH"
STAGE="$OUT/stage"

rm -rf "$OUT"
mkdir -p "$STAGE"

echo "== unoidl-write: XJuliaProbe.idl -> probe.rdb"
"$SDK/bin/unoidl-write.exe" "$LO/types.rdb" "$LO/types/offapi.rdb" \
    "$HERE/XJuliaProbe.idl" "$STAGE/probe.rdb"

echo "== stage files"
cp -r "$HERE/pkg/." "$STAGE/"
cp "$HERE/probe.py" "$STAGE/"

echo "== zip -> probe.oxt (Windows bsdtar writes zip archives)"
( cd "$STAGE" && /c/windows/system32/tar.exe -a -c -f ../probe.zip -- * )
mv "$OUT/probe.zip" "$OUT/probe.oxt"
/c/windows/system32/tar.exe -t -f "$OUT/probe.oxt"

# file:/// URL for the isolated profile
PROFILE_URL="file:///$(cygpath -m "$PROFILE_DIR")"
echo "== unopkg add (profile: $PROFILE_URL)"
"$LO/unopkg.com" add --force -env:UserInstallation="$PROFILE_URL" "$(cygpath -w "$OUT/probe.oxt")"
"$LO/unopkg.com" list -env:UserInstallation="$PROFILE_URL" | grep -E "Identifier|Version|is registered|Media-Type" || true
