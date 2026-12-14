# Package the add-ins built by native/build.sh as Julia artifacts for a GitHub release, and write
# the Artifacts.toml that points at them. Run by .github/workflows/release-addin.yml:
#
#   julia native/release_artifacts.jl <version> <output folder> <owner/repo>
#
# Each tarball holds only the compiled add-in (bin/ on Windows, lib/ elsewhere, as a JLL would)
# and its licence texts. Also writes addin-source.sha256, the hash of the C source the add-ins
# were built from: the package's tests check it still matches native/callfromcalc.c, so that a
# protocol change cannot be released with old binaries.

using Pkg.Artifacts, Base.BinaryPlatforms, SHA

version, outdir, repo = ARGS
const NATIVE = @__DIR__
const ROOT = dirname(NATIVE)
const NAME = "CallFromCalc_addin"
const TAG = "addin-v$version"
const PLATFORMS = [
    "windows_x86_64" => Platform("x86_64", "windows"),
    "linux_x86_64"   => Platform("x86_64", "linux"; libc="glibc"),
    "macosx_x86_64"  => Platform("x86_64", "macos"),
    "macosx_aarch64" => Platform("aarch64", "macos"),
]
libname(p) = startswith(p, "windows") ? "callfromcalc.uno.dll" :
             startswith(p, "macosx") ? "callfromcalc.uno.dylib" : "callfromcalc.uno.so"

mkpath(outdir)
toml = joinpath(outdir, "Artifacts.toml")
rm(toml; force=true)
for (lo, bp) in PLATFORMS
    built = joinpath(NATIVE, "out", lo, libname(lo))
    isfile(built) || error("$built is missing: run native/build.sh first")
    hash = create_artifact() do dir
        sub = joinpath(dir, startswith(lo, "windows") ? "bin" : "lib")
        mkpath(sub)
        cp(built, joinpath(sub, libname(lo)))
        lic = joinpath(dir, "share", "licenses", "CallFromCalc")
        mkpath(lic)
        cp(joinpath(ROOT, "LICENSE"), joinpath(lic, "LICENSE"))
        cp(joinpath(NATIVE, "include", "README.md"), joinpath(lic, "SDK-HEADERS.md"))
    end
    file = "CallFromCalc-addin.v$version.$(triplet(bp)).tar.gz"
    tarball = joinpath(outdir, file)
    sha = archive_artifact(hash, tarball)
    url = "https://github.com/$repo/releases/download/$TAG/$file"
    bind_artifact!(toml, NAME, hash; platform=bp, download_info=[(url, sha)], force=true)
    println("$lo  $file  $sha")
end
# With LF line endings, whatever the checkout used, as the test that compares it does.
src = bytes2hex(sha256(replace(read(joinpath(NATIVE, "callfromcalc.c"), String), "\r\n" => "\n")))
write(joinpath(outdir, "addin-source.sha256"), src * "  native/callfromcalc.c\n")
println("source sha256 $src")
