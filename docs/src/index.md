# CallFromCalc.jl - call Julia from LibreOffice Calc

Call [Julia](https://julialang.org/) from LibreOffice Calc worksheets. The code, issues and releases are on [GitHub](https://github.com/TimG1964/CallFromCalc.jl).

CallFromCalc is a LibreOffice extension that lets you use any Julia function in a worksheet formula. For example, `=JLEVAL("using LinearAlgebra")` makes the functions of one of Julia's standard libraries available, then `=JLCALL("eigvals"; A1:J10)` passes a range to Julia as a matrix and returns its eigenvalues to the worksheet - something Calc has no built-in function for. Keep your front end in Calc, and do the heavy computation in Julia.

 * Your own Julia functions can also be worksheet functions in their own right: mark one with `@calc`, register it, and call it as `=JL.MY_FUNCTION(A1; B1)` - see [Your own worksheet functions](own_functions.md).
 * Keep large or complex Julia objects - a big matrix, a fitted model, a DataFrame - in Julia, and pass them between formulas as [handles](handles.md): short strings such as `jl:Array#17@k3x9` that stand for the objects.
 * Julia starts by itself when a worksheet first needs it, and stops when LibreOffice closes.
 * Slow functions can run in the background, so that Calc stays usable: see [`async=true`](own_functions.md#Asynchronous-functions).
 * Runs on Windows, macOS and Linux, with LibreOffice 7.6 or later.
 * CallFromCalc is the Calc counterpart of [CallFromExcel](https://github.com/PGS62/CallFromExcel.jl), by Philip Swannell. It is a separate package, but follows CallFromExcel's design and adapts parts of its code and of this documentation, including the examples.

!!! note "Early release"
    CallFromCalc is at version 0.1.x. The names that spreadsheets store for its functions are now fixed, so later versions will still open spreadsheets you save now. The Julia functions and their options may still change before version 1.0.

!!! warning "Open only documents you trust"
    A document whose formulas call `JLEVAL` or `JLCALL` can run any Julia code when it recalculates, and LibreOffice's macro security does not cover add-in functions. See [Security](how_it_works.md#Security).

## Demo
Here's a quick demonstration of CallFromCalc's functions in action. The Julia session on the left echoes each call from Calc on the right, as it was started with `serve()`. (Normally Calc starts Julia itself, without a window - see [Attaching to a running Julia session](attaching.md).) The annotations in brown text ("Formula at...") are there to make the demo clearer; they won't appear when you try CallFromCalc for yourself. To replay the GIF, refresh your browser (F5). Things to look for:
 * **Complex numbers (E7).** `eigvals` returns the eigenvalues of the matrix in A7:C9 - something Calc has no function for. Two of them are complex, and come back as text that Calc's own complex-number functions, such as `IMREAL`, can read. The third is real, and comes back as a number. See [Marshalling](marshalling.md).
 * **Array formulas.** Formulas that return more than one value, such as those at E7 and B15, are entered with Ctrl+Shift+Enter. Calc then fills as many cells as the result needs. It calls Julia twice to do so, the first time to find the size, so each call appears twice on the left.
 * **Your own worksheet function (A12 and B15).** `@calc` turns a one-line Julia function into a worksheet function, `JL.birthday`, which `JL` can call straight away. With `broadcast=true`, it works over the range A15:A20: in a group of 23 people, it's more likely than not that two share a birthday. Once [registered](own_functions.md), it can also be called as `=JL.BIRTHDAY(A15:A20)`.
 * **Exact arithmetic (A23 and A26).** Julia's arbitrary-precision integers give 60! exactly, all 82 digits. Calc's `FACT` gets only the first 15 right.

![Calling Julia from Calc: eigenvalues with JLCALL, a Julia function made into the worksheet function JL.birthday with @calc, and 60 factorial in full, with the Julia REPL echoing each call](assets/images/demo.gif)
