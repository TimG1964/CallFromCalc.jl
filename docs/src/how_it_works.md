# How CallFromCalc works

CallFromCalc's LibreOffice extension contains a small add-in written in C. It uses LibreOffice's binary UNO interface directly, so it avoids the differences between C++ compilers, and one library serves any set of worksheet functions. The add-in communicates with Julia over a local HTTP connection:
1) [`serve`](@ref) starts a small HTTP server in Julia on a free local port, and writes the port number and two random tokens to a file, `Port.txt` in the comms folder, so that the add-in can find it. If a worksheet function finds no Julia there, the add-in starts one (unless installed with `launch=false`). That Julia includes your startup file, serves, and exits when LibreOffice does.
2) For every worksheet function, the add-in encodes the function's name and its arguments (marshalled per the rules described in [Marshalling](marshalling.md)) in a compact binary format, and POSTs them to the server's `/invoke` endpoint. It doesn't need to know what the function means.
3) Julia decides what to do. For `JLEVAL` it evaluates the expression in `Main`, and for `JLCALL` it calls the function named. For one of [your own worksheet functions](own_functions.md), it looks the name up among those exposed with `@calc` or `expose_to_calc`, converts the arguments to the types the method declares, and broadcasts if asked to.
4) The add-in decodes the response into worksheet values. A call that fails in Julia comes back marked as a failure rather than as a value, and the add-in shows it as text such as `#JULIA: MethodError: ...`.

Other points to note:
 * **Registering functions.** Calc learns what functions an add-in has from a type library in the extension, and reads it once per session. [`register_functions`](@ref) writes a new type library and the functions' descriptions, entirely in Julia, and reinstalls the extension with them. The C library stays the same.
 * **Documents store long names.** An `.ods` file stores `=JL.BIRTHDAY(23)` as a call of `ORG.CALLFROMCALC.CALLFROMCALC.JFJL_1BIRTHDAY`. Calc shows the long name if the function isn't registered.
 * **Object handles.** Excel tells an add-in when a cell stops using a value; Calc doesn't. So [handles](handles.md) are freed by a sweep: the add-in has Calc recalculate the documents that have called Julia, and Julia frees the objects that no formula asked for.
 * **Asynchronous functions** use Calc's `XVolatileResult` interface: the add-in returns a placeholder, and worker threads fill it in when Julia answers. Cells that make the same call while it is being computed share the one computation.
 * **Versions.** The add-in tells Julia which version of the package made the extension. If the Julia package's version differs, messages for calls that fail say so.

## Security

A document that calls `JLEVAL` or `JLCALL` can run any Julia code when it recalculates. LibreOffice's macro security does not cover add-in functions. Treat documents that use CallFromCalc like code, and open them only from sources you trust.

 * **Protected:** Julia listens only on 127.0.0.1 and answers only requests that carry the session token from its port file. That file is readable only by you on Linux and macOS, and it lives in your own temp folder on Windows. Requests from web pages are refused. The add-in checks that it is talking to the Julia that wrote the port file.
 * **Not protected:** what a document's formulas ask Julia to do. By default, Calc doesn't recalculate most formulas when it opens a document, but editing or recalculating it runs them.
 * **To allow only your own functions:** turn off `JLEVAL` and `JLCALL` - see [Turning off ad hoc calls](@ref adhoc).
 * **To limit exposure:** with `CallFromCalc.installme(launch=false)`, Julia runs only when you start it. Prefer `@calc` functions over `JLEVAL` in documents you share.

### [Turning off ad hoc calls](@id adhoc)
`JLEVAL` and `JLCALL` are on by default. If your documents need only [your own worksheet functions](own_functions.md), you can turn both off:

 * For the Julia that Calc starts, install with `CallFromCalc.installme(startup="C:/MyCode/myfunctions.jl", adhoc=false)`, and restart LibreOffice. Give `adhoc=false` each time you run `installme`, which replaces all the previous settings. `register_functions` keeps them.
 * For a Julia session you start yourself, use `serve(adhoc=false)`. The setting made by `installme` doesn't apply to it, and calling `serve()` again without `adhoc=false` turns them back on.

Formulas that use them then show `#JULIA: JLEVAL is turned off...`, while `JL`, `JLERROR` and your own functions, such as `=JL.BIRTHDAY(23)`, work as before. No built-in worksheet function can change the setting.

This doesn't make it safe to open any document: a formula can still call every function you have exposed, with any arguments. Don't expose a function that runs code or commands it is given, or that deletes or overwrites files it is told to.

## Viewing the code
The add-in's source is in the [`native`](https://github.com/TimG1964/CallFromCalc.jl/tree/main/native) folder of the repository. Julia source code is always visible on your PC, and the [@functionloc](https://docs.julialang.org/en/v1/stdlib/InteractiveUtils/#InteractiveUtils.@functionloc) macro is an easy way to locate the code of any function you're interested in.
