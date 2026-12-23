# Your own worksheet functions

Instead of `=JLCALL("birthday"; A1)`, a Julia function can be a worksheet function of its own, `=JL.BIRTHDAY(A1)`. Mark it with `@calc`:

```julia
"""
    birthday(people, days=365)

The probability that, in a group of people, at least two share a birthday.

# Arguments
- `people`: the number of people in the group.
- `days`: the number of days in the year.
"""
@calc broadcast=true function birthday(people::Int, days::Int=365)
    1 - prod((days - k) / days for k in 0:people-1)
end
```

Put the code in a file, with `using CallFromCalc` at the top. Then close LibreOffice, and in Julia include the file and register its functions:

```julia
include("C:/MyCode/myfunctions.jl")
register_functions(startup="C:/MyCode/myfunctions.jl")
```

Launch LibreOffice, and `=JL.BIRTHDAY(23)` works in any cell of any document, returning 0.507: in a group of just 23 people, it's more likely than not that two share a birthday. `broadcast=true` makes it work on ranges too: with the numbers 1 to 60 in A1:A60, `=JL.BIRTHDAY(A1:A60)`, entered as an [array formula](@ref array-formulas), returns a column of 60 probabilities, ready to chart.

The docstring does double duty: as well as documenting the function in Julia, it gives Calc its help. The Function Wizard (Ctrl+F2) shows the function's description (the docstring's text after the signature) and a description of each argument (from the `# Arguments` list), and as you type the formula, a tooltip shows first the function's description, then, after the opening bracket, its arguments.

