#!/usr/bin/env bash
# Build the CallFromCalc native add-in for every platform LibreOffice runs on, with Zig, into
# native/out/<LibreOffice platform>/. Usage: native/build.sh [platform...] (default: all).
#
# No LibreOffice SDK or import libraries are needed: the few SDK headers used are vendored in
# native/include (see its README), and LibreOffice's functions are resolved at run time (see
# callfromcalc.c). Windows builds use the MinGW ABI, which binary UNO makes irrelevant.
# Releases are built with this script by .github/workflows/release-addin.yml; native/build_tarballs.jl
# is the recipe for a future CallFromCalc_jll.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
if [ -z "${ZIG:-}" ]; then
    if command -v zig >/dev/null; then ZIG=zig
    else ZIG="$(cygpath -u "$LOCALAPPDATA")/Microsoft/WinGet/Packages/zig.zig_Microsoft.Winget.Source_8wekyb3d8bbwe/zig-x86_64-windows-0.17.1/zig.exe"
    fi
fi
p() { if command -v cygpath >/dev/null; then cygpath -m "$1"; else echo "$1"; fi; }

# Default: the platforms that are Tier 1 for Julia and have LibreOffice builds. (Linux i686 is
# Tier 1 for Julia, but The Document Foundation no longer builds LibreOffice for it.) The ARM
# builds for Windows and Linux (Tier 2/3 for Julia) can be asked for by name.
ALL="windows_x86_64 linux_x86_64 macosx_x86_64 macosx_aarch64"
OPTIONAL="windows_aarch64 linux_aarch64"
COMMON=(-shared -O2 -std=c11 -Wall -Wextra -I"$(p "$HERE/include")")
for plat in ${@:-$ALL}; do
    case $plat in
        windows_x86_64)  T=x86_64-windows-gnu;     F=(-DWNT -DSAL_UNX);  L=(-lws2_32); LIB=callfromcalc.uno.dll ;;
        windows_aarch64) T=aarch64-windows-gnu;    F=(-DWNT -DSAL_UNX);  L=(-lws2_32); LIB=callfromcalc.uno.dll ;;
        linux_x86_64)    T=x86_64-linux-gnu.2.17;  F=(-DLINUX -DUNX -fPIC -fvisibility=hidden); L=(-lpthread -ldl); LIB=callfromcalc.uno.so ;;
        linux_aarch64)   T=aarch64-linux-gnu.2.17; F=(-DLINUX -DUNX -fPIC -fvisibility=hidden); L=(-lpthread -ldl); LIB=callfromcalc.uno.so ;;
        macosx_x86_64)   T=x86_64-macos.10.15;     F=(-DMACOSX -DUNX -fvisibility=hidden); L=(); LIB=callfromcalc.uno.dylib ;;
        macosx_aarch64)  T=aarch64-macos.11.0;     F=(-DMACOSX -DUNX -fvisibility=hidden); L=(); LIB=callfromcalc.uno.dylib ;;
        *) echo "unknown platform $plat (one of: $ALL $OPTIONAL)" >&2; exit 1 ;;
    esac
    mkdir -p "$HERE/out/$plat"
    "$ZIG" cc -target "$T" "${COMMON[@]}" "${F[@]}" -o "$(p "$HERE/out/$plat/$LIB")" "$(p "$HERE/callfromcalc.c")" ${L[@]+"${L[@]}"}   # (bash 3.2, macOS: an empty array is "unbound" under set -u)
    rm -f "$HERE/out/$plat/"*.lib "$HERE/out/$plat/"*.pdb
    if command -v sha256sum >/dev/null; then H=$(sha256sum "$HERE/out/$plat/$LIB"); else H=$(shasum -a 256 "$HERE/out/$plat/$LIB"); fi
    echo "$plat  ${H:0:16}  $(wc -c < "$HERE/out/$plat/$LIB" | tr -d " ") bytes"
done
