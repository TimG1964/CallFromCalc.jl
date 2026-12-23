# How long Julia takes to encode and decode values: CallFromCalc's wire format against
# CallFromExcel's, on the same data. Needs no spreadsheet. From the repository root:
#
#   julia --project=bench --threads=auto,1 bench/codec.jl
#
# (--threads=auto,1 is how both packages start Julia.) This is only Julia's share of a call: the
# add-in's encoding and decoding, and the spreadsheet's own work, are not in it.

using CallFromCalc, CallFromExcel, DataFrames, Random
include("common.jl")
include("functions.jl")

calc(x) = CallFromCalc.encode_value(x)
calc_back(b) = CallFromCalc.decode_value(b)
excel(x) = CallFromExcel.encode_for_xl(x)
excel_back(b) = CallFromExcel.decode_from_xl(b)

const VALUES = [
    "100k numbers" => bench_numbers(100_000),
    "1M numbers" => bench_numbers(1_000_000),
    "1000 x 1000 numbers" => reshape(bench_numbers(1_000_000), 1000, 1000),
    "1:1000000" => 1:1_000_000,
    "100k strings" => bench_text(100_000),
    "100k mixed" => bench_mixed(100_000),
    "DataFrame 5000 x 200" => DataFrame(rand(Xoshiro(1), 5000, 200), :auto),
]

machine(CallFromCalc, CallFromExcel)
println("Median ms of 7 runs:\n")
println("| Value | Encode: Calc | Encode: Excel | Decode: Calc | Decode: Excel | MB: Calc | MB: Excel |")
println("|:--|--:|--:|--:|--:|--:|--:|")
for (name, x) in VALUES
    c, e = calc(x), excel(x)
    # Each must give back what it was given, or its time means nothing.
    size(calc_back(c)) == size(excel_back(e)) || error("$name: $(size(calc_back(c))) and $(size(excel_back(e)))")
    ts = (times_ms(() -> calc(x)), times_ms(() -> excel(x)), times_ms(() -> calc_back(c)), times_ms(() -> excel_back(e)))
    @printf("| %s | %.2f | %.2f | %.2f | %.2f | %.1f | %.1f |\n", name, median_.(ts)..., sizeof(c) / 1e6, sizeof(e) / 1e6)
end
