# Benchmarks

Timings of CallFromCalc, and of CallFromExcel on the same PC with the same data. The results are in [Performance](../docs/src/performance.md). Not part of the package's tests. They need Julia 1.11 or later.

From the repository root, once: `julia --project=bench -e "using Pkg; Pkg.instantiate()"`. Then:

| Script | Times | Needs |
|---|---|---|
| `julia --project=bench --threads=auto,1 bench/codec.jl` | Julia's encoding and decoding of values, in both packages' formats | |
| `julia --project=bench --threads=auto,1 bench/transport.jl` | Round trips to the server, with 1 and 5 connections. Checks every reply. | |
| `julia --project=bench bench/calc.jl <profile folder>` | The formulas in `cases.tsv`, in a headless LibreOffice | LibreOffice, and a profile folder for tests, not your own |
| `powershell -ExecutionPolicy Bypass -File bench\excel.ps1` | The same formulas in a hidden Excel | 64-bit Excel, CallFromExcel installed, and DataFrames in the default environment |

- Close other programs first, and compare only results from the same PC.
- `calc.jl` and `excel.ps1` take groups of cases to run, such as `latency` or `both`. The group `big`, a DataFrame of 5 million numbers, runs only if you ask for it.
- The group `own` calls no Julia. It shows what the spreadsheet itself needs for a range that size.
- To see where a call's time goes in Calc, set `CALLFROMCALC_TIMING=1` and `CALLFROMCALC_LOG` to a file before running `calc.jl`.

The cases follow those in CallFromExcel's `CHANGELOG.md` and `CallFromExcel-Compare.xlsm`, by Philip Swannell.
