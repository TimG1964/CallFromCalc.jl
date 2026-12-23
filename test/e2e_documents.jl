# End-to-end test: a handle sweep recalculates every document, however many are open.
#
#   julia --project=. test/e2e_documents.jl <fresh LibreOffice profile folder>
#
# A headless LibreOffice opens 70 spreadsheets, each showing a handle, and a sweep runs. All 70
# objects must still be there: one whose document the sweep missed would have been freed. Not
# part of Pkg.test: it needs LibreOffice and installs into the profile it is given.

using CallFromCalc, Test
using CallFromCalc: find_libreoffice, installme, uninstall

profile = abspath(ARGS[1])
work = mktempdir()
ENV["CALLFROMCALC_COMMS_DIR"] = mkpath(joinpath(work, "comms"))   # where installme() tells the add-in to look
ENV["CALLFROMCALC_LOG"] = nativelog = joinpath(work, "native.log")

startup = joinpath(work, "functions.jl")
write(startup, """
using CallFromCalc
struct Model; k::Float64; end
"A model."
@calc handle=true model(k::Float64) = Model(k)
""")
include(startup)
installme(; profile, startup)

include(joinpath(@__DIR__, "e2e_common.jl"))
result = run_macro(find_libreoffice(), profile, joinpath(@__DIR__, "e2e_documents.bas"))
@testset "a sweep recalculates every document" begin
    @test get(result, "made", "") == "70"
    @test get(result, "swept", "") == "1"
    @test get(result, "kept", "") == "70"
    @test get(result, "same", "") == "yes"
end
isfile(nativelog) && println(join(filter(contains("sweep"), readlines(nativelog)), "\n"))
uninstall(; profile)
