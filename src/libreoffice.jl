# Finding LibreOffice: where it is, how to run its unopkg, and which platform its binaries are
# for. The add-in must match LibreOffice's architecture, which need not be Julia's (an Intel
# LibreOffice under Rosetta on an Apple Silicon Mac, for example), so it is read from
# LibreOffice's own executable.

"""
    LibreOffice

A LibreOffice installation: `program` (its program folder; empty for Flatpak), `kind`
(`:installed` or `:flatpak`), `platform` (LibreOffice's, as `"linux_x86_64"`), and the
commands that run its `unopkg` and `soffice`.
"""
struct LibreOffice
    program::String
    kind::Symbol
    platform::String
    unopkg::Cmd
    soffice::Cmd
end

Base.show(io::IO, lo::LibreOffice) =
    print(io, "LibreOffice(", lo.kind === :flatpak ? "Flatpak org.libreoffice.LibreOffice" : repr(lo.program), ", ", lo.platform, ")")

const FLATPAK_ID = "org.libreoffice.LibreOffice"

_os_name() = Sys.iswindows() ? "windows" : Sys.isapple() ? "macosx" : Sys.islinux() ? "linux" :
             error("CallFromCalc supports Windows, macOS and Linux.")
_exe(name) = Sys.iswindows() ? name * (name == "unopkg" ? ".com" : ".exe") : name

"""
    binary_arch(path)

The architecture of an executable from its header (PE, ELF or Mach-O): "x86_64", "aarch64",
"i686", or `nothing` if unknown. For a universal Mach-O file, Julia's own architecture if the
file has it.
"""
function binary_arch(path::AbstractString)
    isfile(path) || return nothing
    data = open(io -> read(io, 4096), path)
    length(data) < 64 && return nothing
    u16(i) = UInt16(data[i]) | UInt16(data[i+1]) << 8
    u32(i) = UInt32(data[i]) | UInt32(data[i+1]) << 8 | UInt32(data[i+2]) << 16 | UInt32(data[i+3]) << 24
    be32(i) = UInt32(data[i]) << 24 | UInt32(data[i+1]) << 16 | UInt32(data[i+2]) << 8 | UInt32(data[i+3])
    if data[1:2] == b"MZ"
        pe = Int(u32(0x3c + 1)) + 1
        pe + 6 <= length(data) && data[pe:pe+3] == b"PE\0\0" || return nothing
        return get(Dict(0x8664 => "x86_64", 0xaa64 => "aarch64", 0x014c => "i686"), u16(pe + 4), nothing)
    elseif data[1:4] == b"\x7fELF"
        return get(Dict(62 => "x86_64", 183 => "aarch64", 3 => "i686"), Int(u16(19)), nothing)
    elseif u32(1) == 0xfeedfacf
        return get(Dict(0x01000007 => "x86_64", 0x0100000c => "aarch64"), u32(5), nothing)
    elseif be32(1) == 0xcafebabe                                     # universal binary
        archs = String[]
        for k in 0:Int(be32(5))-1
            off = 9 + 20k
            off + 3 <= length(data) || break
            a = get(Dict(0x01000007 => "x86_64", 0x0100000c => "aarch64"), be32(off), nothing)
            a === nothing || push!(archs, a)
        end
        return string(Sys.ARCH) in archs ? string(Sys.ARCH) : isempty(archs) ? nothing : first(archs)
    end
    nothing
end

# LibreOffice's main executable, relative to its program folder (or Contents/MacOS).
_soffice_binary(program) = joinpath(program, Sys.isapple() ? "soffice" : "soffice.bin")

function _installed(program::AbstractString)
    unopkg = joinpath(program, _exe("unopkg"))
    isfile(unopkg) || return nothing
    arch = something(binary_arch(_soffice_binary(program)), string(Sys.ARCH))
    LibreOffice(program, :installed, "$(_os_name())_$arch", `$unopkg`, `$(joinpath(program, _exe("soffice")))`)
end

