# Worksheet functions

These functions can be used in worksheet formulas. A call that fails returns a string describing the failure, starting with `#JULIA:`.

|Name|Description|
|:---|:----------|
|[JLCALL](@ref jlcall)|Call a named Julia function, passing in data from the worksheet.|
|[JLEVAL](@ref jleval)|Evaluate a Julia expression and return the result to the worksheet.|
|[JL](@ref jl)|Call one of [your own worksheet functions](own_functions.md), whether or not it has been registered.|
|[JLERROR](@ref jlerror)|Returns the last error in Julia in full, with its stack trace.|

Your own functions can be worksheet functions too, such as `=JL.BIRTHDAY(23)` - see [Your own worksheet functions](own_functions.md).

`JLEVAL` and `JLCALL` can run any Julia code. To allow only your own functions, see [Turning off ad hoc calls](@ref adhoc).

**Separators.** The formulas in this documentation separate arguments with `;`, which you can type whatever your settings. Calc may then show `,` instead, as it does by default in English: see Tools > Options > LibreOffice Calc > Formula.

## [Array formulas](@id array-formulas)
A formula whose result is a column, a row or a table must be entered as an array formula, with **Ctrl+Shift+Enter** rather than Enter. Select one cell, and Calc fills as many cells as the result needs; select a range, and it fills that range, with `#N/A` in any cells left over. To find the size, Calc calls the function an extra time when you enter the formula from one cell; for a slow function, select the range first. Calc shows the formula in braces, `{=JLEVAL("1:10")}`. Entered with Enter alone, the formula shows only the first value of the result.

LibreOffice 26.8 introduced formulas that spill by themselves, but only for some of Calc's own functions, such as `SORT` and `FILTER`. Functions from extensions still need Ctrl+Shift+Enter.

!!! note "Two or more ranges as arguments"
    In LibreOffice 26.8, Calc cuts an array formula's result to the size of its _last_ range argument, if the formula calls an extension's function with more than one range. Julia gets the arguments whole; only the result loses rows or columns, which show `#N/A`. A last range of a single row doesn't limit the rows, nor one of a single column the columns. If it affects you, put the range with the most rows last, for example `=JLCALL("(p, x) -> evalpoly.(x, Ref(p))"; B1:B3; A1:A20)`.

## [`JLCALL`](@id jlcall)
Call a named Julia function, passing in data from the worksheet.
```
JLCALL(function; [argument1]; [argument2]; ...)
```

|Argument|Description|
|:-------|:----------|
|`function`|The name of a Julia function visible from the Julia REPL, or an expression that gives a function, such as `"x -> 2x"`. A trailing `.` broadcasts.|
|`arguments...`|Zero or more arguments. Each may be a number, text, a cell or a range. Dates arrive as numbers, and `TRUE` and `FALSE` as 1 and 0, as Calc stores them. If an argument is an error value such as `#N/A`, Calc shows that error without calling Julia. See [Marshalling](marshalling.md) for every type.|

**Example.** With the coefficients of three linear equations in A1:C3 and their right-hand sides in D1:D3, `=JLCALL("\"; A1:C3; D1:D3)` solves them, returning the solution as a column. Julia's backslash operator solves the system directly, which is more accurate than Calc's `=MMULT(MINVERSE(A1:C3); D1:D3)`. A trailing `.` on the function name broadcasts: `=JLCALL("bitstring."; H1:H3)` shows the 64 bits Julia stores for each number, which shows why 0.1 can't be stored exactly.

**Named arguments.** Julia's documentation and error messages call these _keyword_ arguments. To give one, write a small function in the formula: `=JLCALL("x -> sort(x; rev=true)"; A1:A10)` calls `sort(A1:A10; rev=true)`.

**Whole numbers.** Every number from a worksheet arrives in `JLCALL`'s function as a `Float64`. For a Julia function that needs an integer, convert it: `=JLCALL("(x, d) -> round(x; digits=Int(d))"; A1; B1)`. See [Numbers from a worksheet arrive as `Float64`](@ref numbers-from-a-worksheet-arrive-as-float64).

## [`JLEVAL`](@id jleval)
Evaluate a Julia expression and return the result to the worksheet.
```
JLEVAL(expression)
```

|Argument|Description|
|:-------|:----------|
|`expression`|Any valid Julia code, as text. It may have several lines: with one statement in each of A1 to A3, use `=JLEVAL(TEXTJOIN(CHAR(10); TRUE(); A1:A3))`. Calc's AutoCorrect can change code typed into a cell, such as `a=6` to `A=6` or straight quotes to curly ones; you can switch this off in Tools > AutoCorrect Options.|

**Example.** `=JLEVAL("string(factorial(big(30)))")` returns 30! exactly, `265252859812191058636308480000000`, using Julia's arbitrary-precision integers. Calc's `=FACT(30)` shows only 15 significant digits.

## [`JL`](@id jl)
Call one of [your own worksheet functions](own_functions.md), exposed with `@calc` or `expose_to_calc`. It works as soon as Julia has run the code that exposes the function, without registering it.
```
JL(name; [argument1]; [argument2]; ...)
```

|Argument|Description|
|:-------|:----------|
|`name`|The function's Calc name as text, such as `"JL.birthday"`. The `JL.` can be left out: `"birthday"` means the same, unless you have exposed a function with exactly that name. Upper and lower case are the same.|
|`arguments...`|The function's arguments.|

**Example.** After `=JLEVAL("@calc binom(n::Int, k::Int) = binomial(n, k)")`, `=JL("binom"; 5; 2)` returns 10. Unlike `JLCALL`, `JL` converts 5 and 2 to the integers the function declares, and follows the function's options, such as `broadcast`.

## [`JLERROR`](@id jlerror)
Returns the last error in Julia in full, with its stack trace. A cell that failed shows only a short message. Calc recalculates `JLERROR` only when asked, with Ctrl+Shift+F9, or when the cell is entered again.
```
JLERROR()
```

## [Other tasks](@id other-tasks)
If you know CallFromExcel, this is how to do what its other worksheet functions do:

|CallFromExcel|In Calc|
|:------------|:------|
|`JuliaLaunch`|Not needed: Julia starts at the first call. To use your own session, see [Attaching to a running Julia session](attaching.md).|
|`JuliaInclude`|`=JLCALL("include"; "C:/MyCode/collatz.jl")`, or put the code in the [startup file](@ref startup-file). If the file contains `collatz(n) = n == 1 ? 0 : 1 + collatz(iseven(n) ? n / 2 : 3n + 1)`, then `=JLCALL("collatz"; 27)` returns 111: starting from 27, the Collatz sequence takes 111 steps to reach 1.|
|`JuliaSetVar`|`=JLCALL("x -> (global prices = x; nothing)"; B1:B5)` makes the prices in B1:B5 a Julia variable, and then `=JLEVAL("diff(log.(prices))")` returns their log returns as a column. Calc doesn't know that the second formula depends on the first.|
|`JuliaCallNamedArgs`|Write a small function in the formula, as under [`JLCALL`](@ref jlcall).|
|`JuliaCallHandle`|Expose the function with `handle=true` - see [Object handles](handles.md).|
|`JuliaHandleInfo`|`=JLEVAL("handle_count()")` and `=JLEVAL("handle_list()")`.|
