# What the benchmark formulas call, included by the Julia that calc.jl and excel.ps1 use.
# CallFromExcel's Julia includes it too, so nothing here may need CallFromCalc.
using DataFrames, Random

bench_numbers(n) = rand(Xoshiro(1), n)
bench_text(n) = ["item " * string(i, base=36, pad=6) for i in 1:n]
# As in CallFromExcel's tests: text, a Boolean and a number in turn.
bench_mixed(n) = Any[i % 3 == 1 ? "item $i" : i % 3 == 2 ? iseven(i) : i * pi for i in 1:n]

struct BenchModel
    data::Vector{Float64}
end
bench_model(k) = BenchModel(fill(float(k), 1000))
bench_slow(k) = (sleep(1); k)
