# Debugging

A cell whose call failed shows a short message, such as `#JULIA: MethodError: no method matching ...`. `=JLLASTERROR()` returns the last error in full, with its stack trace.

Every call leaves a trace behind in Julia, so a problem can be debugged at the REPL without needing to repeat the call from Calc. For that, use a Julia session with a REPL - see [Attaching to a running Julia session](attaching.md).

* `CallFromCalc.last_question` is the expression that was evaluated - either the exact string passed to `JLEVAL`, or a description of the call, such as `myfunction(args_from_calc...)`.
* `CallFromCalc.last_answer` is the value returned by the last call that succeeded.
* `CallFromCalc.args_from_calc` holds the arguments most recently passed from Calc, as they arrived. To repeat a call, evaluate `myfunction(CallFromCalc.args_from_calc...)`, with `@enter` or your own debugging tools in front of it if you like. For [your own worksheet functions](own_functions.md), these are the arguments before conversion to the types the function declares.

All of these only reflect the most recent call, so debug before making another one. With `serve(show_results=true)`, each call and its result is also echoed to the Julia console as it happens.

**If Calc started Julia**, there is no console. Its output, including errors in your startup file, goes to `julia.log` in the comms folder: `=JLEVAL("CallFromCalc.comms_folder()")` says where that is, as does `CallFromCalc.comms_folder()` in any Julia session. If Julia won't start, look there first.

**If formulas show `#NAME?`**, Calc doesn't know the function. Run `CallFromCalc.status()` in Julia: it says whether the extension is installed, and whether it registers the functions exposed in that session. See [Registering functions](own_functions.md#Registering-functions).

For [handles](handles.md):
* `=JLEVAL("handle_count()")` shows how many objects Julia stores.
* `=JLEVAL("handle_list()")`, as an [array formula](@ref array-formulas), lists every object Julia holds, with its handle and its size in bytes - for example, to see which handles use the most memory.