function _windows_registry_paths()
    paths = String[]
    for hive in ("HKLM", "HKCU")
        out = try
            read(pipeline(`reg query $hive\\SOFTWARE\\LibreOffice\\UNO\\InstallPath /ve`; stderr=devnull), String)
        catch
            ""
        end
        m = match(r"REG_SZ\s+(.+?)\s*$"m, out)
        m === nothing || push!(paths, m[1])
    end
    paths
end

function _candidate_programs()
    c = String[]
    if Sys.iswindows()
        append!(c, _windows_registry_paths())
        for pf in (get(ENV, "ProgramFiles", raw"C:\Program Files"), get(ENV, "ProgramFiles(x86)", ""))
            isempty(pf) || push!(c, joinpath(pf, "LibreOffice", "program"))
        end
    elseif Sys.isapple()
        push!(c, "/Applications/LibreOffice.app/Contents/MacOS", joinpath(homedir(), "Applications", "LibreOffice.app", "Contents", "MacOS"))
    else
        s = Sys.which("soffice")
        s === nothing || push!(c, dirname(realpath(s)))
        append!(c, ["/usr/lib/libreoffice/program", "/usr/lib64/libreoffice/program", "/usr/local/lib/libreoffice/program"])
        isdir("/opt") && append!(c, [joinpath("/opt", d, "program") for d in sort(readdir("/opt"); rev=true) if startswith(d, "libreoffice")])
    end
    c
end

function _flatpak()
    Sys.islinux() || return nothing
    fp = Sys.which("flatpak")
    fp === nothing && return nothing
    success(pipeline(`$fp info $FLATPAK_ID`; stdout=devnull, stderr=devnull)) || return nothing
    LibreOffice("", :flatpak, "linux_$(Sys.ARCH)", `$fp run --command=$(_flatpak_unopkg(fp)) $FLATPAK_ID`, `$fp run $FLATPAK_ID`)
end

"""
Where `unopkg` is inside the Flatpak (it isn't on the sandbox's PATH): found in the app's
files, which the sandbox mounts at /app. Flathub's build has it in /app/libreoffice/program.
"""
function _flatpak_unopkg(fp)
    rels = ("libreoffice/program/unopkg", "bin/unopkg")
    loc = try strip(read(`$fp info --show-location $FLATPAK_ID`, String)) catch; "" end
    for rel in rels
        isempty(loc) || ispath(joinpath(loc, "files", rel)) && return "/app/" * rel
    end
    "/app/" * first(rels)
end

"""
    find_libreoffice(; program=get(ENV, "LO_PROGRAM", ""))

Find LibreOffice: in `program` (its program folder, `Contents/MacOS` on macOS) if given, else
in the usual places (the registry and Program Files on Windows, /Applications on macOS,
`soffice` on the PATH, /usr/lib and /opt on Linux), else as a Flatpak. A Snap LibreOffice
is not supported: its `unopkg` cannot be run from outside the snap.
"""
function find_libreoffice(; program::AbstractString=get(ENV, "LO_PROGRAM", ""))
    if !isempty(program)
        lo = _installed(program)
        lo === nothing && error("No LibreOffice unopkg in $program (from LO_PROGRAM or `program`).")
        return lo
    end
    for p in _candidate_programs()
        lo = _installed(p)
        lo === nothing || return lo
    end
    lo = _flatpak()
    lo === nothing || return lo
    Sys.islinux() && isdir("/snap/libreoffice") &&
        error("Found only a Snap LibreOffice, which CallFromCalc does not support: install LibreOffice from your distribution, libreoffice.org or Flathub.")
    error("Cannot find LibreOffice. Set ENV[\"LO_PROGRAM\"] to its program folder" *
          (Sys.isapple() ? " (…/LibreOffice.app/Contents/MacOS)." : "."))
end

"Whether LibreOffice seems to be running (then unopkg may fail, or changes wait for a restart)."
function libreoffice_running()
    try
        if Sys.iswindows()
            out = read(`tasklist /FI "IMAGENAME eq soffice.bin" /NH`, String)
            return occursin("soffice.bin", out)
        else
            return success(pipeline(`pgrep -x soffice.bin`; stdout=devnull, stderr=devnull)) ||
                   success(pipeline(`pgrep -x soffice`; stdout=devnull, stderr=devnull))
        end
    catch
        return false
    end
end
