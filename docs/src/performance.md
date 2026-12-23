# Performance

Calls are fast: a simple call takes about 0.3 milliseconds, measured over 5,000 cells each holding a different `JLEVAL` formula. `=JLCALL("sort"; A1:A1000000)` sorts a million numbers in about 3 seconds, including sending them to Julia and back.

For large ranges, nearly all of the time is Calc's own. A formula that only copies a million numbers, `=A1:A1000000`, already takes 2.2 of those 3 seconds.

## Measurements

The median of 5 recalculations of each formula, on the same PC (Intel Core i5-3570K, 16 GB, Windows 10, Julia 1.13.5) in Calc, and in 64-bit Excel (Microsoft 365) with [CallFromExcel](https://github.com/PGS62/CallFromExcel.jl) 0.2.4. The scripts are in the [`bench`](https://github.com/TimG1964/CallFromCalc.jl/tree/main/bench) folder. Treat the times as a guide: this is a PC from 2012, and yours is probably faster.

|Test|Calc, ms|Excel, ms|
|:---|---:|---:|
|*Without Julia:* copy 100,000 numbers|224|17|
|*Without Julia:* copy 1,000,000 numbers|2222|134|
|*Without Julia:* copy 100,000 mixed values|253|26|
|5,000 cells, each `JLEVAL("1+k")`|1375|1593|
|`sum` of 100,000 numbers|39|15|
|`length` of 100,000 mixed values|59|46|
|`1:100000`|245|17|
|`(1:100000).*pi`|245|20|
|100,000 strings from Julia|302|73|
|100,000 mixed values from Julia|1316|153|
|`identity` of 100,000 numbers|283|37|
|`identity` of 100,000 strings|349|110|
|`identity` of 100,000 mixed values|949|88|
|`sort` of 1,000,000 numbers|2926|343|
|2,000 cells, each making a [handle](handles.md)|269|216|
|A `DataFrame` of 5,000 x 1,024 numbers|16496|1188|

So small calls take about as long in both, and large ranges take much longer in Calc. That isn't the time spent on the way to Julia and back. Of the 283 ms for `identity` of 100,000 numbers, the add-in and Julia take about 14 ms, and of the 949 ms for mixed values about 41 ms. The rest is Calc turning its cells into the array it gives the add-in, and the result into cells. Numbers and text in the same column cost it the most.

## What you can do

Keep large data in Julia. If many formulas use the same large range, or a result that's expensive to build, make it a [handle](handles.md): it is sent or built once, and each formula then sends only the handle's short text. And return the summary you want to see, not the whole result.

The first call is the slow one, as it starts Julia and loads CallFromCalc and your startup file. The first call of each function also includes Julia compiling it.

For a function that takes a long time, use [`async=true`](own_functions.md#Asynchronous-functions), so that Calc doesn't wait for it. Four such calls run at once: four of a second each take 1.1 seconds together. Cells that make the same call share one computation.
