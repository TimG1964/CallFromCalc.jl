# Debugging

A cell whose call failed shows a short message, such as `#JULIA: MethodError: no method matching ...`. `=JLERROR()` returns the last error in full, with its stack trace.

Every call leaves a trace behind in Julia, so a problem can be debugged at the REPL without needing to repeat the call from Calc. For that, use a Julia session with a REPL - see [Attaching to a running Julia session](attaching.md).

* [`last_question`](@ref) is the last call, as an expression that repeats it: either the exact string passed to `JLEVAL`, or a function call such as `myfunction(args_from_calc...)`.
* [`args_from_calc`](@ref) holds the arguments of that call, as the function received them: handles replaced by the objects they stand for and, for [your own worksheet functions](own_functions.md), values converted to the types the function declares.
* [`last_answer`](@ref) is the value it returned or, if it failed, the message sent to the cell.
* [`answer_again()`](@ref answer_again) evaluates `last_question` again. Put `@enter` or your own debugging tools in front of it if you like.

All of these only reflect the most recent call, so debug before making another one. Calls of [asynchronous functions](own_functions.md#Asynchronous-functions) are not recorded, as several can run at once. After `serve()`, each call and its result are also echoed to the Julia console as they happen; [`display_results(false)`](@ref display_results) turns that off.

**If Calc started Julia**, there is no console. Its output, including errors in your startup file, goes to `julia.log` in the comms folder: `=JLEVAL("CallFromCalc.comms_folder()")` says where that is, as does `CallFromCalc.comms_folder()` in any Julia session. If Julia won't start, look there first.

**If formulas show `#NAME?`**, Calc doesn't know the function. Run `CallFromCalc.status()` in Julia: it says whether the extension is installed, and whether it registers the functions exposed in that session. See [Registering functions](own_functions.md#Registering-functions).

For [handles](handles.md):
* `=JLEVAL("handle_count()")` shows how many objects Julia stores.
* `=JLEVAL("handle_list()")`, as an [array formula](@ref array-formulas), lists every object Julia holds, with its handle and its size in bytes - for example, to see which handles use the most memory.
