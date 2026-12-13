# Phase 0 findings

Status: **in progress**. Last updated 13 Dec 2026.

**Environment:**
- Windows 11 x64
- LibreOffice 26.8.3.1 (x64) and the LibreOffice SDK 26.8.3.1
- MSVC 14.44 (VS 2022 Build Tools)
- Zig 0.17.1

**Method:** a *test-only* probe add-in written in Python, using LibreOffice's bundled interpreter. It is never shipped (see `experiments/001-python-probe/`). It implements a probe interface (`XJuliaProbe.idl`) and logs every call, so we can see *whether* Calc called it, not only what the cell shows. A driver starts a headless `soffice` on an isolated profile, enters the formulas, and records the results.

Raw output:
- `experiments/001-python-probe/results.md`
- `experiments/001-python-probe/driver_volatile.py`

Everything below is **[F]** for LibreOffice 26.8 on Windows unless marked otherwise. Linux and macOS still need re-running, and so does the native component, because some behaviour could depend on PyUNO.

---

## 1. Values passed *into* an add-in

| Input | What the add-in receives (`any` parameter) | Implication for CallFromODS |
|---|---|---|
| Number | `double` | Straightforward. |
| Date (`DATE(2026;1;1)`) | `double` 46023 (serial) | Convert with the document's `NullDate` (see section 4). |
| `TRUE()`, `=1=1`, a TRUE cell | `double` 1.0 | **Booleans are indistinguishable from 1/0 on input.** This confirms the assumption. |
| Text, including the non-BMP 😀 | `string`, intact (surrogate pairs survive) | Transcode UTF-16 to UTF-8. |
| `=""` | `string` "" | |
| **Empty cell (scalar reference)** | **`double` 0.0** | **An empty cell is indistinguishable from 0.** This differs from CallFromExcel, where empty becomes `missing`. |
| **Empty cell inside a range** | **`string` ""** | An empty cell is indistinguishable from `=""` inside ranges. |
| Omitted argument (`=F()`) | `void` | The only case that gives `void`, which maps to `nothing`. |
| Range given to an `any` parameter | `sequence<sequence<any>>` | **One `any` parameter accepts both a scalar and a range,** so generic entry points can use `any` everywhere. |
| Error cell (`#DIV/0!`, `#N/A`) | **The add-in is not called.** The cell shows the same error. | Error inputs cannot reach Julia. Propagation is automatic. |
| Range containing an error | **Not called.** The cell shows **Err:504**, not the original error. | Document this. It differs from Excel. |
| Error cell among varargs | Not called; the original error propagates. | |

**Varargs.** A trailing `sequence<any>` parameter works. 0, 3 and 30 extra arguments all worked, so the function had 31 arguments, which is beyond the "16" quoted in old help pages. Ranges among the varargs arrive as nested sequences. `=JL("fn"; args…)` is viable.

**Open question.** Can an `XCellRange` parameter (a by-reference range) recover the distinction between empty cells and zeros, and between booleans and numbers, by reading cell types? It costs extra UNO calls. This matters only if CallFromExcel-level type fidelity is wanted.

## 2. Values returned *from* an add-in

| Return value | Cell shows |
|---|---|
| `double` / integer | the number |
| `string` "" | empty string |
| `void` | **#N/A** |
| NaN or ±Inf | **#NUM!** (Err:503) |
| **`boolean` true or false** | **0 for both.** The native side must convert booleans to 1.0/0.0 itself. |
| 2-D sequence, entered as an array formula | Fills the range. Inside it, `void` becomes an empty cell and `boolean` becomes 0. |
| 2-D sequence, entered as an ordinary formula through the API | **Only the top-left value. No dynamic spill** in 26.8 when the formula is entered through `setFormula`. **[S]** Re-check in the UI. |

## 3. Errors

| Exception thrown | Cell shows |
|---|---|
| `IllegalArgumentException` | Err:502 |
| `NoConvergenceException` | Err:523 |
| `RuntimeException` / any other | #VALUE! |

Arbitrary error text cannot be returned. The plan's policy stands: return the string `"#JULIA: <message>"`, mirroring CallFromExcel's `#<message>!`.

## 4. The hidden `XPropertySet` argument: the document model itself

The hidden first parameter is the **spreadsheet document model** (`ScModelObj`), not just a property bag. Available through it:
- `getURL()` / `getLocation()`: the document's file URL.
- `NullDate` (1899-12-30), `RuntimeUID` (document identity in this session), `NamedRanges`, and calculation settings.
- Probably the full `XSpreadsheetDocument` API: sheets, cells, queries.

