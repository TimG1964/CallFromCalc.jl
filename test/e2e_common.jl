# Shared by the end-to-end tests (test/e2e_*.jl).

using CallFromODS: zip_bytes, mangle

"An ODF formula calling add-in method `method` (\"jlEval\", or \"jf\" * mangle(name))."
addin_formula(method, args) = "of:=ORG.CALLFROMODS.CALLFROMODS.$(uppercase(method))($args)"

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

"Run `cmd`, killing it after `limit` seconds; returns the process."
function run_limited(cmd, limit)
    p = run(pipeline(cmd; stdout=devnull, stderr=devnull); wait=false)
    timer = Timer(_ -> process_running(p) && kill(p), limit)
    wait(p); close(timer)
    p
end
