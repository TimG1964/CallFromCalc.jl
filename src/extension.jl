# Building and installing the LibreOffice extension (.oxt) from Julia.
#
# Everything except the native library is generated here: the type library (.rdb, by
# UnoidlWriter), the .components file, description.xml and META-INF/manifest.xml, zipped by a
# small store-only zip writer, so no SDK, zip tool or Python is needed.

using .UnoidlWriter

# These names are stored in every .ods file that uses the functions (ODF saves a call to JLEVAL
# as ORG.CALLFROMCALC.CALLFROMCALC.JLEVAL), so they are FIXED: changing
# one breaks every existing spreadsheet. The first two must match native/callfromcalc.c. LibreOffice
# only compares them as text: org.callfromcalc is not a domain anyone needs to own, and it names no
# GitHub account, so the repository can move without changing it.
const IMPL_NAME = "org.callfromcalc.CallFromCalc"
const IFACE_NAME = "org.callfromcalc.XCallFromCalc"
const EXTENSION_ID = "org.callfromcalc.extension"

"""
One worksheet function as the extension declares it: UNO method name, display name,
description, and (UNO parameter name, display name, description) for each visible parameter.
"""
struct SheetFunction
    method::String
    display::String
    description::String
    params::Vector{NTuple{3,String}}
    unotypes::Vector{String}      # UNO type of each visible parameter
    flags::String                 # for the add-in: "a" computes asynchronously, "h" returns a handle
end
SheetFunction(method, display, description, params, unotypes) =
    SheetFunction(method, display, description, params, unotypes, "")

"The add-in's own functions."
function builtin_functions()
    [SheetFunction("jlEval", "JLEVAL", "Evaluates Julia code in the Julia session running CallFromCalc.serve().",
                   [("expression", "expression", "Julia code, as text.")], ["string"]),
     SheetFunction("jlCall", "JLCALL", "Calls a Julia function with the given arguments. A function name ending in . broadcasts.",
                   [("function", "function", "The function: a name such as \"sum\", or an expression such as \"x -> 2x\"."),
                    ("arguments", "argument", "Numbers, text or ranges.")], ["string", "[]any"]),
     SheetFunction("jl", "JL", "Calls a function exposed to Calc with @calc or expose_to_calc, by its name, e.g. JL(\"f\"; A1).",
                   [("name", "name", "The exposed function's Calc name, e.g. \"JL.f\" or just \"f\"."),
                    ("arguments", "argument", "Numbers, text or ranges.")], ["string", "[]any"]),
     SheetFunction("jlError", "JLERROR", "The last error in Julia, with its stack trace.", NTuple{3,String}[], String[])]
end

"The generated function of an exposed Julia function: every parameter `any`, so trailing ones may be left out."
function generated_function(e::Exposed)
    params = [("p" * mangle(a), a, d) for (a, d) in zip(e.argnames, e.fullargdescriptions)]
    SheetFunction(method_name(e), uppercase(e.name), e.fulldescription, params, fill("any", length(params)),
                  string(e.async ? "a" : "", e.handle ? "h" : ""))
end

sheet_functions(registry=REGISTRY) =
    vcat(builtin_functions(), [generated_function(e) for e in SheetBridgeCore.exposed_list(registry)])

"""
The add-in's UNO interface: one method per worksheet function. Calc shows each method by the
display name the add-in gives it (from functions_table). The first parameter, an XPropertySet, is
hidden: Calc passes the document's properties (for NullDate).
"""
function addin_interface(registry=REGISTRY)
    props = UnoParam("properties", "com.sun.star.beans.XPropertySet")
    UnoInterface(IFACE_NAME, [UnoMethod(f.method, "any", [props; [UnoParam(p[1], t) for (p, t) in zip(f.params, f.unotypes)]])
                              for f in sheet_functions(registry)])
end

