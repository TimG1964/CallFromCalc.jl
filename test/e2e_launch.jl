# End-to-end test with a real LibreOffice, and no other tools: LibreOffice starts Julia.
#
#   julia --project=. test/e2e_launch.jl <fresh LibreOffice profile folder>
#
# Installs the extension into the profile (with this package's Julia set to be started by the
# add-in), then has a headless LibreOffice convert a generated .ods to CSV. Its formulas call
# Julia and have no stored results, so LibreOffice computes them while loading. No Julia is
# running, so the first call starts one. Checks the CSV, then that the Julia stops once
# LibreOffice has exited and says why in julia.log. Not part of Pkg.test: it needs LibreOffice
# and installs into the profile it is given.

using CallFromODS, Test
using CallFromODS: zip_bytes, mangle, find_libreoffice, comms_folder

profile = abspath(ARGS[1])
work = mktempdir()
comms = joinpath(work, "comms")
ENV["CALLFROMODS_COMMS_DIR"] = comms          # where install() tells the add-in to look
mkpath(comms)

startup = joinpath(work, "functions.jl")
write(startup, "using CallFromODS\n@calc twice(x::Float64) = 2x\n")
include(startup)
install(; profile, startup)

# A spreadsheet whose cells call Julia, with no stored results.
fn(method) = "ORG.CALLFROMODS.CALLFROMODS." * uppercase(method)
cells = ["of:=$(fn("jlEval"))(&quot;6*7&quot;)", "of:=$(fn("jf" * mangle("JL.twice")))(21)"]
rows = join(("<table:table-row><table:table-cell table:formula=\"$f\"/></table:table-row>" for f in cells))
content = """<?xml version="1.0" encoding="UTF-8"?>
<office:document-content xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0"
 xmlns:table="urn:oasis:names:tc:opendocument:xmlns:table:1.0"
 xmlns:of="urn:oasis:names:tc:opendocument:xmlns:of:1.2" office:version="1.3">
<office:body><office:spreadsheet><table:table table:name="Sheet1">$rows</table:table></office:spreadsheet></office:body>
</office:document-content>"""
manifest = """<?xml version="1.0" encoding="UTF-8"?>
<manifest:manifest xmlns:manifest="urn:oasis:names:tc:opendocument:xmlns:manifest:1.0" manifest:version="1.3">
 <manifest:file-entry manifest:full-path="/" manifest:media-type="application/vnd.oasis.opendocument.spreadsheet"/>
 <manifest:file-entry manifest:full-path="content.xml" manifest:media-type="text/xml"/>
</manifest:manifest>"""
ods = joinpath(work, "launch.ods")
write(ods, zip_bytes(["mimetype" => codeunits("application/vnd.oasis.opendocument.spreadsheet"),
                      "content.xml" => codeunits(content), "META-INF/manifest.xml" => codeunits(manifest)]))

lo = find_libreoffice()
url = "file://" * (Sys.iswindows() ? "/" * replace(profile, '\\' => '/') : profile)
t0 = time()
p = run(pipeline(`$(lo.soffice) -env:UserInstallation=$url --headless --convert-to csv --outdir $work $ods`;
                 stdout=devnull, stderr=devnull); wait=false)
timer = Timer(_ -> process_running(p) && kill(p), 300)
wait(p); close(timer)
println("LibreOffice converted in $(round(time() - t0; digits=1)) s (exit code $(p.exitcode))")

csv = joinpath(work, "launch.csv")
log = joinpath(comms, "julia.log")
showlog() = isfile(log) ? println("--- julia.log\n", read(log, String), "---") : println("(no julia.log)")
@testset "LibreOffice starts Julia" begin
    @test isfile(csv)
    vals = isfile(csv) ? strip.(readlines(csv)) : String[]
    println("CSV: ", vals)
    @test vals == ["42", "42"]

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
uninstall(; profile)
