# Marshalling

Two questions arise when passing data between Calc and Julia. First, what Julia type should data from a worksheet arrive as? Mostly that's easy to decide, but should a single-column or single-row range have one dimension or two in Julia? Second, in the other direction, how should a Julia vector come back to Calc? CallFromCalc answers both as CallFromExcel does.

The design has three objectives:
 1) Round-tripping: `=JLCALL("identity"; x)` should return an identical copy of `x`, whatever its shape.
 2) Natural matrix arithmetic: `=JLCALL("*"; Range1; Range2)` should give the same result as `=MMULT(Range1; Range2)`, since `*` in Julia is matrix multiplication.
 3) Julia's dot syntax for broadcasting should work from `JLCALL`.

This scheme achieves them:
 * Scalars marshal back and forth as scalars.
 * Ranges with more than one row and more than one column marshal back and forth as two-dimensional arrays.
 * A single-column range arrives in Julia as a vector, and a Julia vector returns to the worksheet as a single column.
 * A single-row range arrives in Julia as a two-dimensional array with one row.

There are two exceptions to round-tripping, as Calc passes less to an add-in than it shows: `TRUE` and `FALSE` arrive in Julia as numbers, so they come back as 1 and 0 (see the demo), and an empty cell inside a range comes back as empty text.

!!! details "Round-tripping of vectors and matrices"
    ![Round-tripping vectors and matrices between a Calc worksheet and Julia](assets/images/roundtripping.gif)

!!! details "Matrix arithmetic"
    ![Matrix arithmetic in Julia on Calc ranges, compared with MMULT](assets/images/matrixarithmetic.gif)

!!! details "Function broadcasting"
    ![Broadcasting a Julia function over Calc ranges with JLCALL](assets/images/functionbroadcasting.gif)

## Types

From Calc to Julia:

|Calc|Julia|
|:---|:----|
|A number|`Float64` - see [below](@ref numbers-from-a-worksheet-arrive-as-float64)|
|Text|`String`|
|`TRUE`, `FALSE`|`1.0`, `0.0`: Calc stores them as numbers|
|A date or time|`Float64`, its number - see [Dates](@ref dates)|
|An empty cell on its own|`0.0`|
|An empty cell inside a range|`""`, an empty `String`|
|An argument left out, as in `=JLCALL("f"; )`|`nothing`|
|An error value, such as `#N/A`|Julia isn't called: the cell shows the error|
|A range|An array, shaped as described above. If its elements all have the same type, the array has that element type (a range of numbers is a `Vector{Float64}` or `Matrix{Float64}`); otherwise `Any`.|
|A [handle](handles.md)|The object it stands for|

From Julia to Calc:

|Julia|Calc|
|:----|:---|
|Any real number: `Float64`, `Int64`, `BigInt`, `Rational` and so on|Number, exact up to 2^53|
|`NaN`, `Inf`|`#N/A`, `#NUM!`|
|`Bool`|`TRUE` or `FALSE` (1 or 0 [before LibreOffice 27.2](@ref result-formats))|
|`String`, `Char`, `Symbol`|Text|
|`missing`, `nothing`|Empty text|
|`Date`, `DateTime`, `Time`|A date or time (its number [before LibreOffice 27.2](@ref result-formats))|
|`Day`, `Week`, such as the difference between two dates|The number of days|
|`Hour`, `Minute` and shorter periods, such as the difference between two `DateTime`s|A duration, such as `36:00:00` for `Hour(36)` (a number of days [before LibreOffice 27.2](@ref result-formats))|
|`Month`, `Year`|Text, as they have no fixed length|
|A [complex number](@ref complex-numbers)|Text that Calc's complex-number functions read, such as `1-2i`, or a number if the imaginary part is 0|
|An `@enum` value, `UUID`, `VersionNumber` or IP address|Text, as `string` gives it|
|[`CalcError`](@ref): `ERR_NA`, `ERR_NUM`, `ERR_VALUE`, `ERR_DIV0`|`#N/A`, `#NUM!`, `#VALUE!`, `#DIV/0!`|
|A vector, `Tuple` or range such as `1:10`|A column|
|A matrix|A range of the same shape|
|A [table](@ref tables): a `DataFrame`, a vector of `NamedTuple`s and so on|A range: the column names, with the values below|
|A `Dict`, or a `NamedTuple` that isn't a table|Two columns: keys and values|
|A vector of `Pair`s, or of `Tuple`s of equal length|A range with a row for each|
|A `Set`, `keys(d)`, `values(d)`, `zip`, `enumerate`, `skipmissing` or a generator|The same as `collect` gives|
|An empty array|Empty text|
|Anything else - a `struct`, function, type, or an array of three or more dimensions|Text, as the Julia REPL shows it|
|An array, `Dict` or other container inside an array or table|Text, on one line, such as `[1, 2]`|

A column, row or table needs an [array formula](@ref array-formulas). To keep an object that has no good form on a worksheet in Julia, return a [handle](handles.md) to it. To show any value as Julia's text in one cell, return `string(x)`, or `repr("text/plain", x)` for what the REPL shows.

