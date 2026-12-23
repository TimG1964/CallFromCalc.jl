# End-to-end test: cells with the same asynchronous call share one computation.
#
#   julia --project=. test/e2e_async.jl <fresh LibreOffice profile folder>
#
# A headless LibreOffice puts =JL.COUNTED(7), an async function that takes a second and counts
# its calls, into 6 cells at once and waits until all show the result. It must have been
# computed once, not once per cell, one after another. Recalculating later must compute it
# again. Not part of Pkg.test: it needs LibreOffice and installs into the profile it is given.

using CallFromCalc, Test
using CallFromCalc: find_libreoffice, installme, uninstall

profile = abspath(ARGS[1])
work = mktempdir()
ENV["CALLFROMCALC_COMMS_DIR"] = comms = mkpath(joinpath(work, "comms"))   # where installme() tells the add-in to look

startup = joinpath(work, "functions.jl")
write(startup, """
using CallFromCalc
const calls = Threads.Atomic{Int}(0)
"Doubles x after a second, counting the calls."
@calc async=true counted(x::Float64) = (Threads.atomic_add!(calls, 1); sleep(1); 2x)
""")
include(startup)
installme(; profile, startup)

include(joinpath(@__DIR__, "e2e_common.jl"))
result = run_macro(find_libreoffice(), profile, joinpath(@__DIR__, "e2e_async.bas"))
@testset "cells with the same asynchronous call" begin
    @test get(result, "values", "") == "14 14 14 14 14 14"
    @test get(result, "calls", "") == "1"
    @test get(result, "again", "") == "14 14 14 14 14 14"
    @test get(result, "calls_again", "") == "2"      # a later recalculation computes afresh
end
log = joinpath(comms, "julia.log")
isfile(log) && println("--- julia.log\n", read(log, String), "---")
uninstall(; profile)