"""
    functions_table(registry=REGISTRY)

The names and descriptions the add-in shows in Calc's Function Wizard, as the file
`callfromcalc.functions` next to the native library in the extension. Calc asks the add-in for
them through XAddIn (it ignores CalcAddIns.xcu for an add-in that implements XAddIn: tested in
Phase 3), and the add-in reads this file once.

Format (UTF-8): one record per function, records separated by 0x1E, fields by 0x1F: UNO method
name, display name, description, flags ("a": the add-in computes the result asynchronously; "h": the result is a handle),
then display name and description of each visible parameter.
"""
function functions_table(registry=REGISTRY)
    clean(s) = replace(String(s), '\x1e' => ' ', '\x1f' => ' ')
    records = map(sheet_functions(registry)) do f
        fields = [f.method, f.display, f.description, f.flags]
        for (_, disp, desc) in f.params
            push!(fields, disp, desc)
        end
        join(clean.(fields), '\x1f')
    end
    join(records, '\x1e')
end
"Julia's own platform, as LibreOffice names platforms (e.g. \"linux_x86_64\")."
host_platform() = "$(_os_name())_$(Sys.ARCH)"

native_library_name(platform::AbstractString) =
    startswith(platform, "windows") ? "callfromcalc.uno.dll" :
    startswith(platform, "macosx") ? "callfromcalc.uno.dylib" : "callfromcalc.uno.so"

"""
    native_library(platform)

The add-in's native library for LibreOffice `platform`: ENV["CALLFROMCALC_NATIVE_LIBRARY"] if
set, else the one built by native/build.sh in a development checkout, else the released one,
from the package's Artifacts.toml (downloaded when first needed, so a LibreOffice that differs
from Julia's platform, e.g. under Rosetta, gets its own).
"""
function native_library(platform::AbstractString)
    lib = get(ENV, "CALLFROMCALC_NATIVE_LIBRARY", "")
    isempty(lib) || return lib
    built = joinpath(dirname(@__DIR__), "native", "out", platform, native_library_name(platform))
    isfile(built) && return built
    released = artifact_library(platform)
    released === nothing || return released
    error("No CallFromCalc native library for $platform. Build it with native/build.sh (needs Zig), or set ENV[\"CALLFROMCALC_NATIVE_LIBRARY\"].")
end

const ADDIN_ARTIFACT = "CallFromCalc_addin"
artifacts_toml() = joinpath(dirname(@__DIR__), "Artifacts.toml")

"LibreOffice `platform` as a Julia platform, for artifact selection; `nothing` if unknown."
function binary_platform(platform::AbstractString)
    platform == "windows_x86_64" ? Base.BinaryPlatforms.Platform("x86_64", "windows") :
    platform == "linux_x86_64"   ? Base.BinaryPlatforms.Platform("x86_64", "linux"; libc="glibc") :
    platform == "macosx_x86_64"  ? Base.BinaryPlatforms.Platform("x86_64", "macos") :
    platform == "macosx_aarch64" ? Base.BinaryPlatforms.Platform("aarch64", "macos") : nothing
end

"The released add-in for LibreOffice `platform`, downloading it if need be; `nothing` if none."
function artifact_library(platform::AbstractString)
    toml = artifacts_toml()
    bp = binary_platform(platform)
    (isfile(toml) && bp !== nothing) || return nothing
    meta = Artifacts.artifact_meta(ADDIN_ARTIFACT, toml; platform=bp)
    meta === nothing && return nothing
    dir = Pkg.Artifacts.ensure_artifact_installed(ADDIN_ARTIFACT, meta, toml; platform=bp)
    lib = joinpath(dir, startswith(platform, "windows") ? "bin" : "lib", native_library_name(platform))
    isfile(lib) ? lib : nothing
end

xml_escape(s) = replace(String(s), "&" => "&amp;", "<" => "&lt;", ">" => "&gt;", "\"" => "&quot;")

function components_xml(lib)
    """<?xml version="1.0" encoding="UTF-8"?>
    <components xmlns="http://openoffice.org/2010/uno-components">
      <component loader="com.sun.star.loader.SharedLibrary" uri="$(xml_escape(lib))">
        <implementation name="$IMPL_NAME">
          <service name="com.sun.star.sheet.AddIn"/>
          <service name="$IMPL_NAME"/>
        </implementation>
      </component>
    </components>
    """
end

