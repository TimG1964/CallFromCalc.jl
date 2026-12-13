# Experiment 003 (v3-julia): binary-UNO C add-in built with Zig (MinGW ABI)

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
| DYNGAMMA [only in v2] | `=DYNGAMMA(1;"x";2)` | STRING "dynGamma(double:1; string:'x'; double:2)" |
| DYNDELTA [only in v2, varargs only] | `=DYNDELTA(1;"b";C1:D2)` | STRING "dynDelta([]any:3 [double:1, string:'b', [][]any:2x2])" |
| DYNEPSILON [only in Julia-generated v3; expect 1005] | `=DYNEPSILON(1;2;A7-40)` | VALUE '1005' |
| DYNZETA [only in Julia-generated v3] | `=DYNZETA("L";C1:D2;1;"z")` | STRING "dynZeta(string:'L'; [][]any:2x2; []any:2 [double:1, string:'z'])" |


## Add-in log

```
[c tid=26108] component_getFactory(org.julialang.callfromods.ctest.CTestAddIn)
[c tid=26108] CTestAddIn constructed
[c tid=26108] queryInterface(com.sun.star.beans.XPropertySet) -> not supported
[c tid=26108] getDisplayFunctionName(cTest)
[c tid=26108] getDisplayFunctionName(cEcho)
[c tid=26108] getDisplayFunctionName(cVarargs)
[c tid=26108] getDisplayFunctionName(dynAlpha)
[c tid=26108] getDisplayFunctionName(dynBeta)
[c tid=26108] getDisplayFunctionName(dynGamma)
[c tid=26108] getDisplayFunctionName(dynDelta)
[c tid=26108] getDisplayFunctionName(dynEpsilon)
[c tid=26108] getDisplayFunctionName(dynZeta)
[c tid=26108] getDisplayFunctionName(cTest)
[c tid=26108] getDisplayFunctionName(cEcho)
[c tid=26108] getDisplayFunctionName(cVarargs)
[c tid=26108] getDisplayFunctionName(dynAlpha)
[c tid=26108] getDisplayFunctionName(dynBeta)
[c tid=26108] getDisplayFunctionName(dynGamma)
[c tid=26108] getDisplayFunctionName(dynDelta)
[c tid=26108] getDisplayFunctionName(dynEpsilon)
[c tid=26108] getDisplayFunctionName(dynZeta)
1797177403599 [cpp tid=26108] JLTestAddIn constructed
2026-12-13T15:56:43.685 [MainThread] ProbeAddIn constructed
2026-12-13T15:56:43.685 [MainThread] setLocale en US
2026-12-13T15:56:43.686 [MainThread] setLocale en US
[c tid=13372] cTest 1
[c tid=13372] cTest 42
[c tid=26108] cEcho
[c tid=26108] cEcho
[c tid=13372] cEcho
[c tid=13372] cEcho
[c tid=13372] cEcho
[c tid=26108] cEcho
[c tid=26108] cVarargs n=3
[c tid=26108] dynamic dispatch: dynAlpha (1 params)
[c tid=26108] dynamic dispatch: dynBeta (2 params)
[c tid=13372] dynamic dispatch: dynGamma (3 params)
[c tid=13372] dynamic dispatch: dynDelta (1 params)
[c tid=13372] dynamic dispatch: dynEpsilon (3 params)
[c tid=13372] dynamic dispatch: dynZeta (3 params)
[c tid=26912] CTestAddIn freed
```
