# End-to-end test with a Flatpak LibreOffice (org.libreoffice.LibreOffice from Flathub):
#
#   julia --project=. test/e2e_flatpak.jl
#
# A Flatpak LibreOffice can't start Julia, so this Julia serves. Installs the extension into the
# Flatpak's own profile (the default one, so run this only where that doesn't matter, as in
# CI), has the Flatpak convert a generated .ods to CSV, and checks the results. Files are kept
# under the home folder, which the Flatpak can see (unlike /tmp). Not part of Pkg.test.

using CallFromCalc, Test
using CallFromCalc: find_libreoffice, portfile
include(joinpath(@__DIR__, "e2e_common.jl"))

try
lo = find_libreoffice()
lo.kind === :flatpak || error("Found $lo, not a Flatpak LibreOffice")
println("unopkg: ", lo.unopkg)
work = mkpath(joinpath(homedir(), "callfromcalc-e2e-flatpak"))
ENV["CALLFROMCALC_LOG"] = nativelog = joinpath(work, "native.log")   # the Flatpak sees it: it's under home

@calc twice(x::Float64) = 2x
# Create the Flatpak's profile first, as the other CI jobs do: does an install into a profile
# that LibreOffice has never started with get lost?
if get(ENV, "FLATPAK_INIT_PROFILE", "1") == "1"
    run_limited(`$(lo.soffice) --headless --terminate_after_init`, 300)
    println("Profile initialised")
end
install()                         # says it can't launch Julia, and installs with launch off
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
    # Why the extension is "not registered": LibreOffice's own account, and what it checks.
    alog = joinpath(work, "unopkg-add.log")
    oxt = joinpath(homedir(), ".cache", "CallFromCalc", "CallFromCalc.oxt")
    addout = read(ignorestatus(pipeline(`$(lo.unopkg) add --force -v --log-file $alog $oxt`; stderr=stdout)), String)
    ci_note("unopkg add -v", addout * "\n" * (isfile(alog) ? read(alog, String) : "(no log file)"))
    fp = Sys.which("flatpak")
    sh(script) = read(ignorestatus(pipeline(`$fp run --command=sh $(CallFromCalc.FLATPAK_ID) -c $script`; stderr=stdout)), String)
    # LibreOffice's own deployment log, from a re-add inside the sandbox.
    unopkg_path = CallFromCalc._flatpak_unopkg(fp)
    salcmd = `$fp run --env=SAL_LOG=+INFO.desktop.deployment+WARN --command=$unopkg_path $(CallFromCalc.FLATPAK_ID) add --force -v $oxt`
    ci_note("SAL_LOG deployment", read(ignorestatus(pipeline(salcmd; stderr=stdout)), String))
    reg = joinpath(homedir(), ".var", "app", CallFromCalc.FLATPAK_ID, "config", "libreoffice", "4", "user", "uno_packages", "cache", "registry")
    isdir(reg) && for (root, _, fs) in walkdir(reg), f in fs
        endswith(f, ".xml") && ci_note("registry $(relpath(joinpath(root, f), reg))", read(joinpath(root, f), String))
    end
    isdir(reg) || ci_note("registry", "(no $reg)")
    ci_note("sandbox", sh("uname -m; ls /app/libreoffice/program | grep -i -E 'rc\$|version' ; cat /app/libreoffice/program/versionrc /app/libreoffice/program/bootstraprc 2>&1 | head -40"))
    prof = joinpath(homedir(), ".var", "app", CallFromCalc.FLATPAK_ID, "config", "libreoffice", "4", "user", "uno_packages", "cache")
    files = String[]
    isdir(prof) && for (root, _, fs) in walkdir(prof), f in fs
        p = joinpath(root, f)
        push!(files, p)
        (endswith(f, ".xml") || endswith(f, "unorc") || f == "description.xml") && filesize(p) < 4000 && push!(files, read(p, String))
    end
    ci_note("profile uno_packages", join(files, "\n"))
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