function description_xml(platform, version)
    """<?xml version="1.0" encoding="UTF-8"?>
    <description xmlns="http://openoffice.org/extensions/description/2006"
                 xmlns:d="http://openoffice.org/extensions/description/2006"
                 xmlns:xlink="http://www.w3.org/1999/xlink">
      <identifier value="$EXTENSION_ID"/>
      <version value="$version"/>
      <platform value="$platform"/>
      <display-name>
        <name lang="en">CallFromCalc: call Julia from Calc</name>
      </display-name>
      <dependencies>
        <l:LibreOffice-minimal-version value="7.6" d:name="LibreOffice 7.6"
            xmlns:l="http://libreoffice.org/extensions/description/2011"/>
      </dependencies>
    </description>
    """
end

function manifest_xml(platform)
    """<?xml version="1.0" encoding="UTF-8"?>
    <manifest:manifest xmlns:manifest="http://openoffice.org/2001/manifest">
      <manifest:file-entry manifest:media-type="application/vnd.sun.star.uno-typelibrary;type=RDB"
                           manifest:full-path="callfromcalc.rdb"/>
      <manifest:file-entry manifest:media-type="application/vnd.sun.star.uno-components;platform=$platform"
                           manifest:full-path="callfromcalc.components"/>
    </manifest:manifest>
    """
end

# ---------------------------------------------------------------- zip (store only)

const CRC_TABLE = let t = Vector{UInt32}(undef, 256)
    for n in 0:255
        c = UInt32(n)
        for _ in 1:8
            c = isodd(c) ? xor(0xedb88320, c >> 1) : c >> 1
        end
        t[n+1] = c
    end
    t
end

function crc32(data::AbstractVector{UInt8})
    c = 0xffffffff
    @inbounds for b in data
        c = xor(CRC_TABLE[(xor(c, b)&0xff)+1], c >> 8)
    end
    xor(c, 0xffffffff)
end

"""
    zip_bytes(entries)::Vector{UInt8}

A zip archive of `entries` (`name => bytes` pairs), uncompressed, with a fixed timestamp so the
output depends only on the contents.
"""
function zip_bytes(entries)
    io = IOBuffer()
    le(v) = write(io, htol(v))
    central = IOBuffer()
    cle(v) = write(central, htol(v))
    for (name, data) in entries
        name_b = codeunits(String(name))
        offset = UInt32(position(io))
        crc = crc32(data)
        n = UInt32(length(data))
        le(0x04034b50); le(UInt16(20)); le(UInt16(0)); le(UInt16(0))   # signature, version, flags, stored
        le(UInt16(0)); le(UInt16(0x0021))                               # time 00:00, date 1980-01-01
        le(crc); le(n); le(n); le(UInt16(length(name_b))); le(UInt16(0))
        write(io, name_b); write(io, data)
        cle(0x02014b50); cle(UInt16(20)); cle(UInt16(20)); cle(UInt16(0)); cle(UInt16(0))
        cle(UInt16(0)); cle(UInt16(0x0021))
        cle(crc); cle(n); cle(n); cle(UInt16(length(name_b))); cle(UInt16(0)); cle(UInt16(0))
        cle(UInt16(0)); cle(UInt16(0)); cle(UInt32(0)); cle(offset)
        write(central, name_b)
    end
    cd_offset = UInt32(position(io))
    cd = take!(central)
    write(io, cd)
    le(0x06054b50); le(UInt16(0)); le(UInt16(0))
    le(UInt16(length(entries))); le(UInt16(length(entries)))
    le(UInt32(length(cd))); le(cd_offset); le(UInt16(0))
    take!(io)
end

# ---------------------------------------------------------------- build / install

