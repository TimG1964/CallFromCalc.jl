#!/usr/bin/env bash
# Repackage experiment 003's C add-in with a Julia-generated type library
# (no unoidl-write involved) and the UNCHANGED DLL, then install it.
# Usage: install_with_julia_rdb.sh <profile-dir> <rdb-file>
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
PROFILE_DIR="${1:?usage: install_with_julia_rdb.sh <profile-dir> <rdb-file>}"
RDB="${2:?rdb file}"
LO="${LO_PROGRAM:-/c/Program Files/LibreOffice/program}"
C003="$HERE/../003-binary-uno-c"
STAGE="$HERE/out/stage"

rm -rf "$STAGE"; mkdir -p "$STAGE"
cp -r "$C003/pkg/." "$STAGE/"
cp "$C003/out/ctest.uno.dll" "$STAGE/"
cp "$RDB" "$STAGE/ctest.rdb"
sha256sum "$STAGE/ctest.uno.dll" "$STAGE/ctest.rdb"
( cd "$STAGE" && /c/windows/system32/tar.exe -a -c -f ../ctest-julia.zip -- * )
mv -f "$HERE/out/ctest-julia.zip" "$HERE/out/ctest-julia.oxt"
"$LO/unopkg.com" add --force -env:UserInstallation="file:///$(cygpath -m "$PROFILE_DIR")" \
    "$(cygpath -w "$HERE/out/ctest-julia.oxt")"
echo "installed"
