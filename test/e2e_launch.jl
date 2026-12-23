# End-to-end test with a real LibreOffice, and no other tools: LibreOffice starts Julia.
#
#   julia --project=. test/e2e_launch.jl <fresh LibreOffice profile folder>
#
# Installs the extension into the profile (with this package's Julia set to be started by the
# add-in), then has a headless LibreOffice convert a generated .ods to CSV. Its formulas call
# Julia and have no stored results, so LibreOffice computes them while loading. No Julia is
# running, so the first call starts one. Checks the CSV, then that the Julia stops once
# LibreOffice has exited and says why in julia.log. Then does it again, installed with
# adhoc=false and then registered again without saying so (register_functions keeps the
# settings): JLEVAL must be refused, and the exposed function must still work. Not part of
# Pkg.test: it needs LibreOffice and installs into the profile it is given.

using CallFromCalc, Test
using CallFromCalc: find_libreoffice, installme, uninstall, comms_folder

profile = abspath(ARGS[1])
work = mktempdir()
comms = joinpath(work, "comms")
ENV["CALLFROMCALC_COMMS_DIR"] = comms          # where installme() tells the add-in to look
mkpath(comms)

startup = joinpath(work, "functions.jl")
write(startup, "using CallFromCalc\n@calc twice(x::Float64) = 2x\n")
include(startup)
installme(; profile, startup)

include(joinpath(@__DIR__, "e2e_common.jl"))
ods = joinpath(work, "launch.ods")
# Calc's own complex-number functions must be able to read a complex result.
complex_cell(f) = "of:=$f(ORG.CALLFROMCALC.CALLFROMCALC.JLEVAL(&quot;42.0-2im&quot;))"
write_ods(ods, [FORTY_TWO; complex_cell("IMREAL"); complex_cell("IMAGINARY")])

lo = find_libreoffice()
url = CallFromCalc._file_url(profile)
t0 = time()
p = run_limited(`$(lo.soffice) -env:UserInstallation=$url --headless --convert-to csv --outdir $work $ods`, 300)
println("LibreOffice converted in $(round(time() - t0; digits=1)) s (exit code $(p.exitcode))")

csv = joinpath(work, "launch.csv")
log = joinpath(comms, "julia.log")
showlog() = isfile(log) ? println("--- julia.log\n", read(log, String), "---") : println("(no julia.log)")
@testset "LibreOffice starts Julia" begin
    @test isfile(csv)
    vals = isfile(csv) ? strip.(readlines(csv)) : String[]
    println("CSV: ", vals)
    @test vals == ["42", "42", "42", "-2"]

    # The launched Julia must notice that LibreOffice has gone, stop, and say so.
    portfile = joinpath(comms, "Port.txt")
    t = time()
    while isfile(portfile) && time() - t < 20
        sleep(0.25)
    end
    @test !isfile(portfile)
    text = isfile(log) ? read(log, String) : ""
    @test occursin("has exited: stopping", text)
end
showlog()

installme(; profile, startup, adhoc=false)
register_functions(; profile)                 # keeps startup and adhoc=false
ods = joinpath(work, "adhoc.ods")
write_ods(ods, [FORTY_TWO; addin_formula("jl", "&quot;twice&quot;;21"); addin_formula("jlError", "")])
run_limited(`$(lo.soffice) -env:UserInstallation=$url --headless --convert-to csv --outdir $work $ods`, 300)
csv = joinpath(work, "adhoc.csv")
@testset "JLEVAL turned off with installme(adhoc=false), and kept by register_functions" begin
    @test isfile(csv)
    vals = isfile(csv) ? strip.(readlines(csv)) : String[]
    println("CSV: ", vals)
    @test length(vals) == 4 && occursin("JLEVAL is turned off", vals[1]) && vals[2] == vals[3] == "42"
    @test last(vals) == "No error in this Julia session yet."
end
uninstall(; profile)
