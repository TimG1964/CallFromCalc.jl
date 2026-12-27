# End-to-end test: worksheet functions in formulas that spill, and inside LAMBDA.
#
#   julia --project=. test/e2e_spill.jl <fresh LibreOffice profile folder>
#
# A headless LibreOffice opens a spreadsheet whose formulas call Julia, some marked to spill as
# LibreOffice 27.2 saves them, and reports what their cells show, before and after an input
# changes. Next to those with LAMBDA, the same formula with Calc's own functions must show the
# same. Then formulas are entered as if typed, for what spills with Enter alone. Before
# LibreOffice 27.2, which has no LAMBDA, it checks only that a formula marked to spill fills the
# range saved with it, and array formulas. Not part of Pkg.test: it needs LibreOffice and
# installs into the profile it is given.
#
# The documentation tells users of some limits of LibreOffice's. If one has gone, the test says so but
# doesn't fail: it is the documentation (docs/src/functions.md) that needs changing.

using CallFromCalc, Test
using CallFromCalc: find_libreoffice, installme, uninstall, mangle

profile = abspath(ARGS[1])
work = mktempdir()
ENV["CALLFROMCALC_COMMS_DIR"] = mkpath(joinpath(work, "comms"))   # where installme() tells the add-in to look

startup = joinpath(work, "functions.jl")
write(startup, """
using CallFromCalc
@calc twice(x::Float64) = 2x
@calc addto(a::Float64, x::Float64) = a + x
@calc total(v::Vector{Float64}) = sum(v)
""")
include(startup)
installme(; profile, startup)
include(joinpath(@__DIR__, "e2e_common.jl"))

# ---- the spreadsheet: 1, 2, 3 in A1:A3 and 10, 20, 30 in B1:B3
addin(method, args) = "ORG.CALLFROMCALC.CALLFROMCALC.$(uppercase(method))($args)"
jl(name, args) = addin("jf" * mangle("JL." * name), args)
ms(name, args) = "COM.MICROSOFT.$name($args)"
lambda(vars, body) = ms("LAMBDA", join("_xlpm." .* vars, ";") * ";" * body)
const A, AB = "[.A1:.A3]", "[.A1:.B3]"
matrix = addin("jlEval", "\"[1 2; 3 4]\"")
ranges(f, args) = addin("jlCall", "\"$f\";$args")

# (what it is, our formula, Calc's own or "", rows and columns saved, spills?, result, result once A3 is 100)
const ANY_VERSION = [
    ("JLEVAL, marked to spill", matrix, "", (2, 2), true, "1 2 /3 4 /  ", "1 2 /3 4 /  "),
    ("an array formula, its last range the longest", ranges("(p, x) -> x .* sum(p)", "[.B1:.B2];$A"), "", (3, 1), false,
     "30  /60  /90  ", "30  /60  /3000  "),
]
const NEEDS_27_2 = [
    ("JLEVAL, saved as one cell", matrix, "", (1, 1), true, "1 2 /3 4 /  ", "1 2 /3 4 /  "),
    ("HSTACK of JLEVAL", ms("HSTACK", matrix), "", (1, 1), true, "1 2 /3 4 /  ", "1 2 /3 4 /  "),
    ("the # of a formula that spills", ranges("sum", "[.D1]#"), "", (1, 1), false, "10  /  /  ", "10  /  /  "),
    ("MAP", ms("MAP", "$A;" * lambda(["x"], jl("twice", "_xlpm.x"))), ms("MAP", "$A;" * lambda(["x"], "2*_xlpm.x")), (1, 1), true,
     "2  /4  /6  ", "2  /4  /200  "),
    ("BYROW", ms("BYROW", "$AB;" * lambda(["r"], ranges("sum", "_xlpm.r"))), ms("BYROW", "$AB;" * lambda(["r"], "SUM(_xlpm.r)")), (1, 1), true,
     "11  /22  /33  ", "11  /22  /130  "),
    ("BYCOL", ms("BYCOL", "$AB;" * lambda(["c"], jl("total", "_xlpm.c"))), ms("BYCOL", "$AB;" * lambda(["c"], "SUM(_xlpm.c)")), (1, 1), true,
     "6 60 /  /  ", "103 60 /  /  "),
    ("REDUCE", ms("REDUCE", "0;$A;" * lambda(["a", "x"], jl("addto", "_xlpm.a;_xlpm.x"))), ms("REDUCE", "0;$A;" * lambda(["a", "x"], "_xlpm.a+_xlpm.x")), (1, 1), true,
     "6  /  /  ", "103  /  /  "),
    ("SCAN", ms("SCAN", "0;$A;" * lambda(["a", "x"], jl("addto", "_xlpm.a;_xlpm.x"))), ms("SCAN", "0;$A;" * lambda(["a", "x"], "_xlpm.a+_xlpm.x")), (1, 1), true,
     "1  /3  /6  ", "1  /3  /103  "),
    ("MAKEARRAY", ms("MAKEARRAY", "2;3;" * lambda(["r", "c"], jl("addto", "_xlpm.r*10;_xlpm.c"))), ms("MAKEARRAY", "2;3;" * lambda(["r", "c"], "_xlpm.r*10+_xlpm.c")), (1, 1), true,
     "11 12 13/21 22 23/  ", "11 12 13/21 22 23/  "),
]
const SAVED = [ANY_VERSION; NEEDS_27_2]