**Implications:**
- **Trusted folders are feasible.** This is the security model sketched in CallFromExcel's `Enhancements.md`: the add-in can refuse to call Julia for documents outside trusted locations.
- Handles can be namespaced per document using `RuntimeUID`.
- Garbage collection by scanning the document's formula cells is possible (section 6).
- The *calling cell* is still unknown.

## 5. Naming and file storage

- **Display names may contain a dot:** `=JL.DOTNAME()` works. Function names are case-insensitive in formulas.
- **ODF stores the implementation-qualified programmatic name, upper-cased,** not the display name:
  `of:=ORG.JULIALANG.CALLFROMODS.PROBE.PROBEADDIN.PROBETYPE([.A1])`
  **Consequence:** the implementation name and the programmatic method names are a **frozen public contract** from the first release. Renaming either one breaks every saved workbook. Display names can change freely. Choose the production implementation name carefully, e.g. `org.julialang.CallFromODS.AddIn`.

## 6. Recalculation and `XVolatileResult`

- **Recalculation is lazy.** `setFormula` marks the cell dirty, and the add-in is called when the value is needed (display or read). An unrelated edit causes no calls. `calculateAll()` calls **every** add-in formula again: 33 cells gave 33 calls. Add-in functions are not volatile by default.
- **Identical calls share one result.** Two cells with `=PROBEVOLATILE("b")` gave **one** `addResultListener`. Calc keys on the call, as Excel-DNA's `Observe` does.
- **A push from a background thread works.** A Python `threading.Timer` called `listener.modified(...)` after 2 seconds, and all cells updated. Calc then **calls the function again**, so it must return the *same* object for the same arguments (a cache), or it will loop. Thread safety is still to be confirmed in native code.
- **`removeResultListener` is called only when the document closes.** It was not called when the formula was deleted, its arguments changed, or its row was deleted.
  - ⇒ **`XVolatileResult` cannot replicate CallFromExcel's RTD-based per-cell handle lifetime.** The plan's assumption [S] is **refuted**.
  - **Revised handle-lifetime design** (proposal):
    1. *Free all handles of a document when it closes* (`removeResultListener` at close, or a document-close event).
    2. *Mark and sweep while the document is open:* use the document model (section 4) to list formula cells (`queryContentCells(FORMULA)`), collect the handle strings in their results, and free unreferenced handles. Run it on demand (`=JLGC()` or a Julia-side `gc_handles()`), and optionally on idle.
    3. Keep explicit release.

## 7. Deployment observations

