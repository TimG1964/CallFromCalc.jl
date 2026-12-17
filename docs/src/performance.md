# Performance

Calls are fast: a simple call takes about 0.1 milliseconds, measured over 10,000 cells each holding a different `JLEVAL` formula. `=JLCALL("sort"; A1:A1000000)` sorts a million numbers in about a second, including sending them to Julia and back. Calc's own `=SORT(A1:A1000000)` took 47 seconds on the same PC.

For large ranges, most of the time is Calc's own: a formula that only multiplies the million numbers by 1, `=A1:A1000000*1`, already takes 0.7 seconds. These are measurements on one Windows PC, so treat them as a guide.

Sending data is usually the cost you can avoid. If many formulas use the same large range, or a result that's expensive to build, keep it in Julia as a [handle](handles.md): it is sent or built once, and each formula then sends only the handle's short text.

The first call is the slow one, as it starts Julia and loads CallFromCalc and your startup file. The first call of each function also includes Julia compiling it.

For a function that takes a long time, use [`async=true`](own_functions.md#Asynchronous-functions), so that Calc doesn't wait for it.