"""
    build_extension(path; platform, library=native_library(platform), registry=REGISTRY, config="")

Write the CallFromCalc extension (.oxt) for LibreOffice `platform` to `path`, around the native
library `library`, with the add-in's own functions and those exposed in `registry`, and the
add-in's settings `config` (see `addin_config`).
"""
function build_extension(path::AbstractString; platform::AbstractString=host_platform(),
                         library::AbstractString=native_library(platform), registry=REGISTRY,
                         config::AbstractString="")
    isfile(library) || error("Native library not found: $library.")
    lib = native_library_name(platform)
    entries = [
        "META-INF/manifest.xml" => Vector{UInt8}(manifest_xml(platform)),
        "description.xml" => Vector{UInt8}(description_xml(platform, pkgversion(@__MODULE__))),
        "callfromcalc.components" => Vector{UInt8}(components_xml(lib)),
        "callfromcalc.rdb" => rdb_bytes([addin_interface(registry)]),
        "callfromcalc.functions" => Vector{UInt8}(functions_table(registry)),
        "callfromcalc.config" => Vector{UInt8}(string("version=", pkgversion(@__MODULE__), "\n", config)),
        lib => read(library),
    ]
    write(path, zip_bytes(entries))
    path
end

"""
    addin_config(; comms_dir=comms_folder(), launch=String[])

The add-in's settings, as the file `callfromcalc.config` in the extension (UTF-8, one
`key=value` per line):

- `comms_dir`: the folder of Julia's port file. The environment variable
  CALLFROMCALC_COMMS_DIR, if set where LibreOffice runs, takes precedence.
- `launch`: the command (program and arguments, separated by 0x1F) that starts Julia when a
  worksheet function finds no Julia server; empty: never start Julia.

`build_extension` adds `version`, the package's, which the add-in tells Julia.
"""
function addin_config(; comms_dir::AbstractString=comms_folder(), launch::AbstractVector=String[])
    any(s -> occursin(r"[\n\r\x1f]", s), [comms_dir; launch]) && error("Paths can't contain line breaks.")
    string("comms_dir=", comms_dir, "\n", "launch=", join(launch, '\x1f'), "\n")
end

"""
    launch_command(; startup=nothing, project=Base.active_project(), adhoc=true)

How the add-in starts Julia: this Julia, in `project`'s environment, running
`CallFromCalc.serve_launched(startup)`, which includes the file `startup` (your `@calc`
definitions), serves, and exits when LibreOffice does. `adhoc=false` turns off JLEVAL and JLCALL.
`installed_options` reads `startup` and `adhoc` back from this command: change them together.

`--threads=auto,1` gives asynchronous functions threads of their own, also before Julia 1.12.
"""
function launch_command(; startup=nothing, project=Base.active_project(), adhoc::Bool=true)
    julia = joinpath(Sys.BINDIR, Base.julia_exename())
    code = "using CallFromCalc; CallFromCalc.serve_launched(" * (startup === nothing ? "nothing" : repr(abspath(startup))) *
           (adhoc ? "" : "; adhoc=false") * ")"
    args = [julia, "--startup-file=no", "--threads=auto,1", "-e", code]
    project === nothing || insert!(args, 2, "--project=" * dirname(project))
    args
end

"""
    installed_options(config)

The options (`launch`, and if `launch` also `startup` and `adhoc`) of the `installme` that wrote the
settings `config` (the text of `callfromcalc.config`), read from its launch command.
"""
function installed_options(config::AbstractString)
    m = match(r"^launch=(.+)$"m, config)
    m === nothing && return (launch=false,)
    code = last(split(m[1], '\x1f'))
    call = match(r"serve_launched\((nothing|\"(?:[^\"\\]|\\.)*\")(; adhoc=false)?\)$", code)
    call === nothing && return (launch=true,)
    (launch=true, startup=call[1] == "nothing" ? nothing : Meta.parse(call[1])::String, adhoc=call[2] === nothing)
end

_profile_args(profile) = profile === nothing ? String[] :
    ["-env:UserInstallation=" * _file_url(profile)]

# LibreOffice needs a proper URL: a space in the path, for one, stops it from starting.
function _file_url(path)
    p = replace(abspath(path), '\\' => '/')
    keep(b) = b < 0x80 && (isletter(Char(b)) || isdigit(Char(b)) || Char(b) in "/:-._~")
    (Sys.iswindows() ? "file:///" : "file://") *
        join(keep(b) ? Char(b) : "%" * uppercase(string(b; base=16, pad=2)) for b in codeunits(p))
end

