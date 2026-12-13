# Phase 2 results: marshalling

Date: 13 Dec 2026. Platform: Windows 11 x64, LibreOffice 26.8.3.1, Julia 1.13.4, HTTP.jl 2.17.1.
Tags as in the plan: **[F]** measured or observed here, **[C]** conclusion, **[S]** speculation.

## Verdict

Marshalling is complete and correct for numbers, text, empty values, Calc errors, 2-D arrays, Booleans (output only) and dates. Everything passes end to end in LibreOffice and in 8,058 unit tests [F].

The add-in's own cost is now small. The throughput targets taken from CallFromExcel are not met end to end, because Calc's own handling of large array formulas costs more than the whole target [F]:

| Plan criterion | Measured end to end (`calculateAll`, best of 3) | Add-in's share (encode + Julia + transport + decode) | Calc doing the same size of work itself |
|---|---|---|---|
| 1000×1000 numeric round trip < 100 ms | 867 ms | 15–35 ms | 758 ms (`{=range*1}` over 1000×1000) |
| `identity` on 100k doubles ≤ 43 ms | 101 ms | about 5–8 ms | 74 ms (`{=range*1}`) |
| `sort` on 1M doubles ≤ 0.42 s | 1.05 s | about 75–110 ms | 0.72 s (`{=range*1}`); Calc's own `SORT()`: 47 s |
| Fuzzed codec tests pass | 8,058 pass, including 4,000 randomised round trips | | |
| A documented conversion table | Below | | |

Conclusion [C]:
- The Phase 2 criteria were copied from CallFromExcel's Excel figures. They are not achievable in Calc, because Calc spends about 0.75 µs per cell on a plain array formula.
- What the add-in controls is well inside the budget. For 1000×1000 it is about 2–4% of the total.
- The only further gain available would come from avoiding array formulas altogether, e.g. by spilling or by writing results into cells. That is out of scope here; it is noted for Phase 4.
- Sorting 1M numbers through Julia (1.05 s) is about 45 times faster than Calc's own `SORT()` (47 s).

## What changed

- **Wire format: binary** (`CallFromODS.jl/src/codec.jl`, whose header specifies it). Phase 1 used a subset of CallFromExcel's text encoding: hex doubles and UTF-16-counted lengths, which suit a C# client. CallFromODS's only client is its own C add-in, so the format now uses:
  - one-byte tags with UInt32 lengths;
  - raw little-endian Float64;
  - raw Float64 blocks for all-number arrays (`V` vector, `M` matrix);
  - general arrays (`v`/`m`) of scalar elements.

  The tag letters and value semantics still follow CallFromExcel. `/eval` still sends the expression as plain text.
- **`=JLCALL(function; arg1; arg2; …)`** calls a Julia function with arguments, through `POST /call`. As in CallFromExcel:
  - the name is parsed and evaluated, so `"x -> 2x"` and `"string∘typeof"` work;
  - a trailing `.` broadcasts (`"sqrt."`);
  - the last arguments are kept in `CallFromODS.args_from_calc` for debugging in the REPL.
- **Hidden `XPropertySet` argument** on both functions. The add-in calls `getPropertyValue("NullDate")` on it through binary UNO, using the method's type description found at load time, and sends the result as the `X-CallFromODS-NullDate` header. Dates returned from Julia are counted from that day.
- **Calc error values:** Julia returns `ERR_NA`, `ERR_NUM`, `ERR_VALUE` or `ERR_DIV0`, and the add-in passes them to Calc as error NaNs (explained below). They work in single cells and inside arrays.
- **Number-only array results** are returned as `sequence<sequence<double>>`, with no UNO `any` per cell. Decoding time fell from 25 ms to 2–3 ms for 1000×1000, and from 85 ms to 47 ms for a 1M-row column [F]. Mixed arrays use `sequence<sequence<any>>`. For comparison only, the environment variable `CALLFROMODS_ANY_ARRAYS` forces the `any` path.
- `CALLFROMODS_TIMING=1` logs each call's time spent encoding, in Julia plus transport, and decoding to `CALLFROMODS_LOG`.
- HTTP.jl 2 passes the request body as an `HTTP.BytesBody`, not a `Vector{UInt8}`. `_body_bytes` handles both versions [F].

## Conversion table [F, all observed in LibreOffice unless marked]

**Calc to Julia (arguments of `JLCALL`)**

