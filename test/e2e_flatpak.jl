# End-to-end test with a Flatpak LibreOffice (org.libreoffice.LibreOffice from Flathub):
#
#   julia --project=. test/e2e_flatpak.jl
#
# A Flatpak LibreOffice can't start Julia, so this Julia serves. Installs the extension into the
# Flatpak's own profile (the default one, so run this only where that doesn't matter, as in
# CI), has the Flatpak convert a generated .ods to CSV, and checks the results. Files are kept
# under the home folder, which the Flatpak can see (unlike /tmp). Not part of Pkg.test.

using CallFromODS, Test
using CallFromODS: find_libreoffice, portfile
include(joinpath(@__DIR__, "e2e_common.jl"))

try
lo = find_libreoffice()
lo.kind === :flatpak || error("Found $lo, not a Flatpak LibreOffice")
println("unopkg: ", lo.unopkg)
work = mkpath(joinpath(homedir(), "callfromods-e2e-flatpak"))
ENV["CALLFROMODS_LOG"] = nativelog = joinpath(work, "native.log")   # the Flatpak sees it: it's under home

@calc twice(x::Float64) = 2x
install()                          # says it can't launch Julia, and installs with launch off
serve()                            # in this Julia, for the Flatpak to call
println("Port file: ", portfile(), isfile(portfile()) ? " (exists)" : " (missing)")

ods = joinpath(work, "flatpak.ods")
write_ods(ods, FORTY_TWO)
out = joinpath(work, "soffice.out")
t0 = time()
p = open(out, "w") do io
    run_limited(`$(lo.soffice) --headless --convert-to csv --outdir $work $ods`, 300; output=io)
end
println("LibreOffice converted in $(round(time() - t0; digits=1)) s (exit code $(p.exitcode))")

csv = joinpath(work, "flatpak.csv")
vals = isfile(csv) ? strip.(readlines(csv)) : String[]
if vals != ["42", "42"]
    ci_note("Flatpak result", "exit code $(p.exitcode); CSV $(isfile(csv) ? repr(vals) : "missing")")
    ci_note("soffice output", isfile(out) ? read(out, String) : "(none)")
    ci_note("native.log", isfile(nativelog) ? read(nativelog, String) : "(none: the add-in did not load, or could not write there)")
    ci_note("unopkg list", read(ignorestatus(`$(lo.unopkg) list`), String))
end
@testset "Flatpak LibreOffice calls a Julia started by hand" begin
    @test isfile(csv)
    println("CSV: ", vals)
    @test vals == ["42", "42"]
    @test status().installed !== nothing
end
stop()
uninstall()
rm(work; recursive=true, force=true)
catch e
    e isa Test.TestSetException || ci_note("Flatpak test error", sprint(showerror, e, catch_backtrace()))
    rethrow()
end