"""
    CallFromCalc.installme(; startup=nothing, launch=true, adhoc=true, profile=nothing, libreoffice=find_libreoffice(), quiet=false)

Install the CallFromCalc extension into LibreOffice (with `unopkg add --force`), with the
functions exposed so far in this session as named worksheet functions. Close LibreOffice first;
the extension is used from LibreOffice's next start.

With `launch=true`, a worksheet function that finds no Julia server starts one: this Julia,
in the active project, including the file `startup` (put your `@calc` definitions there), and
exiting when LibreOffice does. Calc waits for it (up to CALLFROMCALC_LAUNCH_TIMEOUT_MS,
default 120 s) the first time. With `launch=false`, run `serve()` yourself. A Flatpak
LibreOffice cannot start programs outside its sandbox, so it never launches Julia.

`adhoc=false` turns off `JLEVAL` and `JLCALL`, which can run any Julia code, in the Julia that
the add-in starts, so that Calc can call only the functions exposed with `@calc` or
`expose_to_calc`. It has no effect on a Julia you start yourself: use `serve(adhoc=false)`
there.

Each `installme` replaces the previous settings, so give `startup`, `launch` and `adhoc` each time.
([`register_functions`](@ref) keeps them.)

`profile` selects a LibreOffice user profile folder other than the default (used by tests).
"""
function installme(; startup=nothing, launch::Bool=true, adhoc::Bool=true, profile=nothing,
                 libreoffice::LibreOffice=find_libreoffice(), library=nothing,
                 registry=REGISTRY, quiet::Bool=false)
    lo = libreoffice
    startup === nothing || isfile(startup) || error("The startup file $startup doesn't exist.")
    if lo.kind === :flatpak && launch
        quiet || @info "A Flatpak LibreOffice can't start Julia: run `serve()` yourself before using CallFromCalc functions."
        launch = false
    end
    adhoc || launch || @warn "`adhoc=false` applies only to a Julia that Calc starts. As you will start Julia yourself, use `serve(adhoc=false)` to turn off JLEVAL and JLCALL."
    libreoffice_running() && @warn "LibreOffice seems to be running: close it, or the change will only apply once it has restarted (and unopkg may fail)."
    config = addin_config(; launch=launch ? launch_command(; startup, adhoc) : String[])
    # A Flatpak LibreOffice sees the home folder but not /tmp, so build there.
    dir = lo.kind === :flatpak ? mkpath(joinpath(homedir(), ".cache", "CallFromCalc")) : mktempdir()
    oxt = joinpath(dir, "CallFromCalc.oxt")
    build_extension(oxt; platform=lo.platform, library=something(library, native_library(lo.platform)), registry, config)
    _create_profile(lo, profile; quiet)
    _unopkg(lo, `add --force $(_profile_args(profile)) $oxt`)
    n = length(registry)
    quiet || @info "CallFromCalc installed in $lo" * (n == 0 ? "" : ", with $n named function$(n == 1 ? "" : "s")") *
                   ". Start LibreOffice again to use it."
    nothing
end

"""
    register_functions(; kwargs...)

Make the functions exposed with `@calc` or `expose_to_calc` available in Calc under their own
names (`=JL.F(...)`): reinstalls the extension with them. Close LibreOffice first, and start it
again afterwards. Until then, `=JL("f"; ...)` calls them.

The options are those of [`installme`](@ref). The `startup`, `launch` and `adhoc` that you don't give
stay as they were last installed; `startup=nothing` removes the startup file.

Julia must expose the same functions in each session: put the code that does in a file, and
give it as `startup` so that Julia started by the add-in includes it.
"""
function register_functions(; profile=nothing, libreoffice::LibreOffice=find_libreoffice(), quiet::Bool=false, kwargs...)
    inst = _installed_extension(libreoffice, profile)
    file = inst === nothing || inst.folder === nothing ? "" : joinpath(inst.folder, "callfromcalc.config")
    kept = isfile(file) ? installed_options(read(file, String)) : (;)
    kept = Base.structdiff(kept, values(kwargs))
    isempty(kept) || quiet || @info "Keeping the installed settings $(join(("$k=$(repr(v))" for (k, v) in pairs(kept)), ", "))."
    installme(; profile, libreoffice, quiet, kept..., kwargs...)
end