| In Calc | Julia receives |
|---|---|
| Number, date or time (dates are numbers in Calc) | `Float64` |
| TRUE / FALSE | `1.0` / `0.0` (Calc has no Boolean values) |
| Text | `String` |
| Empty cell, as a single-cell reference | `0.0` (Calc's own conversion; Phase 0) |
| Omitted argument (`JLCALL("f";)`) | `nothing` |
| Cell with an error | Not called: Calc shows the error (Phase 0) |
| Single cell `A1` | Scalar |
| Column range `A1:A5`, or inline column `{1\|2\|3}` | `Vector` |
| Row range `A1:C1`, or inline row `{1;2;3}` | 1×n `Matrix` (a row is not a vector) |
| Block `A1:B5` | `Matrix` |
| Range element types | Narrowed: all numbers give `Float64`, all text `String`, otherwise `Any` |
| Empty cell inside a range | `""`, an empty `String`. Calc passes empty cells inside ranges as empty strings, so they cannot be told apart from `=""` text. A numeric column with gaps therefore arrives as `Vector{Any}`. |

**Julia to Calc (results)**

| Julia | Calc shows |
|---|---|
| `Real` (Int, Float64, Rational, …) | Number |
| `Bool` | 1 / 0 |
| `AbstractString`, `Char`, `Symbol` | Text |
| `nothing`, `missing` | Empty text |
| `NaN` | #N/A |
| `±Inf` | #NUM! |
| `ERR_NA`, `ERR_NUM`, `ERR_VALUE`, `ERR_DIV0` | #N/A, #NUM!, #VALUE!, #DIV/0! |
| `Date`, `DateTime` | Day number from the document's null date. The cell needs a date format, which an add-in cannot set. |
| `AbstractVector`, `Tuple` | A column (use an array formula over the target range) |
| `AbstractMatrix` | Rows × columns |
| Unused cells of a larger array formula range | #N/A (Calc's behaviour) |
| Array result in a normal, non-array cell | The top-left element |
| Arrays inside arrays; arrays of 3 or more dimensions; any other type | Their REPL text (`show`) |
| A thrown Julia error | `#JULIA: <first two lines of the message> Julia REPL has more details and stacktrace` |

**Error values** [F]:
- Calc stores error results as NaN doubles with the error number in the low 32 bits of the mantissa: 32767 #N/A, 503 #NUM!, 519 #VALUE!, 532 #DIV/0!.
- A double built this way and returned by the add-in becomes that error, inside arrays as well.
- A `void` element inside an array becomes an *empty* cell (shows 0), not #N/A, unlike a `void` scalar result.

## Throughput detail

From `experiments/006-phase2-marshalling/results-run5.txt` and `CALLFROMODS_TIMING`, add-in internals per call:

| Call | Encode args | Julia + transport | Decode result |
|---|---|---|---|
| `JLCALL("sum"; 1000×1000)` | 3 ms (8 MB) | 6–12 ms | ≈0 |
| `JLCALL("identity"; 1000×1000)` | 3 ms | 9–28 ms | 2–3 ms |
| `JLCALL("identity"; 100k column)` | 0.3 ms | 1.4–6 ms | 3–4.5 ms |
| `JLCALL("sort"; 1M column)` | 8 ms | 21–52 ms (first call 0.5 s: compilation) | 47–50 ms |

Calc's own share also shows on input: `JLCALL("length"; 1M column)` takes 186–230 ms end to end, of which the add-in accounts for about 15–30 ms. The rest is Calc turning the range into 1M one-element rows.

Idea for Phase 3 [S]: generated named functions can declare typed parameters such as `sequence<sequence<double>>` for Julia methods that take `Matrix{Float64}`. Calc might then skip building a UNO `any` per input cell. Measure this before relying on it.

## Files

- `CallFromODS.jl/src/codec.jl`: new; replaces `encode.jl`.
- `src/server.jl`: adds `/call`, the null date, binary responses and `_body_bytes`.
- `src/extension.jl`: adds `jlCall` and the hidden `XPropertySet`.
- `native/callfromods.c`: argument encoder (`put_*`), result decoder (`rd_*`), `null_date`, `jl_call`, error NaNs, `[][]double` results, `CALLFROMODS_TIMING`.
- `test/runtests.jl`: a Julia model of the add-in's argument encoder, randomised range round trips (2,000 trials) and result round trips (2,000 trials), dates and null dates, and `/call` over HTTP.
- `experiments/006-phase2-marshalling/driver_marshal.py`: a test-only LibreOffice harness (sections 1–5).

## Open, or moved to later phases

- **Linux and macOS builds:** still not compiled (unchanged from Phase 1).
- **Array formulas are needed for multi-cell results.** Dynamic spill was not observed when formulas are set through the API (Phase 0). It has not been checked when the user types the formula in the UI.
- **Keyword arguments** (CallFromExcel's `JuliaCallNamedArgs`): not done. Phase 3, with the registration framework.
- **Contact with PGS62:** made on 13 Dec 2026 (Discourse thread, post #8). No reply yet.
