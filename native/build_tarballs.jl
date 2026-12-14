# BinaryBuilder recipe for CallFromCalc_jll: the native LibreOffice add-in, for Yggdrasil
# (https://github.com/JuliaPackaging/Yggdrasil), at C/CallFromCalc/build_tarballs.jl.
#
# UNTESTED (written on a machine without Docker or Linux). The build is a single C file with
# vendored headers and no dependencies, as native/build.sh does with Zig; check the products
# (LibraryProduct with a dotted name, never dlopen'ed by Julia: LibreOffice loads it) on the
# first Yggdrasil run. To try it locally: julia build_tarballs.jl --verbose --debug
using BinaryBuilder

name = "CallFromCalc"
version = v"0.0.1"

sources = [
    # Set the repository and commit when the package is published.
    GitSource("https://github.com/TimG1964/CallFromCalc.jl.git", "0000000000000000000000000000000000000000"),
]

script = raw"""
cd ${WORKSPACE}/srcdir/CallFromCalc.jl/native
case ${target} in
    *-mingw*)  lib=callfromcalc.uno.dll;   flags="-DWNT -DSAL_UNX";                        libs="-lws2_32" ;;
    *-apple-*) lib=callfromcalc.uno.dylib; flags="-DMACOSX -DUNX -fvisibility=hidden";      libs="" ;;
    *)         lib=callfromcalc.uno.so;    flags="-DLINUX -DUNX -fPIC -fvisibility=hidden"; libs="-lpthread -ldl" ;;
esac
mkdir -p ${libdir}
${CC} -shared -O2 -std=c11 -Wall -Wextra -Iinclude ${flags} -o ${libdir}/${lib} callfromcalc.c ${libs}
install_license ../LICENSE include/README.md
"""

# Julia's Tier 1 platforms that LibreOffice is built for.
platforms = [
    Platform("x86_64", "windows"),
    Platform("x86_64", "linux"; libc="glibc"),
    Platform("x86_64", "macos"),
    Platform("aarch64", "macos"),
]

products = [
    LibraryProduct("callfromcalc.uno", :callfromcalc; dont_dlopen=true),
]

dependencies = Dependency[]

build_tarballs(ARGS, name, version, sources, script, platforms, products, dependencies;
               julia_compat="1.10", preferred_gcc_version=v"8")