"""
    CallFromCalc.uninstall(; profile=nothing, libreoffice=find_libreoffice())

Remove the CallFromCalc extension from LibreOffice. Close LibreOffice first.
"""
function uninstall(; profile=nothing, libreoffice::LibreOffice=find_libreoffice(), quiet::Bool=false)
    _unopkg(libreoffice, `remove $(_profile_args(profile)) $EXTENSION_ID`)
    quiet || @info "CallFromCalc removed from $libreoffice."
    nothing
end

# The installed extension, from `unopkg list`: (version, folder) or nothing. unopkg can't
# read a profile that a running LibreOffice is using, so then look in the profile's package
# cache instead (each installed extension is unpacked there, with its description.xml).
function _installed_extension(lo::LibreOffice, profile)
    # While LibreOffice uses the profile, unopkg fails at once on Windows but may block on Linux
    # and macOS, hence the short time limit. (Whether some LibreOffice is running is no guide: it
    # may use another profile, and the package cache keeps a removed extension's files.)
    out = try
        _unopkg(lo, `list $(_profile_args(profile)) $EXTENSION_ID`; timeout=20, capture=true)
    catch
        return _scan_profile(lo, profile)
    end
    v = match(r"Version:\s*(\S+)", out)
    u = match(r"URL:\s*vnd\.sun\.star\.expand:\$UNO_USER_PACKAGES_CACHE/(\S+?\.oxt)\s", out)
    v === nothing && return nothing
    folder = u === nothing ? nothing : joinpath(_user_profile(lo, profile), "uno_packages", "cache", split(u[1], '/')...)
    (version=VersionNumber(v[1]), folder=folder)
end

# Kill `p` and every process it started. LibreOffice's soffice and unopkg are launchers for
# soffice.bin and unopkg.bin. Killing the launcher alone can leave the other running: on Windows
# unopkg.bin stays, though soffice.bin does not. Children are found through their parent, so they
# are listed before it is killed.
function _kill_tree(p::Base.Process)
    process_running(p) || return nothing
    try
        if Sys.iswindows()
            run(pipeline(`taskkill /F /T /PID $(getpid(p))`; stdout=devnull, stderr=devnull))
        else
            for pid in _descendants(getpid(p))
                run(pipeline(ignorestatus(`kill -9 $pid`); stdout=devnull, stderr=devnull))
            end
        end
    catch   # no taskkill or pgrep, or it has just ended: at least the launcher is killed, below
    end
    process_running(p) && kill(p, Base.SIGKILL)
    nothing
end

function _descendants(pid::Integer)
    children = parse.(Int, split(read(pipeline(ignorestatus(`pgrep -P $pid`); stderr=devnull), String)))
    [children; reduce(vcat, _descendants.(children); init=Int[])]
end

# Run LibreOffice's unopkg with `args`, killing it after `timeout` seconds: it can wait forever
# for a profile that a running LibreOffice holds. Returns its output if `capture`. The output
# goes to a file, not a pipe: if unopkg.bin outlived its launcher (see _kill_tree), it would hold
# a pipe open, and reading it would never end.
function _unopkg(lo::LibreOffice, args::Cmd; timeout::Real=300, capture::Bool=false)
    cmd = `$(lo.unopkg) $args`
    timedout = Ref(false)
    path, io = mktemp()
    out = try
        # Never the caller's stdout either: it may be a pipe that someone reads to the end.
        p = run(pipeline(cmd; stdout=io, stderr=capture ? devnull : io); wait=false)
        timer = Timer(timeout) do _
            process_running(p) && (timedout[] = true; _kill_tree(p))
        end
        try
            wait(p)
        finally
            close(timer)
        end
        close(io)
        s = read(path, String)
        capture || print(s)
        timedout[] && error("unopkg did not finish within $timeout s; is LibreOffice running with this profile? ($cmd)")
        success(p) || error("unopkg failed with exit code $(p.exitcode): $cmd")
        s
    finally
        isopen(io) && close(io)
        try rm(path; force=true) catch end   # a leftover unopkg.bin may still hold it (Windows)
    end
    out
end

