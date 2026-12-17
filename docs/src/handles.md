# Object handles

Some Julia objects are large, or have no sensible representation on a worksheet: a big matrix, a DataFrame with many rows, a fitted model. Rather than returning such an object to Calc, a [worksheet function of your own](own_functions.md) exposed with `handle=true` keeps it in Julia and returns a _handle_, a short string naming it, such as `jl:Array#17@k3x9`. Pass the handle to any function in place of the object, and Julia receives the object itself. With these two functions in your [startup file](@ref startup-file), and registered:

```julia
using CallFromCalc, LinearAlgebra
@calc handle=true randmatrix(n::Int) = rand(n, n)
@calc handle=true inverse(m) = inv(m)
```

a worksheet might have:

|Cell|Formula|Result|
|:---|:------|:-----|
|A1|`=JL.RANDMATRIX(1000)`|`jl:Array#1@k3x9`|
|A2|`=JLCALL("sum"; A1)`|the sum of the matrix's million elements|
|A3|`=JL.INVERSE(A1)`|`jl:Array#2@k3x9`, a handle to its inverse|
|A4|`=JLCALL("maximum"; A3)`|the inverse's largest element|

The matrix is built once and stays in Julia, however many formulas use it. A handle can be passed to `JLCALL`, `JL` and your own worksheet functions, including inside a range: a column of handles arrives in Julia as a vector of the objects. `=JLCALL("identity"; A1)` returns a handle's object to the worksheet as data. A handle's text is `jl:<label>#<id>@<session>`: the label is the object's type (or a label you choose, see below), for people reading the sheet, the id numbers each object, and the session identifies the Julia process holding it.

Handles and data are two separate ways to return the same object, and you choose one for each function. With `handle=true` the result is always a handle, whatever its type or size; without it, the result is always data, laid out as [Marshalling](marshalling.md) describes. So a `DataFrame` can stay in Julia behind a handle while other cells show parts of it: with its handle in A1, `=JLCALL("df -> first(df, 10)"; A1)`, entered as an [array formula](@ref array-formulas), shows its first ten rows under their column names.

In the demo below, `JL.SAMPLE` returns a handle to 100 million random numbers - about 95 times as many as fit in a worksheet column. `length`, `mean`, `std` and `JL.HISTOGRAM` all work on the same object in Julia, and only their small results come back to Calc. Changing σ rebuilds the sample and everything that uses it. Before recording, these lines were put in the startup file, and the two functions [registered](own_functions.md#Registering-functions):

```julia
using CallFromCalc, Statistics
@calc handle=true sample(n, σ) = σ .* randn(Int(n))
@calc histogram(x, edges) = [count(v -> lo <= v < hi, x) for (lo, hi) in zip(edges, edges[2:end])]
```

 * `n`, `σ` and `sample` in the formulas are names, defined in the document for the cells beside those labels.
 * The annotations in brown text ("Formula at...") are to make what's happening in the demo clearer. They won't appear when you try CallFromCalc for yourself.
 * Replay the GIF by refreshing your browser (F5).

![A worksheet function returning a handle to 100 million random numbers kept in Julia, with length, mean, std and a histogram computed from it, and recalculated when an input changes](assets/images/handles.gif)

## Points to note

### Lifetime
Calc doesn't tell an add-in when a cell stops using a handle. So when a formula is edited or deleted, or its inputs change, the old object stays in Julia until the next _sweep_: CallFromCalc has Calc recalculate every formula in the documents that have called Julia, as Ctrl+Shift+F9 does, and frees the objects that no formula asked for.

A sweep starts by itself once there are 1000 handles and twice as many as the last sweep left. It is the number of handles that counts, not their size, so with large objects you may want sweeps sooner. Each object in the demo above takes 800 MB, for example, and changing σ leaves the old one in place.
 * `=JLEVAL("sweep_handles()")` asks for a sweep.
 * `handle_sweep_threshold(10)`, in your startup file, has sweeps start at 10 handles instead of 1000.

As a sweep recalculates everything, it also runs asynchronous functions again, and gives new values for Calc's volatile functions such as `RAND`.

### Same formula, same object
Formulas with the same function and the same arguments share one object, as do copies of a cell, and recalculating - even with Ctrl+Shift+F9 - doesn't rebuild it. So `=JL.RANDMATRIX(3)` keeps its first random numbers. To get a separate, or new, object, change an input, for example an extra argument that the Julia function ignores. Exposing any function again, as including your startup file again does, also has every object rebuilt when its cell is next recalculated.

### Volatile arguments
If an argument changes every time Calc recalculates, as one that uses `RAND` or `NOW` does, the function builds a new object each time, and the old ones stay until a sweep. Generate such data in Julia instead.

### Don't change a handle's object
A function that changes its argument, such as `push!` or `sort!`, changes the stored object without changing its handle, so cells using it aren't recalculated, and results depend on the order Calc calculates in. Use functions that return a new object, such as `sort`, and make a new handle of the result.

### When Julia restarts
A handle belongs to the Julia session that made it. After Julia restarts, or when you reopen a document that was saved with handles in it, formulas that use an old handle give an error saying that it was not found. Press Ctrl+Shift+F9 to recalculate everything, which builds the objects again.

### Strings that look like handles are handles
Any string of the form `jl:<label>#<id>@<session>` is taken to be a handle, whether a formula returned it or it was typed. The whole string must have that form: `<label>` is any text without `#`, `@` or spaces (it may be empty), `<id>` is a number, and `<session>` is letters and digits. If its object has been freed, or it comes from an earlier Julia session, the call gives a "not found" error, rather than passing the string to Julia.

### Seeing what Julia holds
`=JLEVAL("handle_count()")` gives the number of objects kept, and `=JLEVAL("handle_list()")`, entered as an [array formula](@ref array-formulas), lists each handle with the memory its object uses.

### Labels for your own types
The label is the name of the object's type, without its module or parameters (`Array` for a `Matrix{Float64}`). To choose your own, add a method to `CallFromCalc.handle_label`, for example (on a bank's derivative desk) `CallFromCalc.handle_label(x::YieldCurve) = "Curve_$(x.currency)_$(x.floatingindex)"`, so that a sheet shows `jl:Curve_USD_SOFR#3@k3x9`. The label is worked out once, when the handle is created, and any `#`, `@`, whitespace or control character in it is replaced by `_`.
