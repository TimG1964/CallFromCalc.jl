# End-to-end test with a Flatpak LibreOffice (org.libreoffice.LibreOffice from Flathub):
#
#   julia --project=. test/e2e_flatpak.jl
#
# A Flatpak LibreOffice can't start Julia, so this Julia serves. Installs the extension into the
# Flatpak's own profile (the default one, so run this only where that doesn't matter, as in
# CI), has the Flatpak convert a generated .ods to CSV, and checks the results. Files are kept
# under the home folder, which the Flatpak can see (unlike /tmp). Not part of Pkg.test.

using CallFromODS, Test
using CallFromODS: find_libreoffice
include(joinpath(@__DIR__, "e2e_common.jl"))

lo = find_libreoffice()
lo.kind === :flatpak || error("Found $lo, not a Flatpak LibreOffice")
work = mkpath(joinpath(homedir(), "callfromods-e2e-flatpak"))

@calc twice(x::Float64) = 2x
install()                          # says it can't launch Julia, and installs with launch off
serve()                            # in this Julia, for the Flatpak to call

ods = joinpath(work, "flatpak.ods")
write_ods(ods, FORTY_TWO)
t0 = time()
p = run_limited(`$(lo.soffice) --headless --convert-to csv --outdir $work $ods`, 300)
println("LibreOffice converted in $(round(time() - t0; digits=1)) s (exit code $(p.exitcode))")

csv = joinpath(work, "flatpak.csv")
@testset "Flatpak LibreOffice calls a Julia started by hand" begin
    @test isfile(csv)
    vals = isfile(csv) ? strip.(readlines(csv)) : String[]
    println("CSV: ", vals)
    @test vals == ["42", "42"]
    st = status()
    @test st.installed !== nothing
end
stop()
uninstall()
rm(work; recursive=true, force=true)