function _scan_profile(lo::LibreOffice, profile)
    cache = joinpath(_user_profile(lo, profile), "uno_packages", "cache", "uno_packages")
    isdir(cache) || return nothing
    for d in readdir(cache; join=true), oxt in (isdir(d) ? readdir(d; join=true) : String[])
        desc = joinpath(oxt, "description.xml")
        isfile(desc) || continue
        xml = read(desc, String)
        occursin("identifier value=\"$EXTENSION_ID\"", xml) || continue
        v = match(r"<version value=\"([^\"]+)\"", xml)
        v === nothing || return (version=VersionNumber(v[1]), folder=oxt)
    end
    nothing
end

# LibreOffice's first start with a profile rebuilds it and drops any extension that unopkg had
# registered there, so start it once first if it never has been: that start creates user/config,
# which unopkg does not. Skipped while LibreOffice is running (installme warns about that).
function _create_profile(lo::LibreOffice, profile; quiet::Bool=false, timeout::Real=120)
    isdir(joinpath(_user_profile(lo, profile), "config")) && return false
    libreoffice_running() && return false
    quiet || @info "Starting LibreOffice once, headless, to create its user profile."
    p = run(pipeline(`$(lo.soffice) $(_profile_args(profile)) --headless --terminate_after_init`;
                     stdout=devnull, stderr=devnull); wait=false)
    timer = Timer(_ -> _kill_tree(p), timeout)
    try wait(p) finally close(timer) end
    isdir(joinpath(_user_profile(lo, profile), "config")) ||
        @warn "LibreOffice did not create its user profile; if CallFromCalc functions show #NAME?, start LibreOffice once and run CallFromCalc.installme() again."
    true
end

function _user_profile(lo::LibreOffice, profile)
    profile === nothing || return joinpath(abspath(profile), "user")
    lo.kind === :flatpak && return joinpath(homedir(), ".var", "app", FLATPAK_ID, "config", "libreoffice", "4", "user")
    Sys.iswindows() ? joinpath(ENV["APPDATA"], "LibreOffice", "4", "user") :
    Sys.isapple() ? joinpath(homedir(), "Library", "Application Support", "LibreOffice", "4", "user") :
    joinpath(get(ENV, "XDG_CONFIG_HOME", joinpath(homedir(), ".config")), "libreoffice", "4", "user")
end

"""
    CallFromCalc.status(; profile=nothing)

Report, and return as a NamedTuple: which LibreOffice was found and for which platform; whether
a native library for that platform is available; which version of the extension is installed;
whether it registers the functions exposed in this session; and whether a Julia server is
running.
"""
function status(; profile=nothing, io::IO=stdout)
    lo = try find_libreoffice() catch e; e end
    say(ok, s) = (printstyled(io, ok ? "  ✓ " : "  ✗ "; color=ok ? :green : :red); println(io, s))
    println(io, "CallFromCalc ", pkgversion(@__MODULE__))
    if lo isa Exception
        say(false, sprint(showerror, lo))
        return (libreoffice=nothing, library=nothing, installed=nothing, functions_current=false, serving=_server[] !== nothing)
    end
    say(true, "$lo")
    lib = try native_library(lo.platform) catch; nothing end
    say(lib !== nothing, lib === nothing ? "no native library for $(lo.platform)" : "native library: $lib")
    inst = _installed_extension(lo, profile)
    current = false
    if inst === nothing
        say(false, "the extension is not installed: run CallFromCalc.installme()")
    else
        same = inst.version == pkgversion(@__MODULE__)
        say(same, "extension $(inst.version) installed" * (same ? "" : ", but this package is $(pkgversion(@__MODULE__)): run CallFromCalc.installme()"))
        f = inst.folder === nothing ? "" : joinpath(inst.folder, "callfromcalc.functions")
        if isfile(f)
            current = read(f, String) == functions_table()
            say(current, current ? "it registers the $(length(REGISTRY)) functions exposed now" :
                "it registers different functions from those exposed now: run CallFromCalc.register_functions() if that is not intended")
        end
    end
    serving = _server[] !== nothing
    say(serving, serving ? "serving on port $(_port[])" : "not serving in this session (serve() starts it)")
    (libreoffice=lo, library=lib, installed=inst, functions_current=current, serving=serving)
end
