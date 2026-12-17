# The demos: for each GIF, the prepared spreadsheet and what is typed into it.
#
# Adapted from the sheets of CallFromExcel.jl's workbooks/CallFromExcel-GIFMaker.xlsm
# (https://github.com/PGS62/CallFromExcel.jl, MIT, (c) Philip Swannell).
#
# Steps: ("A1", text) goes to the cell and types text, ending with Enter. Options:
# array=true ends with Ctrl+Shift+Enter; between= and after= are delays in seconds.
# (:column, "A4", values) and (:row, "A4", values) type values quickly. (:keys, "Ctrl+Shift+F9")
# presses keys, (:wait, 2) waits, and (:julia, text) types into the Julia window.

note(ref) = "=IF(ISFORMULA($ref); \"Formula at $ref is \" & FORMULA($ref); \"\")"
step(args...; kw...) = (args, (; kw...))

struct Demo
    size::Tuple{Int,Int}          # of the recording, in pixels on a display scaled to 150%
    julia::Int                    # width of the Julia window in it, or 0 for none
    widths::Dict{String,String}
    names::Dict{String,String}
    notes::Vector{Pair{String,String}}     # where the "Formula at" note goes => the formula's cell
    steps::Vector{Any}
end

const DEMOS = Dict(
"demo" => Demo((1466, 1089), 480, Dict("A"=>"2.6cm"), Dict(),
    ["A3"=>"A4", "E6"=>"E7", "A11"=>"A12", "B14"=>"B15", "A22"=>"A23", "A25"=>"A26"], [
    step(:julia, "using CallFromCalc"; after=1.5),
    step(:julia, "serve(show_results=true)"; after=3),
    step("A1", "Calling Julia from Calc"; after=1),
    step("A4", "=JLEVAL(\"using LinearAlgebra\")"; after=2),
    step(:row, "A7", [1, -2, 0]), step(:row, "A8", [2, 1, 0]), step(:row, "A9", [0, 0, 3]),
    step("E7", "=JLCALL(\"eigvals\"; A7:C9)"; array=true, after=3),
    step("A12", "=JLEVAL(\"@calc broadcast=true birthday(n::Int) = 1 - prod((365-k)/365 for k in 0:n-1)\")"; after=2),
    step(:column, "A15", 20:25),
    step("B15", "=JL(\"JL.birthday\"; A15:A20)"; array=true, after=4),
    step("A23", "=JLEVAL(\"string(factorial(big(60)))\")"; after=2),
    step("A26", "=FACT(60)"; after=4)]),

"exposingexistingjuliafunctions" => Demo((1466, 900), 0, Dict("A"=>"3cm","B"=>"3cm"), Dict(),
    ["D3"=>"D4", "B7"=>"B8", "F7"=>"F8"], [
    step("A1", "Exposing existing Julia functions"; after=1),
    step("A4", "=0.1+0.2"), step("A5", "0.3"),
    step("D4", "=JL.BITSTRING(A4:A5)"; array=true, after=3),
    step(:column, "A8", ["deliver","desserts","looter","nametag","recaps","reward","stinker","scares","sleets","sniper"]),
    step("B8", "=JL.REVERSE(A8:A17)"; array=true, after=3),
    step(:column, "E8", 1:10),
    step("F8", "=SHUFFLE(E8:E17)"; array=true, after=2),
    [step(:keys, "Ctrl+Shift+F9"; after=1) for _ in 1:5]..., step(:wait, 2)]),

"handles" => Demo((1466, 900), 0, Dict("A"=>"2.2cm","B"=>"4.4cm"), Dict("n"=>"B3", "σ"=>"B4", "sample"=>"B7"),
    ["B6"=>"B7", "B8"=>"B9", "B10"=>"B11", "B12"=>"B13", "F4"=>"F5"], [
    step("A1", "Object handles: 100 million random numbers, kept in Julia"; after=1),
    step("A3", "n"), step("A4", "σ"),
    step("B3", "100000000"), step("B4", "1"),
    step("A7", "sample"), step("B7", "=JL.SAMPLE(n; σ)"; after=3),
    step("A9", "length"), step("B9", "=JLCALL(\"length\"; sample)"; after=1),
    step("A11", "mean"), step("B11", "=JLCALL(\"mean\"; sample)"; after=1),
    step("A13", "std"), step("B13", "=JLCALL(\"std\"; sample)"; after=1),
    step("E3", "edges"), step("F3", "counts"),
    step(:column, "E5", -4:0.5:4),
    step("F5", "=JL.HISTOGRAM(sample; E5:E21)"; array=true, after=4),
    step("B4", "2"; after=6)]),

"roundtripping" => Demo((1466, 986), 0, Dict(), Dict(),
    ["C3"=>"C4", "H3"=>"H4", "F11"=>"F12", "F14"=>"F15", "F17"=>"F18", "F22"=>"F23"], [
    step("A1", "Round Tripping of vectors and matrices"; after=1),
    step("A3", "Column Vector"), step(:column, "A4", 1:5),
    step("C4", "=JLCALL(\"identity\"; A4:A8)"; array=true, after=1.5),
    step("H4", "=JLCALL(\"typeof\"; A4:A8)"; after=1.5),
    step("A11", "Row Vector"), step(:row, "A12", [1, "TRUE", "Foo", 4]),
    step("F12", "=JLCALL(\"identity\"; A12:D12)"; array=true, after=1.5),
    step("F15", "=JLCALL(\"typeof\"; A12:D12)"; after=1.5),
    step("A17", "Matrix"), step(:row, "A18", [1, 4, 7]), step(:row, "A19", [2, 5, 8]), step(:row, "A20", [3, 6, 9]),
    step("F18", "=JLCALL(\"identity\"; A18:C20)"; array=true, after=1.5),
    step("F23", "=JLCALL(\"typeof\"; A18:C20)"; after=4)]),

"tables" => Demo((1466, 1040), 0, Dict("E"=>"4.4cm"), Dict(),
    ["A3"=>"A4", "E3"=>"E4", "E10"=>"E11", "E13"=>"E14", "E17"=>"E18"], [
    step("A1", "Tables from Julia: shown in full, or kept in Julia as a handle"; after=1),
    step("A4", "=JLEVAL(\"df\")"; array=true, after=2.5),
    step("E4", "=JLEVAL(\"combine(groupby(df, :city), :units => sum)\")"; array=true, after=3),
    step("E11", "=JL.SALES()"; after=2),
    step("E14", "=JLCALL(\"nrow\"; E11)"; after=2),
    step("E18", "=JLCALL(\"d -> sort(d, :units)\"; E11)"; array=true, after=4)]),

"matrixarithmetic" => Demo((1206, 936), 0, Dict("A"=>"3cm"), Dict(),
    ["C6"=>"C7", "C13"=>"C14"], [
    step("A1", "Matrix arithmetic"; after=1),
    step("A4", "Column Vector"), step(:column, "A5", 1:5),
    step("C3", "Row Vector"), step(:row, "C4", 8:-1:4),
    step("C7", "=JLCALL(\"*\"; A5:A9; C4:G4)"; array=true, after=2),
    step("C14", "=MMULT(A5:A9; C4:G4)"; array=true, after=4)]),

"functionbroadcasting" => Demo((1206, 936), 0, Dict(), Dict(),
    ["A3"=>"A4", "B8"=>"B9"], [
    step("A1", "Julia's dot syntax for function broadcasting"; after=1),
    step("A5", "f(x,y)=100x + 2y"; after=0.5),
    step("A4", "=JLEVAL(A5)"; after=2),
    step(:column, "A9", 1:4), step(:row, "B7", 2:4),
    step("B9", "=JLCALL(\"f\"; A9:A12; B7:D7)"; array=true, after=1),
    step("E10", "That didn't work, without the dot after the f - will try again soon"; between=0.02, after=4),
    step("B9", "=JLCALL(\"f.\"; A9:A12; B7:D7)"; array=true, after=1),
    step(:keys, "Ctrl+Home"), step(:wait, 4)]),
)
