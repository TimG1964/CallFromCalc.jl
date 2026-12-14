# End-to-end test: a handle sweep must keep the handle that an asynchronous cell shows, even
# while that cell's new request waits in the add-in's queue behind slow work.
#
#   julia --project=. test/e2e_sweep.jl <fresh LibreOffice profile folder>
#
# Installs the extension into the profile, with test functions in the startup file, and puts a
# Basic macro into the profile's own Standard library (which LibreOffice trusts). A headless
# LibreOffice runs the macro, which starts Julia through the add-in, then:
#   1. I1 = JL.SLOWMODEL(4), an async function returning a handle; it waits for the handle;
#   2. J1:J4 = JL.SLOWDOUBLE(...), 3-second async calls, so all 4 worker threads are busy;
#   3. asks for two sweeps in a row, waiting for each to end: during the second, the
#      recalculated I1 waits in the queue behind the slow calls started by the first;
#   4. I3 = JL.APPLY("<I1's handle>"; 3) must give 12; it gives "not found" if a sweep freed
#      the handle that I1 still shows.
# The macro writes what it saw to a file, which this script checks. Not part of Pkg.test: it
# needs LibreOffice and installs into the profile it is given.

using CallFromCalc, Test
using CallFromCalc: find_libreoffice

profile = abspath(ARGS[1])
work = mktempdir()
comms = joinpath(work, "comms")
mkpath(comms)
ENV["CALLFROMCALC_COMMS_DIR"] = comms                 # where install() tells the add-in to look
ENV["CALLFROMCALC_LOG"] = nativelog = joinpath(work, "native.log")
ENV["CALLFROMCALC_E2E_OUT"] = out = joinpath(work, "result.txt")

startup = joinpath(work, "functions.jl")
write(startup, """
using CallFromCalc
struct Model
    scale::Float64
end
CallFromCalc.SheetBridgeCore.handle_label(::Model) = "Model"
"Apply a model to a number."
@calc apply(m::Model, x::Float64) = m.scale * x
"Doubles x, slowly (3 seconds)."
@calc async=true slowdouble(x::Float64) = (sleep(3); 2x)
"A model, slowly: async and handle together."
@calc async=true handle=true slowmodel(scale::Float64) = (sleep(1); Model(scale))
""")
include(startup)
install(; profile, startup)

basic = read(joinpath(@__DIR__, "e2e_sweep.bas"), String)   # the macro LibreOffice runs
xmlesc(s) = replace(s, '&' => "&amp;", '<' => "&lt;", '>' => "&gt;", '"' => "&quot;")
write(joinpath(profile, "user", "basic", "Standard", "Module1.xba"), """
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE script:module PUBLIC "-//OpenOffice.org//DTD OfficeDocument 1.0//EN" "module.dtd">
<script:module xmlns:script="http://openoffice.org/2000/script" script:name="Module1" script:language="StarBasic">$(xmlesc(basic))</script:module>
""")

lo = find_libreoffice()
url = "file://" * (Sys.iswindows() ? "/" * replace(profile, '\\' => '/') : profile)
t0 = time()
p = run(pipeline(`$(lo.soffice) -env:UserInstallation=$url --headless --norestore macro:///Standard.Module1.Main`;
                 stdout=devnull, stderr=devnull); wait=false)
timer = Timer(_ -> process_running(p) && kill(p), 600)
wait(p); close(timer)
println("LibreOffice ran the macro in $(round(time() - t0; digits=1)) s (exit code $(p.exitcode))")

result = isfile(out) ? read(out, String) : ""
println("--- macro result\n", result, "---")
get(k) = (m = match(Regex("^$k=(.*)\$", "m"), result); m === nothing ? nothing : strip(m[1]))
@testset "a sweep keeps the handle an asynchronous cell shows" begin
    @test get("julia") == "42"
    @test startswith(something(get("handle"), ""), "jl:Model#")
    @test get("swept") == "2"
    @test get("i3") == "12"
end
if isfile(nativelog)
    println("--- native.log, sweeps\n", join(filter(contains("sweep"), readlines(nativelog)), "\n"), "\n---")
end
log = joinpath(comms, "julia.log")
isfile(log) && println("--- julia.log\n", read(log, String), "---")
uninstall(; profile)