![Typing =JL.BIRTHDAY( in a cell, with Calc's tooltip naming the function's arguments and describing the first](assets/images/birthday.png)

Functions you didn't write, from Julia itself or a package, can be worksheet functions too: see [Exposing existing functions](#Exposing-existing-functions).

`@calc` and `expose_to_calc` take these options, except the last two, which only `expose_to_calc` takes:

|Option|Description|
|:-----|:----------|
|`name`|The Calc name. Default `"JL."` followed by the Julia name. The prefix keeps your functions apart from Calc's own and from cell references: `abc123` is a cell, `JL.abc123` isn't. A name without it, such as `name="BIRTHDAY"`, is allowed. Calc shows names in upper case. A name Calc can't use is refused with an error saying why: one with characters Calc doesn't allow (`push!`), one Calc would read as a cell reference, one of CallFromCalc's own functions (`JLEVAL`), or one differing only in case from a name already in use, since Calc ignores case.|
|`description`, `argdescriptions`|Descriptions of the function and of each argument, for the Function Wizard. By default they come from the docstring: the text after the signature, up to the first heading such as `# Arguments` or `# Examples`, and the `# Arguments` list. Code blocks, admonitions such as `!!! note`, footnotes, and Markdown marks such as backticks are left out; simple LaTeX maths such as `x^p \pmod m` becomes plain text, `x^p (mod m)`.|
|`broadcast`|Which arguments, given a range, are broadcast over - see below. Default `false`, none.|
|`handle`|`true` to return a [handle](handles.md) to the result, which stays in Julia, rather than the result itself - see below. Default `false`.|
|`async`|`true` to compute the result in the background, so that Calc stays usable - see below. Default `false`.|
|`method`|`expose_to_calc` only. For a function with several methods, the one whose arguments and help Calc shows; `@calc` uses the method it's attached to. Best given as the method that values from Calc reach, as in `method=which(quantile, (Vector{Float64}, Float64))` - see [Which method](#Which-method). Default: a guess, reported in the REPL.|
|`nargs`|`expose_to_calc` only. A shorter way to choose a method: the one with this many arguments, as in `nargs=1`. Can't be combined with `method`.|

See also [`@calc`](@ref) and [`expose_to_calc`](@ref) in the [Julia API](api.md).

## Registering functions

Calc reads the names of add-in functions once per session, from files in the extension, and has no way to add a name while it is running. So a new function needs `register_functions` and a restart of LibreOffice before `=JL.BIRTHDAY(23)` works. Until then, the formula shows `#NAME?`.

**Without registering.** Any exposed function can be called at once through [`JL`](@ref jl), as `=JL("birthday"; 23)` or `=JL("JL.birthday"; 23)`. This also works for functions exposed from a worksheet, such as with `=JLEVAL("@calc double(x) = 2x")`. But the Function Wizard can't show the function's help, and `async` has no effect.

**When to register again.**

|You change|What to do|
|:---------|:---------|
|A function's code|Include the file again in the Julia session that serves Calc, for example with `=JLCALL("include"; "C:/MyCode/myfunctions.jl")`. The worksheet function calls whatever the Julia function now does. Press Ctrl+Shift+F9 to recalculate the cells that use it.|
|A function's name, arguments, docstring or `async`, or you add a function|Close LibreOffice, include the file in a new Julia session, run `register_functions()`, and start LibreOffice again.|

`register_functions` registers the functions exposed in the session you run it from, replacing those registered before. It keeps the `startup`, `launch` and `adhoc` settings last installed, except any that you give. The `startup` file is what Julia runs when Calc starts it, so it must expose the same functions. A function that is registered but not exposed in the running Julia gives an error saying so.

## Exposing existing functions

`@calc` is for functions you write. Any other Julia function - from Julia itself, a standard library or a package - can be made a worksheet function, without changing or wrapping it, with `expose_to_calc`. Its help comes from its docstring, as with `@calc`. This can be done from a worksheet:

```
=JLEVAL("using LinearAlgebra; expose_to_calc(pinv; nargs=1)")
```

and then `=JL("JL.pinv"; A1:B2)` returns the pseudo-inverse of a matrix, even of a singular one, which `MINVERSE` can't invert. To have functions available whenever Julia starts, put the calls, with the `using` lines they need, in your startup file, and register them to call them by name, as in `=JL.PINV(A1:B2)`.

In the demo below, three functions from Julia and its standard library are worksheet functions. Before recording, these lines were put in the startup file, and the functions registered:

```julia
using CallFromCalc, Random
expose_to_calc(bitstring; broadcast=true)
expose_to_calc(reverse; broadcast=true, method=which(reverse, (String,)))
expose_to_calc(shuffle; name="SHUFFLE")
```

- **`bitstring`** shows the 64 bits Calc stores for a number. `broadcast=true` makes it take a range, giving one result per cell. A4 holds `=0.1+0.2` and A5 holds `0.3`. Both display as 0.3, but their last bits differ: the sum is the floating-point number just above 0.3.
- **`reverse`** has many methods, for arrays as well as strings. `method=which(reverse, (String,))` picks the one for a string, so Calc's help shows that method's argument and docstring, and `broadcast=true` reverses each cell in turn.
- **`shuffle`**, from the Random standard library, is exposed with `name="SHUFFLE"`, so it needs no `JL.` prefix. Calc has no function of that name to clash with. Ctrl+Shift+F9, which recalculates everything, gives a new order each time.

 * The annotations in brown text ("Formula at...") are to make what's happening in the demo clearer. They won't appear when you try CallFromCalc for yourself.
 * Replay the GIF by refreshing your browser (F5).

![Three Julia functions used as worksheet functions: bitstring showing that 0.1+0.2 and 0.3 are stored differently, reverse applied to a column of words, and shuffle exposed as SHUFFLE, reshuffling at each full recalculation](assets/images/exposingexistingjuliafunctions.gif)

Some examples, each to be run in Julia, with `using LinearAlgebra` for `cond` and `eigvals`, and `using Statistics` for `quantile`. The formulas are for registered functions; for one that isn't, write for example `=JL("JL.cond"; A1:B2)`:

|Julia|In Calc|
|:----|:------|
|`expose_to_calc(bitstring)`|`=JL.BITSTRING(0.1)` shows the 64 bits Calc stores for 0.1, which isn't exactly 0.1.|
|`expose_to_calc(bitstring; broadcast=true)`|`=JL.BITSTRING(A1:A10)` does the same for each number in A1:A10.|
|`expose_to_calc(cond)`|`=JL.COND(A1:B2)` gives the condition number of a matrix and `=JL.COND(A1:B2; 1)` its condition number in the 1-norm, as `cond`'s second argument is optional.|
|`expose_to_calc(eigvals; nargs=1)`|`=JL.EIGVALS(A1:C3)` gives the eigenvalues of a matrix. `nargs=1` picks the method with one argument, rather than `eigvals(A, B)`, the generalized eigenvalues of two matrices.|
|`expose_to_calc(quantile; method=which(quantile, (Vector{Float64}, Float64)))`|`=JL.QUANTILE(A1:A100; 0.95)` gives the 95th percentile of the data. `method` picks the method that a column of numbers and a number reach, rather than `quantile(f, v, p)`.|
|`expose_to_calc(evalpoly; broadcast=true)`|`=JL.EVALPOLY(A1:A20; B1:D1)` evaluates the polynomial with coefficients B1:D1 at each value in A1:A20, giving a column of 20 results. The coefficients aren't broadcast, being declared `p::AbstractVector`. They are in a row because of [how Calc sizes results](@ref array-formulas).|
|`expose_to_calc(hypot; name="HYPOT")`|`=HYPOT(3; 4)` returns 5, under a name of your choosing.|
|`expose_to_calc(binomial; nargs=2)`|`=JL.BINOMIAL(5; 2)` returns 10. The 2 becomes an integer, as the method declares.|

## Points to note

### Argument types
Calc passes only numbers and text, so arguments are converted to the types the method declares, where that is exact: a whole number for an `Int`, 0 or 1 for a `Bool`, a date's number for a `Date`, text for a `Symbol`, a row or a column for a `Vector`. So declare the types your function needs, as `birthday(people::Int, days::Int=365)` does. An argument declared without a type gets a number as a `Float64`. See [Marshalling](marshalling.md#Arguments-with-declared-types).

### Optional arguments
Arguments with default values (`days=365`) are optional: leave them out at the end of a call, as in `=JL.BIRTHDAY(23)`, and Julia uses the defaults; give them to override the defaults, as in `=JL.BIRTHDAY(23; 366)`. Calc's help shows every argument as optional, but leaving out a required one (`=JL.BIRTHDAY()`) is an error. Keyword arguments aren't available as worksheet arguments; write a function that takes them as ordinary ones.

### Which method
Which method runs is up to Julia's dispatch, from the arguments the formula gives. But Calc shows one method's arguments and description, and both the conversion of arguments and `broadcast=true` go by one method's declared argument types. `@calc` follows the method it's attached to. For a function with several methods, `expose_to_calc` makes an informed guess - preferring methods that can take what a worksheet passes, then the most general - and says which it chose. `=JLEVAL("expose_to_calc(bitstring)")` shows, in its cell,

```
JL.bitstring follows bitstring(x::T) where T @ Base intfuncs.jl:1095, chosen from 2 methods
```

where "chosen from" marks a guess (it's left out when the function has one method, or when you choose it), and the same appears in the REPL. With broadcasting, the text ends with the arguments that broadcast, such as `; broadcasts x`, since with `broadcast=true` they depend on the method followed. The guess is usually right; the method shown, or the argument names in Calc's help, show when it isn't. To choose:

- `method=m` follows the method `m`. The surest way is to ask Julia's `which` for the method that the values from Calc will reach, giving the types they arrive as:

  |In Calc|Arrives in Julia as|
  |:------|:------------------|
  |a number, or `TRUE` or `FALSE`|`Float64`|
  |text|`String`|
  |a column|a `Vector`, such as `Vector{Float64}`|
  |a row or a block|a `Matrix`, such as `Matrix{Float64}`|
  |a range of mixed values|a `Vector{Any}` or `Matrix{Any}`|

  as in `expose_to_calc(quantile; method=which(quantile, (Vector{Float64}, Float64)))`, for `=JL.QUANTILE(A1:A100; 0.95)`. See [Marshalling](marshalling.md) for the details.
- `nargs=n` follows the method with `n` arguments, counting those with default values, and the best by the same guess if there are several, as in `expose_to_calc(eigvals; nargs=1)`.

`method` is the safer choice in a startup file: a package update that adds methods could change the guess, and with it the argument names, the help and what `broadcast=true` broadcasts.

With `expose_to_calc`, an argument is optional if a method without it takes the same first arguments, going by their names: those with default values, as with `@calc`, and those of other methods, as in `cond(x)` alongside `cond(x, p)`, so that `=JL.COND(A1:B2)` and `=JL.COND(A1:B2; 1)` both work.

### Broadcasting

In Julia, [broadcasting](https://docs.julialang.org/en/v1/manual/arrays/#Broadcasting) makes a function written for single values, `f(x, y)`, work element by element on arrays, written `f.(x, y)`. The `broadcast` option of `@calc` and `expose_to_calc` does this for ranges, in one call from Calc:
 * `broadcast=false` (the default): no argument is broadcast, and the function gets each range whole, as with `JLCALL` (see [Marshalling](marshalling.md)).
 * `broadcast=true`: every argument is broadcast, except those declared with an array type, such as `w::AbstractVector` or `m::Matrix{Float64}`, which are passed whole.
 * `broadcast=(:x, :y)`, or `broadcast=:x` for one: only the arguments named.
 * This is how many of Calc's own functions behave in an array formula: `=SQRT(A1:A10)` gives ten square roots, and `=A1:A3*B1:C1`, a column times a row, gives a 3 by 2 table. Arguments that expect a range, such as `SUM`'s, take it whole, as arguments declared as arrays do here.

Ranges broadcast together must have the same number of rows, or one of them a single row, and likewise for columns; otherwise the error names the two arguments. A broadcast function that returns an array for each element gives an error, as the result can't be shown in one range.

#### Example
`birthday` above is marked `broadcast=true`, so `=JL.BIRTHDAY(A1:A60)` returns a column of 60 probabilities, and with 365 and 366 in B1:C1, `=JL.BIRTHDAY(A1:A60; B1:C1)` - a column against a row - a 60 by 2 table. Without `broadcast=true`, `birthday` would receive A1:A60 as a vector, and fail.

### Returning a handle
For a function whose result belongs in Julia rather than on the sheet - a fitted model, a large matrix, a big DataFrame - use `handle=true`, and the worksheet function returns a [handle](handles.md) to it. The same arguments give the same object, built once. With broadcasting, the handle is to the whole broadcast result. Calc's description of the function ends "Returns a handle."

#### Example
With

```julia
@calc handle=true squarearray(n) = reshape(1:Int(n)^2, Int(n), Int(n))
```

`=JL.SQUAREARRAY(1000)` in A1 returns a handle such as `jl:ReshapedArray#1@k3x9`, and `=JLCALL("sum"; A1)` sums the million elements without them ever reaching the sheet. To see the result itself, pass the handle to `identity`: `=JLCALL("identity"; JL.SQUAREARRAY(3))` returns the 3 by 3 matrix.

### Asynchronous functions
Calc normally waits for each function to finish. With `async=true`, as in `@calc async=true fit(data) = ...`, the function runs in the background instead: the cell shows `#N/A` until the result arrives, and you can go on working. It can be combined with `handle=true`.
 * An asynchronous function can run at the same time as other calls, on another Julia thread, so it must lock any state it shares with them.
 * `async` takes effect after `register_functions` and a restart of LibreOffice.

### No volatile functions
Calc recalculates a cell when its inputs change, so a function that reads something Calc can't see - a Julia global, a file, a database, the clock, random numbers - can show an out-of-date result. Excel lets an add-in mark a function as volatile, to be recalculated every time, as `NOW` and `RAND` are. Calc doesn't, so `volatile=true` is refused. Press Ctrl+Shift+F9 to recalculate everything.
