# Experiment 002: native C++ add-in results

| Probe | Formula | Cell shows | Add-in log |
|---|---|---|---|
| JLTEST(1)  [success criterion: 2] | `=JLTEST(1)` | VALUE '2' | jlTest 1 |
| JLTEST(A7) | `=JLTEST(A7)` | VALUE '43' | jlTest 42 |
| JLTEST("text") | `=JLTEST("text")` | ERROR 519 #VALUE! | **not called** |
| CPPTYPE #DIV/0! | `=CPPTYPE(A1)` | ERROR 532 #DIV/0! | **not called** |
| CPPTYPE #N/A | `=CPPTYPE(A2)` | ERROR 32767 #N/A (NoValue) | **not called** |
| CPPTYPE empty | `=CPPTYPE(A3)` | STRING 'double:0' | cppType double:0 |
| CPPTYPE TRUE() | `=CPPTYPE(A4)` | STRING 'double:1' | cppType double:1 |
| CPPTYPE text | `=CPPTYPE(A5)` | STRING "string:'text'" | cppType string:'text' |
| CPPTYPE date | `=CPPTYPE(A6)` | STRING 'double:46023' | cppType double:46023 |
| CPPTYPE ="" | `=CPPTYPE(A8)` | STRING "string:''" | cppType string:'' |
| CPPTYPE non-BMP | `=CPPTYPE(A10)` | STRING "string:'café 😀'" | cppType string:'café 😀' |
| CPPTYPE omitted | `=CPPTYPE()` | STRING 'void:' | cppType void: |
| CPPTYPE range | `=CPPTYPE(C1:D2)` | STRING '[][]any:2x2' | cppType [][]any:2x2 |
| CPPARRAY C1:D2 | `=CPPARRAY(C1:D2)` | STRING "2x2 \| double:1.5 \| string:'x' \| string:'' \| double:1" | cppArray 2x2 \| double:1.5 \| string:'x' \| string:'' \| double:1 |
| CPPVARARGS | `=CPPVARARGS("f";1;"a";C1:D2)` | STRING "fn=f n=3 double:1 string:'a' [][]any:2x2" | cppVarargs fn=f n=3 double:1 string:'a' [][]any:2x2 |
| CPPRETURN bool true | `=CPPRETURN(0)` | VALUE '0' | cppReturn 0 |
| CPPRETURN bool false | `=CPPRETURN(1)` | VALUE '0' | cppReturn 1 |
| CPPRETURN void | `=CPPRETURN(2)` | ERROR 32767 #N/A (NoValue) | cppReturn 2 |
| CPPRETURN double 1 | `=CPPRETURN(3)` | VALUE '1' | cppReturn 3 |
| CPPTHREAD (1st) | `=CPPTHREAD(1)` | STRING 'tid=4088 (same as first call)' | cppThread tid=4088 (same as first call) |
| CPPTHREAD (2nd) | `=CPPTHREAD(2)` | STRING 'tid=4088 (same as first call)' | cppThread tid=4088 (same as first call) |
| CPPDOCURL() | `=CPPDOCURL()` | STRING 'url=file:///C:/Users/tim/OneDrive/Documents/Julia/CallFromODS/experiments/002-cpp-jltest/out/jltest-result.ods' | cppDocUrl url=file:///C:/Users/tim/OneDrive/Documents/Julia/CallFromODS/experiments/002-cpp-jltest/out/jltest-result.ods |

## XVolatileResult pushed from a std::thread

- initial: 'initial:n', after 3.5 s: 'updated:n'

## Benchmark

- 10000 cells `=JLTEST(i)`, last value correct: True
- `calculateAll()` times (s): 2.886, 2.868, 2.775 -> about 277.5 microseconds per cell (includes the other cells and the UNO round trip from this script)

## Stored names in content.xml

- `of:=ORG.JULIALANG.CALLFROMODS.JLTEST.JLTESTADDIN.CPPARRAY`
- `of:=ORG.JULIALANG.CALLFROMODS.JLTEST.JLTESTADDIN.CPPDOCURL`
- `of:=ORG.JULIALANG.CALLFROMODS.JLTEST.JLTESTADDIN.CPPRETURN`
- `of:=ORG.JULIALANG.CALLFROMODS.JLTEST.JLTESTADDIN.CPPTHREAD`
- `of:=ORG.JULIALANG.CALLFROMODS.JLTEST.JLTESTADDIN.CPPTYPE`
- `of:=ORG.JULIALANG.CALLFROMODS.JLTEST.JLTESTADDIN.CPPVARARGS`
- `of:=ORG.JULIALANG.CALLFROMODS.JLTEST.JLTESTADDIN.CPPVOLATILE`
- `of:=ORG.JULIALANG.CALLFROMODS.JLTEST.JLTESTADDIN.JLTEST`

## Listener events in the log

```
1797176356090 [cpp tid=18544] JLTestAddIn constructed
2026-12-13T15:39:16.177 [MainThread] ProbeAddIn constructed
1797176356276 [cpp tid=4088] volatile.addResultListener n
1797176358286 [cpp tid=8916] volatile.push n listeners=1
1797176371370 [cpp tid=26204] volatile.removeResultListener n
```