function write_fods(path)
    attr(s) = replace(s, "&" => "&amp;", "\"" => "&quot;", "<" => "&lt;", ">" => "&gt;")
    cells = Dict{Tuple{Int,Int},String}()
    for i in 1:3
        cells[(i, 1)] = "<table:table-cell office:value-type=\"float\" office:value=\"$i\"/>"
        cells[(i, 2)] = "<table:table-cell office:value-type=\"float\" office:value=\"$(10i)\"/>"
    end
    for (k, (_, ours, calc, (r, c), spill, _, _)) in enumerate(SAVED), (col, f) in (4 => ours, 8 => calc)
        isempty(f) && continue
        cells[(5k - 4, col)] = "<table:table-cell table:formula=\"$(attr("of:=" * f))\" table:number-matrix-rows-spanned=\"$r\" " *
                               "table:number-matrix-columns-spanned=\"$c\"$(spill ? " loext:spill=\"true\"" : "")/>"
    end
    rows = join("<table:table-row>" * join(get(cells, (i, j), "<table:table-cell/>") for j in 1:10) * "</table:table-row>" for i in 1:5length(SAVED))
    write(path, """<?xml version="1.0" encoding="UTF-8"?>
    <office:document xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0"
     xmlns:table="urn:oasis:names:tc:opendocument:xmlns:table:1.0" xmlns:of="urn:oasis:names:tc:opendocument:xmlns:of:1.2"
     xmlns:loext="urn:org:documentfoundation:names:experimental:office:xmlns:loext:1.0"
     office:version="1.3" office:mimetype="application/vnd.oasis.opendocument.spreadsheet">
    <office:body><office:spreadsheet><table:table table:name="Sheet1">$rows</table:table></office:spreadsheet></office:body></office:document>""")
end

# ---- typed with Enter alone: (formula, result), then the limits that the documentation gives
const TYPED = [
    ("=HSTACK(JLEVAL(\"[1 2; 3 4]\"))", "1 2 /3 4 /  "),
    ("=SORT(JLEVAL(\"[3;1;2]\"))", "1  /2  /3  "),
    ("=HSTACK(MAP(A1:A3,LAMBDA(x,JL.TWICE(x))))", "2  /4  /6  "),
    ("=HSTACK(BYCOL(A1:B3,LAMBDA(q,JL.TOTAL(q))))", "6 60 /  /  "),
    ("=REDUCE(0,A1:A3,LAMBDA(p,q,JL.ADDTO(p,q)))", "6  /  /  "),
    ("=HSTACK(SCAN(0,A1:A3,LAMBDA(p,q,JL.ADDTO(p,q))))", "1  /3  /6  "),
    ("=MAKEARRAY(2,3,LAMBDA(p,q,JL.ADDTO(p*10,q)))", "11 12 13/21 22 23/  "),
]
const LIMITS = [
    ("=JLEVAL(\"1:3\")", "1  /  /  ", "an extension's function doesn't spill with Enter alone"),
    ("=MAP(A1:A3,LAMBDA(x,JL.TWICE(x)))", "2  /  /  ", "MAP doesn't spill with Enter alone"),
    ("=BYCOL(A1:B3,JL.TOTAL)", "Err:542  /  /  ", "BYCOL can't be given an extension's function by name alone"),
]

ENV["CALLFROMCALC_E2E_FILE"] = file = joinpath(work, "spill.fods")
write_fods(file)
ENV["CALLFROMCALC_E2E_COUNT"] = string(length(SAVED))
ENV["CALLFROMCALC_E2E_TYPED"] = join(first.([TYPED; LIMITS]), "\n")
result = run_macro(find_libreoffice(), profile, joinpath(@__DIR__, "e2e_spill.bas"))
shows(key) = get(result, key, "(none)")
supported = shows("supported") == "1"
# get's values are stripped, so compare without the blanks at the ends.
same(key, expected) = shows(key) == strip(expected)

@testset "formulas that spill, and LAMBDA" begin
    @test shows("end") == "1"                                      # the macro got to its end
    @testset "$name" for (k, (name, _, calc, _, _, before, after)) in enumerate(SAVED)
        k > length(ANY_VERSION) && !supported && continue
        @test same("file$k", before)
        @test same("changed$k", after)
        isempty(calc) || @test shows("file$k") == shows("calc$k")
    end
    if supported
        @testset "typed: $f" for (k, (f, expected)) in enumerate(TYPED)
            @test same("typed$k", expected)
        end
    end
end
if supported
    for (k, (f, expected, limit)) in enumerate(LIMITS)
        got = shows("typed$(length(TYPED) + k)")
        got == strip(expected) || ci_note("A limit in docs/src/functions.md may have gone", "$limit: $f now shows $got")
    end
else
    println("This LibreOffice is older than 27.2: the formulas that need it weren't checked.")
end
uninstall(; profile)
