#!/usr/bin/env bash
# Build the binary-UNO C add-in with Zig (x86_64-windows-gnu, i.e. MinGW ABI)
# and install it, with type library version v1 or v2, into an isolated,
# already-initialised LibreOffice profile.
#
# Usage: build.sh <profile-dir> [v1|v2] [--no-compile]
#   --no-compile reuses out/ctest.uno.dll unchanged (proves v2 needs no rebuild)
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
PROFILE_DIR="${1:?usage: build.sh <profile-dir> [v1|v2] [--no-compile]}"
VERSION="${2:-v1}"
COMPILE=1
[[ "${3:-}" == "--no-compile" ]] && COMPILE=0
LO="${LO_PROGRAM:-/c/Program Files/LibreOffice/program}"
SDK="${LO_SDK:-/c/Program Files/LibreOffice/sdk}"
ZIG="${ZIG:-$(cygpath -u "$LOCALAPPDATA")/Microsoft/WinGet/Packages/zig.zig_Microsoft.Winget.Source_8wekyb3d8bbwe/zig-x86_64-windows-0.17.1/zig.exe}"
OUT="$HERE/out"
STAGE="$OUT/stage"
export PATH="$LO:$PATH"

mkdir -p "$OUT"
rm -rf "$STAGE"
mkdir -p "$STAGE"

if [[ $COMPILE == 1 ]]; then
    echo "== zig cc (x86_64-windows-gnu): ctest.c -> ctest.uno.dll"
    "$ZIG" cc -target x86_64-windows-gnu -shared -O2 -std=c11 -Wall -Wextra \
        -I"$(cygpath -m "$SDK/include")" -DWNT -DSAL_UNX \
        -o "$(cygpath -m "$OUT/ctest.uno.dll")" "$(cygpath -m "$HERE/ctest.c")"
fi
sha256sum "$OUT/ctest.uno.dll"

echo "== unoidl-write: XCTest_$VERSION.idl -> ctest.rdb"
"$SDK/bin/unoidl-write.exe" "$LO/types.rdb" "$LO/types/offapi.rdb" "$HERE/XCTest_$VERSION.idl" "$STAGE/ctest.rdb"

cp "$OUT/ctest.uno.dll" "$STAGE/"
cp -r "$HERE/pkg/." "$STAGE/"
( cd "$STAGE" && /c/windows/system32/tar.exe -a -c -f ../ctest.zip -- * )
mv -f "$OUT/ctest.zip" "$OUT/ctest.oxt"

PROFILE_URL="file:///$(cygpath -m "$PROFILE_DIR")"
echo "== unopkg add ($VERSION)"
"$LO/unopkg.com" add --force -env:UserInstallation="$PROFILE_URL" "$(cygpath -w "$OUT/ctest.oxt")"
"$LO/unopkg.com" list -env:UserInstallation="$PROFILE_URL" | grep -E "Identifier|is registered" || true
