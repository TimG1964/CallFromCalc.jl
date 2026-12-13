# Experiment 003 (v1): binary-UNO C add-in built with Zig (MinGW ABI)

| Probe | Formula | Cell shows |
|---|---|---|
| CTEST(1)  [expect 2] | `=CTEST(1)` | VALUE '2' |
| CTEST(A7) [expect 43] | `=CTEST(A7)` | VALUE '43' |
| CECHO empty | `=CECHO(A3)` | STRING 'double:0' |
| CECHO TRUE() | `=CECHO(A4)` | STRING 'double:1' |
| CECHO text | `=CECHO(A5)` | STRING "string:'text'" |
| CECHO non-BMP | `=CECHO(A10)` | STRING "string:'café 😀'" |
| CECHO omitted | `=CECHO()` | STRING 'void:' |
| CECHO range | `=CECHO(C1:D2)` | STRING '[][]any:2x2' |
| CECHO error cell | `=CECHO(A1)` | ERROR 532 #DIV/0! |
| CVARARGS | `=CVARARGS("f";1;"a";C1:D2)` | STRING "fn=f n=3 double:1 string:'a' [][]any:2x2" |
| DYNALPHA(5) [generic; expect 1005] | `=DYNALPHA(5)` | VALUE '1005' |
| DYNBETA [generic] | `=DYNBETA("hi";A7)` | STRING "dynBeta(string:'hi'; double:42)" |
| DYNGAMMA [only in v2] | `=DYNGAMMA(1;"x";2)` | ERROR 525 #NAME? |
| DYNDELTA [only in v2, varargs only] | `=DYNDELTA(1;"b";C1:D2)` | ERROR 525 #NAME? |


## Add-in log

```
[c tid=20884] component_getFactory(org.julialang.callfromods.ctest.CTestAddIn)
[c tid=20884] CTestAddIn constructed
[c tid=20884] queryInterface(com.sun.star.beans.XPropertySet) -> not supported
[c tid=20884] getDisplayFunctionName(cTest)
[c tid=20884] getDisplayFunctionName(cEcho)
[c tid=20884] getDisplayFunctionName(cVarargs)
[c tid=20884] getDisplayFunctionName(dynAlpha)
[c tid=20884] getDisplayFunctionName(dynBeta)
[c tid=20884] getDisplayFunctionName(cTest)
[c tid=20884] getDisplayFunctionName(cEcho)
[c tid=20884] getDisplayFunctionName(cVarargs)
[c tid=20884] getDisplayFunctionName(dynAlpha)
[c tid=20884] getDisplayFunctionName(dynBeta)
1797176991749 [cpp tid=20884] JLTestAddIn constructed
2026-12-13T15:49:51.841 [MainThread] ProbeAddIn constructed
2026-12-13T15:49:51.841 [MainThread] setLocale en US
2026-12-13T15:49:51.842 [MainThread] setLocale en US
[c tid=20884] cTest 1
[c tid=20884] cTest 42
[c tid=20884] cEcho
[c tid=20884] cEcho
[c tid=25884] cEcho
[c tid=20884] cEcho
[c tid=20884] cEcho
[c tid=20884] cEcho
[c tid=25884] cVarargs n=3
[c tid=20884] dynamic dispatch: dynAlpha (1 params)
[c tid=25884] dynamic dispatch: dynBeta (2 params)
[c tid=22740] CTestAddIn freed
```
