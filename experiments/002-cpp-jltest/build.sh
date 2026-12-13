#!/usr/bin/env bash
# Build the native C++ JLTEST add-in with MSVC and install it into an
# isolated, already-initialised LibreOffice profile.
#
# Usage: build.sh <profile-dir>
# Generated C++ headers and object files go to a build dir outside OneDrive
# ($CALLFROMODS_BUILD, default %LOCALAPPDATA%/CallFromODS-build/002).
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
PROFILE_DIR="${1:?usage: build.sh <profile-dir>}"
LO="${LO_PROGRAM:-/c/Program Files/LibreOffice/program}"
SDK="${LO_SDK:-/c/Program Files/LibreOffice/sdk}"
BUILD="${CALLFROMODS_BUILD:-$(cygpath -u "$LOCALAPPDATA")/CallFromODS-build/002}"
OUT="$HERE/out"
STAGE="$OUT/stage"
export PATH="$LO:$PATH"   # SDK tools need sal3.dll etc.

rm -rf "$OUT"
mkdir -p "$STAGE" "$BUILD/gen" "$BUILD/obj"

echo "== unoidl-write: XJLTest.idl -> jltest.rdb"
"$SDK/bin/unoidl-write.exe" "$LO/types.rdb" "$LO/types/offapi.rdb" "$HERE/XJLTest.idl" "$STAGE/jltest.rdb"

echo "== cppumaker: C++ headers for the types used (plus dependencies)"
TYPES="org.julialang.callfromods.jltest.XJLTest;com.sun.star.sheet.XAddIn;com.sun.star.sheet.XVolatileResult"
TYPES="$TYPES;com.sun.star.sheet.XResultListener;com.sun.star.sheet.ResultEvent;com.sun.star.lang.XServiceName"
TYPES="$TYPES;com.sun.star.lang.XServiceInfo;com.sun.star.lang.XTypeProvider;com.sun.star.lang.XSingleComponentFactory"
TYPES="$TYPES;com.sun.star.uno.XComponentContext;com.sun.star.uno.XWeak;com.sun.star.uno.XAggregation"
TYPES="$TYPES;com.sun.star.frame.XModel;com.sun.star.beans.XPropertySet;com.sun.star.uno.DeploymentException"
TYPES="$TYPES;com.sun.star.lang.XMultiServiceFactory;com.sun.star.lang.XSingleServiceFactory;com.sun.star.registry.XRegistryKey"
TYPES="$TYPES;com.sun.star.uno.XCurrentContext;com.sun.star.lang.IllegalArgumentException"
"$SDK/bin/cppumaker.exe" -Gc -O"$(cygpath -w "$BUILD/gen")" -T"$TYPES" \
    "$(cygpath -w "$LO/types.rdb")" "$(cygpath -w "$LO/types/offapi.rdb")" "$(cygpath -w "$STAGE/jltest.rdb")"

echo "== MSVC compile + link"
cmd //c "$(cygpath -w "$HERE/compile_msvc.bat")" "$(cygpath -w "$SDK")" "$(cygpath -w "$BUILD/gen")" \
    "$(cygpath -w "$BUILD/obj")" "$(cygpath -w "$HERE/jltest.cxx")"
cp "$BUILD/obj/jltest.uno.dll" "$STAGE/"

echo "== stage + zip -> jltest.oxt"
cp -r "$HERE/pkg/." "$STAGE/"
( cd "$STAGE" && /c/windows/system32/tar.exe -a -c -f ../jltest.zip -- * )
mv "$OUT/jltest.zip" "$OUT/jltest.oxt"
/c/windows/system32/tar.exe -t -f "$OUT/jltest.oxt"

PROFILE_URL="file:///$(cygpath -m "$PROFILE_DIR")"
echo "== unopkg add (profile: $PROFILE_URL)"
"$LO/unopkg.com" add --force -env:UserInstallation="$PROFILE_URL" "$(cygpath -w "$OUT/jltest.oxt")"
"$LO/unopkg.com" list -env:UserInstallation="$PROFILE_URL" | grep -E "Identifier|is registered" || true
