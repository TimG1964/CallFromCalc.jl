# Times the formulas in cases.tsv in a real, headless LibreOffice. From the repository root:
#
#   julia --project=bench bench/calc.jl <LibreOffice profile folder for tests> [group...]
#
# Installs CallFromCalc into that profile (never use your own), so that Calc starts Julia in the
# bench environment. Groups are in cases.tsv; by default all but `big`. The "own" group calls no
# Julia: it shows what Calc itself needs to read and fill a range that size.
#
# Each time is a recalculation of the case's formulas, the only ones in the document. The first
# calculation isn't counted.

using CallFromCalc
using CallFromCalc: find_libreoffice, installme, uninstall, expose_to_calc
include("common.jl")
include("functions.jl")
include(joinpath(@__DIR__, "..", "test", "e2e_common.jl"))

profile = abspath(ARGS[1])
work = mktempdir()
ENV["CALLFROMCALC_COMMS_DIR"] = mkpath(joinpath(work, "comms"))
lines = [l for l in readlines(joinpath(@__DIR__, "cases.tsv")) if !startswith(l, '#')]
groups = length(ARGS) > 1 ? ARGS[2:end] : setdiff(unique(split(l, '\t')[2] for l in lines), ["big"])
filter!(l -> split(l, '\t')[2] in groups, lines)
ENV["CALLFROMCALC_BENCH_CASES"] = cases = joinpath(work, "cases.tsv")
write(cases, join(lines, "\n") * "\n")

startup = joinpath(work, "startup.jl")
write(startup, """
using CallFromCalc
include($(repr(joinpath(@__DIR__, "functions.jl"))))
expose_to_calc(bench_model; handle=true)
expose_to_calc(bench_slow; async=true)
""")
expose_to_calc(bench_model; handle=true)
expose_to_calc(bench_slow; async=true)
installme(; profile, startup)
result = redirect_stdout(() -> run_macro(find_libreoffice(), profile, joinpath(@__DIR__, "calc.bas")), devnull)
uninstall(; profile)

machine(CallFromCalc)
println("(Julia for Calc has --threads=auto,1)\n")
haskey(result, "basic error") && error("the macro failed: $(result["basic error"])")
println("| Test | Median ms | Fastest ms |")
println("|:--|--:|--:|")
for l in lines
    name = split(l, '\t')[1]
    v = get(result, name, "FAILED (no result)")
    occursin("FAILED", v) && (println("| $name | $v | |"); continue)
    ts = parse.(Float64, split(v))
    @printf("| %s | %.0f | %.0f |\n", name, median_(ts), minimum(ts))
end
println("| 4 async calls of 1 s each, at once | $(get(result, "4 async calls of 1 s", "?")) | |")