## [Numbers from a worksheet arrive as `Float64`](@id numbers-from-a-worksheet-arrive-as-float64)
Calc stores every number on a worksheet as a double-precision float, so numbers passed to `JLCALL` always arrive in Julia as `Float64`, even whole numbers such as `2`. This includes the results of other functions in the same formula: `=JLCALL("typeof"; JLEVAL("2"))` returns `Float64`.

This matters when calling a Julia function that requires an integer, whether as a positional argument (e.g. `rand(3)`) or a named one (e.g. `round(x; digits=2)`, `split(s, ","; limit=2)`). Passing `Float64` gives a `MethodError` or `TypeError`. There are three workarounds:
 * Write the whole call in `JLEVAL`, e.g. `=JLEVAL("rand(3)")`, if the integer is a constant.
 * Convert in the formula, e.g. `=JLCALL("n -> rand(Int(n))"; B1)`.
 * Make it a [worksheet function of your own](own_functions.md), declaring the argument as an integer, e.g. `@calc binom(n::Int, k::Int) = binomial(n, k)`, then `=JL("JL.binom"; 5; 2)`.

## Arguments with declared types
The arguments of [your own worksheet functions](own_functions.md) are converted to the types their method declares. A conversion happens only when the value doesn't already fit, and only when it is exact: `2.0` becomes `2` for an `Int`, but `2.5` is passed unchanged, and Julia gives a `MethodError`. `JLCALL` makes no such conversions.

|Declared as|Calc passes|Julia receives|
|:----------|:----------|:-------------|
|`Int`, or another integer type|A whole number|The integer|
|`Bool`|`TRUE`, `FALSE`, 1 or 0|`true` or `false`|
|`Date`, `DateTime`|A date or time|The date or time|
|`Symbol`, `Char`|Text|The symbol, or the character if there is just one|
|`Vector`, such as `Vector{Float64}`|A row, a column or a single cell|A vector|
|`Matrix`|A column or a single cell|A matrix with one column|
|A type that allows `missing`, such as `Vector{Union{Missing,Float64}}`|A range with empty cells|`missing` for each empty cell|

## [Dates](@id dates)
A date in Calc is a number with a date format: the days since the document's _null date_, normally 30 December 1899 (Tools > Options > LibreOffice Calc > Calculate). Add-in functions get the number and not the format, so a date passed to `JLCALL` arrives as a plain number. Declare an argument of your own function as a `Date` to receive a date, whatever null date the document uses: `@calc weekday(d::Date) = dayname(d)`, with `using Dates`.

`Date` and `DateTime` results become numbers in the same way, using the document's own null date, and Calc shows them as dates.

## [Formats of results](@id result-formats)
From LibreOffice 27.2, Julia's dates, times, durations and Booleans take Calc's standard format for their type, as the results of Calc's own `DATE` and `TRUE` do. This also works in arrays and tables, where each value has its own format, and for [asynchronous functions](own_functions.md#Asynchronous-functions).
 * A format you have given the cell yourself is kept.
 * To show a plain number instead, format the cell as a number. For a Boolean you can also return `Int(b)`.
 * If another function takes the array, as in `=HSTACK(JLEVAL("[true, false]"))`, the formats are lost.

Before LibreOffice 27.2, an add-in can't format its results. They show as plain numbers, so format the cells yourself.

## [Tables](@id tables)
A `DataFrame`, or any other table that supports [Tables.jl](https://tables.juliadata.org/stable/), returns as a range with the column names in its first row. Enter the formula as an [array formula](@ref array-formulas): with Enter alone, the cell shows only the first column's name.
 * For the values without the names, return `Matrix(df)`.
 * For one row of a `DataFrame`, return `df[1:1, :]`, which is still a table. `df[1, :]` is not, and shows as text.
 * To keep a large table in Julia instead, for other formulas to use, return a [handle](handles.md) to it. Functions exposed with `handle=true` always do, whatever the type of the result.

!!! details "A DataFrame as a table, and as a handle"
    `df` is a `DataFrame` with six rows, defined in the startup file. `JL.SALES`, exposed with `handle=true`, returns a handle to it, which the last two formulas use.

    ![A DataFrame returned to Calc as a table with its column names, summarised by group, and then kept in Julia behind a handle that other formulas count and sort](assets/images/tables.gif)

## [Complex numbers](@id complex-numbers)
Calc has no complex type: its functions for complex numbers, such as `IMREAL`, `IMSUM` and `IMABS`, take and return text such as `1-2i`. Complex results from Julia arrive in that form, so `=IMREAL(JLEVAL("1-2im"))` returns 1. One whose imaginary part is exactly 0 arrives as an ordinary number, so it can be used in any formula.

In the other direction, a complex number on a worksheet arrives in Julia as a `String`, which `parse(ComplexF64, s)` converts. Julia can't parse Calc's short forms without a digit before the `i`, such as `1+i`; results from CallFromCalc are written `1+1i`, which both can read.