- **A brand-new profile undoes `unopkg` registration.** If `unopkg add` targets a profile that `soffice` has never run on, the first `soffice` start deletes the component registration (the user extension's `unorc` disappears). The extension still *lists* as registered.
  - Fix: start `soffice` once on the profile first (`init_profile.py`), and only then install.
  - ⇒ `CallFromODS.install()` must detect a missing or uninitialised profile, then either initialise it (headless start and terminate) or ask the user to start LibreOffice once.
- **A failed `unopkg add` can leave stale state.** `install()` should run `unopkg remove` before retrying.
- **SDK tools** (`unoidl-write.exe` and others) need LibreOffice's `program/` folder on `PATH`, for `sal3.dll` and the UCRT.
- **Windows' built-in `tar.exe` (bsdtar)** creates valid `.oxt` zips. Avoid duplicate entries, which cause "Duplicate CEN entry".
- **The 64-bit Windows C++ bridge environment is `mscx`** (`mscx_uno.dll`), not `msci`, which is the 32-bit name. Also present: `unsafe_uno_uno.dll`, `log_uno_uno.dll`, `affine_uno_uno.dll`. These are binary-UNO purpose environments, an encouraging sign for the C route.

## 8. Experiment 002: native C++ add-in (MSVC): **success criterion met**

Source: `experiments/002-cpp-jltest/`. Results: `results.md`; benchmark: `bench_cpp.py`.

- **`=JLTEST(1)` returns 2** from a native C++ component (`jltest.uno.dll`). It is built with MSVC 14.44 against the LibreOffice 26.8.3 SDK, packaged as an `.oxt`, and installed with `unopkg`. The component environment is `mscx`.
- **Every Calc behaviour in sections 1–6 is reproduced natively,** so these are Calc's behaviours, not PyUNO artefacts:
  - empty cell → `double` 0; empty cell in a range → `string` ""
  - TRUE → `double` 1; omitted argument → `void`
  - error cells → not called
  - booleans returned → 0; `void` returned → #N/A
  - varargs work; non-BMP text is intact
  - `getURL()` works through `XModel` on the hidden argument
- A string passed to a `double` parameter (`=JLTEST("text")`) gives #VALUE! without calling the add-in. Use `any` parameters in production.
- **Threads:**
  - All formula calls arrived on **one thread**, which was *not* the thread that constructed the component. Treat it as Calc's calculation thread, and assume nothing about it.
  - The `XVolatileResult` push from a `std::thread` updated the cell correctly.
  - `removeResultListener` (at document close) arrived on yet another thread.
  - ⇒ The production component needs a mutex around its connection state.
- **Speed:** with logging off, Calc's add-in call overhead is about **6.3 µs per cell**: 10k cells take 0.066 s and 100k cells 0.63 s. A built-in formula costs about 0.6 µs. This is negligible next to the planned 100–500 µs transport. (With per-call file logging into OneDrive it was about 277 µs, so keep logging off in hot paths.)
- **Dependencies of the DLL:** `sal3.dll`, `cppu3.dll`, `cppuhelper3MSC.dll`, plus the MSVC runtime (`MSVCP140`, `VCRUNTIME140`, `VCRUNTIME140_1`), which LibreOffice also ships. No other dependency.
- **SDK gotchas** (for the production build):
  - The public SDK ships only the fixed-arity `cppuhelper/implbase1.hxx` … `implbase13.hxx` (`WeakImplHelperN`). There is no variadic `implbase.hxx`.
  - `OUString` and related types are not in the global namespace; use `rtl::`.
  - `Sequence` has no `initializer_list` constructor.
  - `rtl::Reference<T>` does not convert implicitly to `uno::Reference<I>`.
  - `CPPU_CURRENT_LANGUAGE_BINDING_NAME` needs `<uno/lbnames.h>` and `-DCPPU_ENV=mscx`.
  - These are features reserved for LibreOffice's internal code (`LIBO_INTERNAL_ONLY`). LibreOffice's own `scaddins` source therefore cannot be copied as-is.
  - `cppumaker -T<list>` generates the dependencies of the listed types. About 20 type names were enough, versus about 20k headers for the whole API. Generate them outside OneDrive.

## 9. Experiment 003: binary-UNO C add-in built with Zig (MinGW ABI): **works, including dynamic functions**

Source: `experiments/003-binary-uno-c/`. Results: `results-v1.md`, `results-v2.md`; benchmark: `bench_c.py`.

- **A plain-C component in the `"uno"` environment loads and runs in MSVC-built LibreOffice 26.8.**
  - `component_getImplementationEnvironment` returns `"uno"`, and LibreOffice's own `mscx_uno` bridge maps between Calc's C++ and our C object.
  - The DLL was built with `zig cc -target x86_64-windows-gnu`, the same MinGW ABI as BinaryBuilder's Windows targets. `=CTEST(1)` returns 2, and every value probe matches the C++ and Python results.
  - ⇒ **The Windows C++ ABI problem (plan §1 point 2, §6) is solved. The native component can be built in BinaryBuilder/Yggdrasil for Windows** [F for x86_64-windows; still to be confirmed with BinaryBuilder's own GCC toolchain].
- **No link-time dependency on LibreOffice.** The DLL imports only `KERNEL32` and the Universal CRT. The ten C functions it needs from `sal3`/`cppu3` (`rtl_uString_*`, `uno_*any_construct`, `uno_type_sequence_construct`, `typelib_*`) are resolved at run time from the modules already loaded in `soffice`. No import libraries and no SDK are needed to *link*. On Linux and macOS the same code uses `dlsym(RTLD_DEFAULT, …)`.
- **Dynamic function set, without recompiling:**
  - Any method named `dyn*` is handled generically: parameter types and the return type are read from the method type description that arrives with every call.
  - Version 1 of the type library declared `dynAlpha` and `dynBeta`. Version 2 added `dynGamma(any, any, double)` and `dynDelta(sequence<any>)`.
  - With a **byte-identical DLL** (SHA-256 `eaf784c3…` both times), reinstalling the extension with the v2 `.rdb` made `=DYNGAMMA(1;"x";2)` and `=DYNDELTA(1;"b";C1:D2)` work.
  - `getProgrammaticFuntionName` is also answered at run time, by reading the interface's members through `typelib_typedescription_getByName`.
  - ⇒ **Plan §5.4 Route 2 (generated `=JL.MYFUNC()` names) is feasible.** Julia generates the IDL-equivalent `.rdb` (plus `.xcu` and `.components`), rebuilds the `.oxt` around the same DLL, reinstalls it, and LibreOffice restarts.
  - The remaining piece is producing the `.rdb` without the SDK's `unoidl-write`: either write the UNOIDL binary format from Julia, or ship `unoidl-write`. **Done from Julia: see section 10.**
- **Speed through the bridge:** about **5.0 µs per call** (100k cells: 0.50 s), and 5.1 µs through the generic `dyn*` path. That compares with 6.25 µs for the C++ add-in and 0.67 µs for built-in arithmetic. The binary-UNO route costs nothing extra.
- **Threads:** calls arrived on more than one OS thread within one session, serialised by LibreOffice's global SolarMutex (some calls came on the thread serving the test script's remote request). The component must not assume one fixed thread.
- **Minimum interface surface that worked:**
  - add-in object: `XInterface` (`queryInterface`, `acquire`, `release`), `XTypeProvider` (`getTypes`, `getImplementationId`), `XAddIn` and `XLocalizable`, `XServiceName`, `XServiceInfo`, plus the function interface
  - factory: `XSingleComponentFactory::createInstanceWithContext`

  Calc also queried `XPropertySet`. Answering "not supported" was fine.
- **SDK header problems for C on Windows (LO 26.8):**
  - (1) `sal/types.h` supports only MSVC on Windows (`#error "unknown platform"` under MinGW). Workaround: `-DSAL_UNX`, which affects only the export/import macros, plus explicit `__declspec(dllexport)`.
  - (2) `typelib/typedescription.h` is no longer valid C: it has an `inline bool` function with an untagged enum parameter. Workaround: `stdbool.h` plus a typedef.
  - ⇒ For production, **vendor a small, audited binary-UNO ABI header** (about 10 structs and 10 function prototypes) instead of depending on the SDK headers. Check its layout against the SDK in CI.

## 10. Experiment 004: writing the `.rdb` type library from Julia: **works, byte-identical to unoidl-write**

Source: `experiments/004-rdb-writer/` (`UnoidlWriter.jl`, about 190 lines, pure Julia with no dependencies; `test_writer.jl`).

- Implements the "new" UNOIDL binary format from LibreOffice's `unoidl/README.md`, for the subset CallFromODS needs: interface types (bases plus methods with parameters) in nested modules.
- Layout follows `unoidl-write`: depth-first, children in sorted order (readers binary-search maps), every Idx-String de-duplicated by offset, root map at the end. The header is 16 bytes: magic `UNOIDL\xFF`, version 0, root-map offset, root-map size.
- **Byte-identical output.** Given the same banner, the bytes match `unoidl-write`'s for experiment 003's `XCTest_v1.idl` (419 bytes) and `XCTest_v2.idl` (510 bytes).
- **Independent read-back:** the SDK's `unoidl-read` correctly parses Julia-only files, including several interfaces across sibling and nested modules and `sequence< sequence< any > >` parameters.
- **End to end in LibreOffice:**
  - Experiment 003's C add-in was repackaged with a Julia-generated v3 type library and the **byte-identical DLL** (SHA-256 `eaf784c3…`).
  - Two functions existed only in Julia data, in no IDL file: `=DYNEPSILON(1;2;A7-40)` returned 1005, and `=DYNZETA("L";C1:D2;1;"z")` received the 2×2 range and the varargs correctly.
  - ⇒ **The SDK is not needed at run time or install time.** Julia can generate the whole extension: `.rdb`, `.components`, `.xcu`, `description.xml`, manifest and zip, around a prebuilt DLL from a JLL.
- Non-ASCII names are rejected, because UNOIDL names are US-ASCII. Julia function names therefore need a mapping to ASCII method names.

## 11. Still open in Phase 0

1. ~~Native C++ component~~ **Done** (section 8).
2. ~~Binary-UNO C component~~ **Done** (section 9). Follow-up: build it with BinaryBuilder's real toolchain, and for Linux x86_64 and macOS.
3. How often the Function Wizard calls functions (manual, in the UI).
4. Dynamic spill in the UI, as opposed to the API.
5. `unopkg add` while `soffice` is running.
6. `CalcAddIns.xcu` as an alternative to implementing `XAddIn`, and when Calc reads it.
7. Linux and macOS runs, including macOS library validation.
8. ~~Thread on which native calls arrive~~ **Done** (sections 8 and 9): calls are serialised by the SolarMutex but may arrive on different OS threads, and never on a guaranteed one.
9. ~~Producing the `.rdb` without `unoidl-write`~~ **Done** (section 10).

## Phase 0 interim verdict (13 Dec 2026)

**Go**, on Windows, for the **binary-UNO C route**: a thin C component (MinGW ABI, BinaryBuilder-compatible), with no link-time LibreOffice dependency, that serves a function set defined by a generated type library. It is as fast as the C++ route and removes both of the plan's top native-side risks (the Windows ABI, and the static function set). The C++ route stays as a proven fallback.
