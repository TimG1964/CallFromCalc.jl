# Shared by the end-to-end tests (test/e2e_*.jl).

using CallFromCalc: zip_bytes, mangle

"An ODF formula calling add-in method `method` (\"jlEval\", or \"jf\" * mangle(name))."
addin_formula(method, args) = "of:=ORG.CALLFROMCALC.CALLFROMCALC.$(uppercase(method))($args)"

"""
    write_ods(path, formulas)

A one-column spreadsheet whose cells hold `formulas` (ODF formula attributes, XML-escaped),
with no stored results, so that LibreOffice computes them when it loads the file.
"""
function write_ods(path, formulas)
    rows = join(("<table:table-row><table:table-cell table:formula=\"$f\"/></table:table-row>" for f in formulas))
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
    write(path, zip_bytes(["mimetype" => codeunits("application/vnd.oasis.opendocument.spreadsheet"),
                           "content.xml" => codeunits(content), "META-INF/manifest.xml" => codeunits(manifest)]))
end

"The two test cells: JLEVAL(\"6*7\") and JL.twice(21), both 42."
const FORTY_TWO = [addin_formula("jlEval", "&quot;6*7&quot;"), addin_formula("jf" * mangle("JL.twice"), "21")]

"Run `cmd`, killing it after `limit` seconds; returns the process. Its output goes to `output`."
function run_limited(cmd, limit; output=devnull)
    p = run(pipeline(cmd; stdout=output, stderr=output); wait=false)
    timer = Timer(_ -> process_running(p) && kill(p), limit)
    wait(p); close(timer)
    p
end

"""
    ci_note(title, text)

Show `text` in GitHub Actions as an annotation (which the public API returns, unlike job
logs), and print it.
"""
function ci_note(title, text)
    println("--- $title\n$text\n---")
    if get(ENV, "GITHUB_ACTIONS", "") == "true"
        esc = replace(last(String(text), 3000), "%" => "%25", "\r" => "", "\n" => "%0A")
        println("::notice title=$title::$esc")
    end
end

"""
    run_macro(lo, profile, file; limit=600)

Have a headless LibreOffice run `Main` of the Basic code in `file` (with e2e_helpers.bas), and
return the `key=value` lines it reported, as a Dict. The macro goes into the profile's own
Standard library, which LibreOffice trusts, so this must be a test profile.
"""
function run_macro(lo, profile, file; limit=600)
    basic = read(joinpath(@__DIR__, "e2e_helpers.bas"), String) * read(file, String)
    esc = replace(basic, '&' => "&amp;", '<' => "&lt;", '>' => "&gt;", '"' => "&quot;")
    write(joinpath(profile, "user", "basic", "Standard", "Module1.xba"), """
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE script:module PUBLIC "-//OpenOffice.org//DTD OfficeDocument 1.0//EN" "module.dtd">
    <script:module xmlns:script="http://openoffice.org/2000/script" script:name="Module1" script:language="StarBasic">$esc</script:module>
    """)
    out = tempname()
    url = CallFromCalc._file_url(profile)
    t0 = time()
    p = withenv("CALLFROMCALC_E2E_OUT" => out) do
        run_limited(`$(lo.soffice) -env:UserInstallation=$url --headless --norestore macro:///Standard.Module1.Main`, limit)
    end
    println("LibreOffice ran the macro in $(round(time() - t0; digits=1)) s (exit code $(p.exitcode))")
    result = isfile(out) ? read(out, String) : ""
    println("--- macro result\n", result, "---")
    Dict(String(strip(k)) => String(strip(v)) for (k, v) in (split(l, '='; limit=2) for l in eachline(IOBuffer(result)) if occursin('=', l)))
end
