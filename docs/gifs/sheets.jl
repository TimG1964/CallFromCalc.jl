# Writes .ods spreadsheets from formulas as Calc displays them. Used to prepare the demos'
# spreadsheets, and to check the documentation's formulas with a headless LibreOffice.

using CallFromCalc: zip_bytes, mangle

xmlesc(s) = replace(String(s), "&" => "&amp;", "<" => "&lt;", ">" => "&gt;", "\"" => "&quot;")
const ADDIN = "ORG.CALLFROMCALC.CALLFROMCALC."

"A formula as Calc shows it (`=JL.BIRTHDAY(A1:A3; 365)`) in the form an .ods file stores."
function odf_formula(f, named=String[])
    parts = split(f[2:end], '"')            # odd parts are outside string literals
    for i in 1:2:length(parts)
        s = replace(parts[i], r"\b([A-Z]{1,3}[0-9]+):([A-Z]{1,3}[0-9]+)\b" => s"[.\1:.\2]")
        s = replace(s, r"(?<![.\w\[:])([A-Z]{1,3}[0-9]+)(?![\w(\]:.])" => s"[.\1]")
        s = replace(s, r"\b(JLEVAL|JLCALL|JLLASTERROR|JL)\(" => m -> ADDIN * m)
        s = replace(s, r"\bJL\.([\p{L}\p{N}_]+)\(" => m -> ADDIN * uppercase("JF" * mangle(chop(m))) * "(")
        for n in named
            s = replace(s, Regex("\\b$n\\(") => ADDIN * uppercase("JF" * mangle(n)) * "(")
        end
        parts[i] = s
    end
    "of:=" * join(parts, '"')
end

colnum(s) = foldl((n, c) -> 26n + (c - 'A' + 1), s; init=0)
function cellpos(ref)
    m = match(r"^([A-Z]+)([0-9]+)$", ref)
    parse(Int, m[2]), colnum(m[1])
end

"""
    write_sheet(path, cells; widths, names, styles, named)

`cells` maps "A1" to a number, text, a formula (text starting with `=`), or
`(formula, rows, columns)` for an array formula. `widths` maps a column letter to its width,
`names` a name to the cell it refers to, and `styles` a cell to "note" or "title". `named`
lists registered worksheet functions without the `JL.` prefix.
"""
function write_sheet(path, cells; widths=Dict(), names=Dict(), styles=Dict(), named=String[])
    pos = Dict{Tuple{Int,Int},Tuple{String,Any}}(cellpos(k) => (k, v) for (k, v) in cells)
    for k in keys(styles); get!(pos, cellpos(k), (k, nothing)); end
    ncols = maximum(last, keys(pos); init=1)
    ncols = max(ncols, maximum(colnum, keys(widths); init=1))
    io = IOBuffer()
    for c in 1:ncols
        w = get(widths, string('A' + c - 1), nothing)
        print(io, "<table:table-column", w === nothing ? "" : " table:style-name=\"co$c\"", "/>")
    end
    for r in 1:maximum(first, keys(pos); init=1)
        print(io, "<table:table-row>")
        for c in 1:ncols
            k, v = get(pos, (r, c), ("", nothing))
            st = haskey(styles, k) ? " table:style-name=\"$(styles[k])\"" : ""
            if v === nothing
                print(io, "<table:table-cell$st/>")
            elseif v isa Number
                print(io, "<table:table-cell$st office:value-type=\"float\" office:value=\"$v\"/>")
            elseif v isa Tuple
                print(io, "<table:table-cell$st table:number-matrix-rows-spanned=\"$(v[2])\" table:number-matrix-columns-spanned=\"$(v[3])\" table:formula=\"$(xmlesc(odf_formula(v[1], named)))\"/>")
            elseif startswith(v, "=")
                print(io, "<table:table-cell$st table:formula=\"$(xmlesc(odf_formula(v, named)))\"/>")
            else
                print(io, "<table:table-cell$st office:value-type=\"string\"><text:p>$(xmlesc(v))</text:p></table:table-cell>")
            end
        end
        print(io, "</table:table-row>")
    end
    cols = join("<style:style style:name=\"co$(colnum(k))\" style:family=\"table-column\"><style:table-column-properties style:column-width=\"$w\"/></style:style>" for (k, w) in widths)
    ranges = join("<table:named-range table:name=\"$n\" table:base-cell-address=\"\$Sheet1.\$A\$1\" table:cell-range-address=\"\$Sheet1.$(replace(ref, r"([A-Z]+)([0-9]+)" => s"$\1$\2"))\"/>" for (n, ref) in names)
    content = """<?xml version="1.0" encoding="UTF-8"?>
<office:document-content xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:table="urn:oasis:names:tc:opendocument:xmlns:table:1.0" xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0" xmlns:style="urn:oasis:names:tc:opendocument:xmlns:style:1.0" xmlns:fo="urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0" xmlns:of="urn:oasis:names:tc:opendocument:xmlns:of:1.2" office:version="1.3">
<office:automatic-styles>$cols
<style:style style:name="note" style:family="table-cell"><style:text-properties fo:color="#a0522d" fo:font-style="italic"/></style:style>
<style:style style:name="title" style:family="table-cell"><style:text-properties fo:font-weight="bold" fo:font-size="14pt"/></style:style>
</office:automatic-styles>
<office:body><office:spreadsheet><table:table table:name="Sheet1">$(String(take!(io)))</table:table><table:named-expressions>$ranges</table:named-expressions></office:spreadsheet></office:body></office:document-content>"""
    manifest = """<?xml version="1.0" encoding="UTF-8"?>
<manifest:manifest xmlns:manifest="urn:oasis:names:tc:opendocument:xmlns:manifest:1.0" manifest:version="1.3"><manifest:file-entry manifest:full-path="/" manifest:media-type="application/vnd.oasis.opendocument.spreadsheet"/><manifest:file-entry manifest:full-path="content.xml" manifest:media-type="text/xml"/></manifest:manifest>"""
    write(path, zip_bytes(["mimetype" => codeunits("application/vnd.oasis.opendocument.spreadsheet"),
                           "content.xml" => codeunits(content), "META-INF/manifest.xml" => codeunits(manifest)]))
    path
end
