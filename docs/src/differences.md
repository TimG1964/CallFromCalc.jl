# Differences from CallFromExcel

CallFromCalc follows [CallFromExcel.jl](https://github.com/PGS62/CallFromExcel.jl), so that what you know of one works in the other. This page lists where they differ, and why.

## In Julia

These have the same names and do the same: `installme`, `stop_server`, `server_status`, `display_results`, `last_question`, `last_answer`, `answer_again`, `handle_label`, `handle_count`, `handle_list`. In others only the application's name differs:

|CallFromExcel|CallFromCalc|
|:------------|:-----------|
|`@excel`|[`@calc`](@ref)|
|`expose_to_excel`|[`expose_to_calc`](@ref)|
|`serve_xl()`|[`serve()`](@ref serve)|
|`args_from_xl`|[`args_from_calc`](@ref)|
|`ExcelError`|[`CalcError`](@ref)|

CallFromCalc adds:

|Function|Why|
|:-------|:--|
|[`register_functions`](@ref)|Calc learns the names of add-in functions only when it starts, from files in the extension. Excel can be told at any time.|
|[`sweep_handles`](@ref), [`handle_sweep_threshold`](@ref)|Calc doesn't say when a cell stops using a handle, so unused ones are found by recalculating.|
|[`CallFromCalc.status`](@ref), [`CallFromCalc.uninstall`](@ref)|The extension is installed by LibreOffice's own tool, not as a Windows app.|

## On the worksheet

|CallFromExcel|CallFromCalc|Why|
|:------------|:-----------|:--|
|`JuliaEval`, `JuliaCall`|`JLEVAL`, `JLCALL`|Shorter to type|
|`jl.f(x)`|`JL.F(x)`, or [`JL("f"; x)`](@ref jl) before it is registered|Calc shows function names in upper case|
|`JuliaLaunch`, `JuliaInclude`, `JuliaSetVar`|No equivalent: Calc starts Julia at the first call, with your [startup file](@ref startup-file)|`JLEVAL` and `JLCALL` can include files and set variables|
|`JuliaCallHandle`|`handle=true` on a function you expose|A sweep needs to know which calls make handles|
|`volatile=true`|Not available|Calc's add-in functions can't be volatile|
|Not available|[`async=true`](own_functions.md#Asynchronous-functions)|Calc lets an add-in fill in a cell later|
|An error is text starting with `#`|An error is text starting with `#JULIA:`; [`JLERROR()`](functions.md) gives it in full|Not mistaken for one of Calc's own errors|

There are no functions for macros: Calc's Basic can evaluate a worksheet formula instead.

## Values

- **Arguments are converted** to the types your function declares, such as a whole number to an `Int`. CallFromExcel passes them as they arrive.
- **Tables and dictionaries** fill a range. In both packages a `DataFrame` does; in CallFromCalc so do any other Tables.jl table, a `Dict` and a `NamedTuple`.
- **Complex numbers** return as `1+1i`, not `1+i`. Calc reads both, and Julia's `parse` reads only the first.
- **Dates, times and Booleans** show as such from LibreOffice 27.2, and as numbers before that: see [Formats of results](@ref result-formats).
- **`TRUE` and `FALSE`** arrive as 1 and 0, as Calc has no Boolean values, and an empty cell inside a range as empty text.

See [Marshalling](marshalling.md) for the full rules.
