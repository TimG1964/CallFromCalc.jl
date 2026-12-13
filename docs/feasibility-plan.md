# CallFromODS.jl: feasibility study and implementation plan

## Context

CallFromExcel.jl (PGS62) lets Excel cells call Julia. It works through an Excel-DNA (C#) add-in that talks over local HTTP to a Julia server. Users mark functions with `@excel` and call them as `=jl.f(...)`. The package supports dynamic arrays and object handles, and it installs with `Pkg.add` plus `installme()`.

The question is whether the same live-function model can work in LibreOffice Calc. The constraints are:
- a native UNO component, not Python, and preferably not Java
- dependencies that can be shipped as JLL artifacts
- support for Windows, Linux and macOS
- an install that fits normal Julia packaging

This document is a feasibility assessment and a phased plan. It contains no code.

**Evidence tags.** **[F]** is a fact: documented API or behaviour I am confident of. **[C]** is an informed conclusion from known architecture. **[S]** is speculation that needs prototyping.

**Assumptions.**
- (a) Facts about CallFromExcel.jl (v0.2.3) come from reading its GitHub source (`src/*.jl`, `dotnet-addin/…`). A reference clone now exists at `C:\Users\tim\OneDrive\Documents\Julia\CallFromExcel.jl-ref` (see the additional findings in section 3.1).
- (b) The target is LibreOffice 7.6 or later. Apache OpenOffice is out of scope.
- (c) The work is done by one developer who is strong in Julia, competent in C/C++ and new to UNO.

---

## 1. Executive summary

**Verdict: feasible.** I see no hard blocker. Three things decide the design, and each differs from Excel:

1. **Calc add-in functions are declared statically [F].** Each function is a method of a UNO interface defined in IDL and compiled into a type library (`.rdb`). Excel-DNA can register functions at run time; Calc cannot. You therefore cannot have per-user `=JL.MYFUNC()` names without regenerating type metadata and restarting LibreOffice. The first release should use a small, fixed set of generic entry points, such as `=JL("myfunc"; A1; B2)` and `=JLEVAL("1+1")`. First-class named functions should be a later, generated feature.
2. **The C++ ABI on Windows [F/C].** LibreOffice for Windows is built with MSVC, and its C++ UNO bridge (`msvc_win32_x86-64`) expects the MSVC C++ ABI. BinaryBuilder (and so Yggdrasil JLLs) builds Windows code with MinGW, which is not compatible with that ABI. A classic C++ component therefore cannot be built for Windows in Yggdrasil as it stands. There are two ways round this:
   - (i) Build with MSVC in CI and ship the result as a plain Julia artifact or a repackaged JLL.
   - (ii) **[F, Phase 0 experiment 003: confirmed on Windows x64]** Write the component in C against the *binary UNO* ABI. This means a `uno_Interface` with a `pDispatcher` function, declared in the `"uno"` environment. It avoids C++ ABI issues entirely, so it can be built in BinaryBuilder, and it also allows the function set to be dispatched dynamically. Phase 0 should spike this.
3. **No caller-cell context [C, verify].** As far as I know, Calc add-ins cannot find out which cell is calling them; Excel's `xlfCaller` has no equivalent.
   - CallFromExcel frees handles when Excel-DNA's RTD machinery reports that no formula uses them any more.
   - Calc's counterpart to RTD is `XVolatileResult`. ~~When no cell uses a result any more, Calc calls `removeResultListener` on it.~~ **Refuted in Phase 0** (`docs/phase0-findings.md` §6): Calc calls `removeResultListener` only when the document closes. The replacement design frees a document's handles when it closes, and otherwise uses mark-and-sweep over the document's formula cells. This is possible because the hidden argument turned out to be the document model.

**Recommended strategy:**
- A thin native component that only forwards calls; it knows nothing about Julia.
- First version: keep CallFromExcel's proven transport design, which reduces risk and maximises reuse:
  - HTTP POST to `127.0.0.1`
  - the `X-CallFromExcel-Token` style session token
  - a port file in the temp folder, keyed by the host PID
  - the same type-tagged text encoding (`encode.jl`/`decode.jl`)

  The native client is a minimal hand-written HTTP/1.1 POST over a persistent TCP connection.
- Production: move to length-prefixed frames over named pipes (Windows) or Unix domain sockets (Linux/macOS), with TCP kept as a fallback for Flatpak and Snap.
- A Julia package that assembles the `.oxt` from a native artifact plus generated XML, then installs it by running `unopkg`.

**Effort:** about 15 to 26 person-weeks to reach a cross-platform v1.0 (details in section 9).

---

## 2. Answers to the ten questions

1. **Can a native C++ UNO component add Calc worksheet functions?** Yes [F]. LibreOffice's own bundled add-ins are C++ UNO components that do exactly this:
   - Analysis: `scaddins/source/analysis`
   - DateFunc: `scaddins/source/datefunc`
   - Pricing: `scaddins/source/pricing`

   The Developer's Guide calls the mechanism "Spreadsheet Add-Ins": the service `com.sun.star.sheet.AddIn`.
2. **What is the minimum UNO surface?** See section 5.2. In short: `XAddIn` (which inherits `XLocalizable`), `XServiceName`, `XServiceInfo`, plus one IDL interface of your own that declares the functions. You also need the component factory entry point, a `.components` file, an `.rdb` type library and, in practice, `CalcAddIns.xcu`.
3. **Can it be packaged without Python?** Yes [F]. An `.oxt` is a zip file containing a manifest, a native shared library, an `.rdb` and `.xcu` files. Python is never involved.
4. **Can it be deployed with a Julia package plus a JLL artifact?** Yes, with caveats [C]:
   - Linux and macOS: a Yggdrasil JLL is realistic.
   - Windows: not through Yggdrasil as a classic C++ component, because of the ABI problem in section 1. Use an MSVC build published as a package artifact, or the binary-UNO C route ([S]).
   - The JLL carries the binary. Julia assembles and installs the extension.
5. **Is an `.oxt` still required?** Effectively yes [C]. The supported way to register a component, its types and its configuration with a user profile is the extension manager (`unopkg`). `unopkg` also accepts an unpacked extension folder [C, verify], which could avoid writing a zip file, but you still need the `.oxt` layout. Alternatives are poor:
   - Writing into the LibreOffice installation's `share/extensions` folder needs admin rights.
   - Bootstrap variables such as `URE_MORE_SERVICES` are fragile.
   - The legacy C "addin DLL" mechanism (`callform.cxx`) needs files in the install directory, uses 8-bit strings, is limited to about 16 arguments, is effectively undocumented, and may be removed.
6. **Can `.oxt` installation be automated?** Yes [F/C]. Run `unopkg add --force <path>` from an explicit `CallFromODS.install()`, mirroring `CallFromExcel.installme()`. Do not run it from `Pkg.build`. Two caveats:
   - LibreOffice should be closed, and the user profile must not be locked [C, verify behaviour while LO is running].
   - Finding `unopkg` takes platform-specific logic, and Flatpak and Snap need `flatpak run --command=unopkg …`.
7. **Is there a stable ABI and API?** Largely yes [F]:
   - Published UNO interfaces such as `XAddIn` are frozen.
   - The URE C/C++ ABI (`sal`, `cppu`, `cppuhelper`, with versioned symbols such as `UDK_3_0_0`) has stayed backward compatible for extensions since OOo 3.x. The one exception was a deliberate break in LO 4.0 that removed deprecated, unpublished API.
   - Build against the oldest LO SDK you support, and the extension will load in newer releases.
   - Risks: the compiler ABI on Windows, and new platforms such as Windows on ARM64 and macOS arm64, each of which needs its own binary.
8. **What are the major technical risks?** See section 10. The top five:
   - the static function set
   - the Windows ABI versus BinaryBuilder
   - the UI freezing during long Julia calls
   - object-handle lifetime when the caller cell is unknown
   - security: opening an `.ods` can cause Julia code to run
9. **Are there native open-source add-ins to learn from?** Yes [F]:
   - LibreOffice core `scaddins/` (Analysis, DateFunc, Pricing) is the best C++ reference.
   - SDK examples: `odk/examples/DevelopersGuide/Spreadsheet/ExampleAddIn.java` and `odk/examples/java/Spreadsheet/CalcAddins.java`. These are Java, but their IDL, XCU and `XVolatileResult` patterns are the canonical references.
   - The OpenOffice wiki pages "Calc/Add-In/Simple Calc Add-In" and "CompleteAddIn" (C++, dated).

   Third-party native C++ Calc add-ins are rare and old [C]. Expect to rely on `scaddins` and the LO sources.
10. **What is the most Julia-friendly strategy?** Make the native component a dumb forwarder with no Julia knowledge, and put all semantics in Julia. That covers registration, marshalling rules, error text, handles and the generation of the `.xcu`/`.rdb`/`.oxt` files. Ship the binary in an artifact, generate everything else from Julia at `install()` time, and start from CallFromExcel's proven HTTP and tagged-encoding protocol, evolving it into a versioned framed IPC protocol (section 7).

---

## 3. CallFromExcel.jl decomposition and reuse

### 3.1 What CallFromExcel actually contains [F, from source]

**A. Excel-specific: `dotnet-addin/` (C#, Excel-DNA, about 40 `.cs` files)**
- `JuliaFunctions.cs`:
  - Fixed functions: `JuliaLaunch`, `JuliaCall`, `JuliaCallNamedArgs`, `JuliaEval`, `JuliaSetVar`, `JuliaInclude`, `JuliaIsRunning`.
  - All are declared `IsThreadSafe=false`, so they run on Excel's main thread, as Calc functions will.
- `NamedFunctions.cs`: dynamic `jl.*` registration.
  - Asks Julia for `exposed_version()` and `exposed_functions()`.
  - Builds a forwarder lambda per function and registers it with `ExcelIntegration.RegisterLambdaExpressions`.
  - Re-registers only changed signatures.
  - Triggers a recalculation.
- `JuliaExeLocation.cs` / `JuliaLaunch.cs`: finds `julia.exe` (PATH, WindowsApps, `%LOCALAPPDATA%\Programs\Julia*`, WSL), writes `StartUp_<pid>.jl`, and launches Julia through `conhost`, with a 30-second timeout.
- `ErrorText`: shows failures as `#<message>!`. Excel error codes map to `ExcelError`.
- `installer/Install.ps1`:
  - Refuses to run while Excel is running.
  - Copies the prebuilt `.xll`/`.dll`/`.tlb` from `dist/`, which **are committed to the repo**, with a `source-hash.txt` check in tests. They are not shipped as artifacts or JLLs.
  - Writes HKCU `OPEN` keys and COM registration.
  - Writes `version.txt`.

**B. Transport: `src/comms.jl` (Julia), `JuliaPort.cs` / `JuliaHttpClient.cs` (C#)**
- HTTP.jl `HTTP.serve!("127.0.0.1", port)` with `POST /eval`, `/call` and `/callkw`, plus `/ping`.
- Ports from 2700 upward.
- A port file at `<temp>\@CallFromExcel\Port_<excelPID>.txt` with seven lines: port, session token, package version, project, WSL flag, Julia version, server token.
- Security:
  - POST only.
  - Requests carrying an `Origin` header are rejected.
  - The host must be loopback.
  - A constant-time check of the `X-CallFromExcel-Token` header.
  - A server token in the reply, which the client verifies.
- A watchdog stops Julia when the Excel PID exits.

**C. Julia execution: `src/expose.jl`, `encode.jl`, `decode.jl`, `handles.jl`, `CallFromExcel.jl`**
- `@excel` with options `name`, `description`, `argdescriptions`, `broadcast`, `handle` and `volatile`.
- `expose_to_excel`, and a registry `_exposed::Dict{String,Any}` with a version counter.
- Name validation: case-insensitive, rejects names that look like cell references, reserves the `Julia*` prefix.
- **A custom type-tagged text encoding** (not JSON):
  - `#`+hex for Float64, `£` for strings, `T`/`F` for booleans, `E` for empty, `!code` for errors
  - `V`/`L` for typed numeric arrays, `*` for general arrays, `R` for ranges, `H` for dictionaries, `O` for handles, `D`/`G` for dates and datetimes, `X` for a failed response
- `friendly_error`: the first two lines of the message, capped at 500 characters.
- `invokelatest` used throughout.
- Handles look like `jl:<label>#<id>@<session>`. They are freed by the add-in through Excel-DNA RTD "topic no longer used" notifications, or by `JuliaHandleRelease`.
- An exact version match is required between the add-in and `pkgversion`.

**Additional findings from the local clone** (`C:\Users\tim\OneDrive\Documents\Julia\CallFromExcel.jl-ref`, 13 Dec 2026):
- **Code size.** The Julia side is about 2,640 lines: `comms.jl` 966, `expose.jl` 683, `encode.jl` 447, `decode.jl` 307, `handles.jl` 157, the module file 80. `test/runtests.jl` is another 1,679 lines and is a valuable source of test cases to adapt.
- **The HTTP client is hand-written.** `JuliaHttpClient.cs` (443 lines) uses a raw `TcpClient`, a keep-alive connection pool, a 150 ms connect timeout and no read timeout. It does not use .NET's `HttpClient`. This supports the plan's minimal C HTTP client, and its logic is a direct template.
- **Handle lifetime uses Excel-DNA's `ExcelAsyncUtil.Observe`.** `JuliaHandles.cs` (402 lines) keys an RTD topic on the function name plus its arguments, and frees the Julia object when the topic disconnects. It also had to handle a recalculation loop caused by volatile arguments. That maps directly to `XVolatileResult` with add and remove of result listeners. Expect the same looping pitfalls in Calc.
- **Measured performance gives Phase 1–2 baselines** (from `CHANGELOG.md`):
  - `JuliaEval("1+1")`: 0.21 ms
  - `identity` on 100k doubles: 43 ms
  - `sort` on 1M doubles: 0.42 s
- **No LibreOffice plans** appear in `Enhancements.md`, `CHANGELOG.md` or the README.
- **The untrusted-workbook problem is already documented upstream** (`Enhancements.md`, "Untrusted workbooks can run Julia code"). The author rejected per-workbook dialogs. Trusted folders were sketched, using `xlfCaller` to identify the workbook.
  - Calc has no `xlfCaller`.
  - Whether the hidden `XPropertySet` argument can reveal the document URL is [S]; add it to the Phase 0 probes.
  - This is a good shared topic for contact point 1.

### 3.2 Reuse assessment

| Area | Unchanged | Adapted | Complete rewrite |
|---|---|---|---|
| A. Excel-specific | Concepts only: fixed generic functions plus named functions, the launch-from-sheet flow, the "close the host, then run the installer" rule, the exact-version-match policy. | `NamedFunctions.cs` logic: "query `exposed_functions()`, then generate registrations" becomes "query, then generate `CalcAddIns.xcu` + `.rdb` + `.oxt`, then `unopkg`, then restart". The Julia-discovery rules from `JuliaExeLocation.cs` are reimplemented cross-platform in C or, better, in Julia at `install()` time, written to a config file. | All the code: C# and Excel-DNA become a C/C++ UNO component; `Install.ps1` (HKCU, COM, Windows-only) becomes `unopkg`; RTD becomes `XVolatileResult`; there is no `xlfCaller` counterpart. |
| B. Transport | Port file and token scheme, the endpoint semantics (`eval`/`call`/`callkw`/`ping`), the watchdog idea (keyed on the `soffice` PID) and the request-hardening rules. All of this can be reused nearly verbatim. | `comms.jl` server: rename headers and paths, and replace the Excel PID with the LibreOffice PID. Later, a framed pipe or UDS server alongside HTTP. | The client side: a minimal HTTP/1.1 client in C (about 300 LOC) replaces `JuliaHttpClient.cs`. Note: the port file lives in `<temp>`, which Flatpak may not share with the host, so allow a configurable location. |
| C. Julia execution | `handles.jl` (about 90%); `friendly_error` and the `invokelatest` patterns; most of `expose.jl`'s registry and name validation (rules adjusted for Calc). | `encode.jl`/`decode.jl`, for Calc's semantics: input booleans never arrive (they are numbers); error inputs are probably never passed; Calc error codes differ from Excel's `!20xx` set; dates use the document's `NullDate` (Excel's 1900 system matches Calc's default after 1 March 1900); `broadcast` and `volatile` options are re-mapped. | Nothing major. |

**Reuse estimates** (medium confidence, based on the source):

| Dimension | Reuse | Basis |
|---|---|---|
| Concepts | about 85% | Everything except RTD and dynamic arrays maps across |
| Design | about 65% | Same three-layer split, launch and port-file model, and version policy. Registration and install differ. |
| Protocol | about 85% in v0.x, about 60% in production | Same encoding and endpoints at first. Production keeps the value encoding (or a binary version of it) but changes the framing. |
| Implementation, overall | about 35–45% | |
| Implementation, Julia side | about 60–70% | `comms.jl` about 50% (`installme` is rewritten); `encode`/`decode` about 70%; `expose` about 65%; `handles` about 90% |
| Implementation, native side | 0% | |

**Code reuse versus architectural reuse:**
- The architecture is already well suited, so reuse it fully.
- For the Julia code, there are two options:
  - (1) Copy and adapt it into CallFromODS. This is fast, and the packages stay independent, as you require.
  - (2) Later, extract a shared core package, e.g. "SpreadsheetBridgeCore.jl", holding the registry, the encoding and handles, with host-specific value hooks. That would need the upstream author's agreement.

  Start with (1), keep the copied files close to their originals with clear provenance (both packages are MIT licensed), and revisit (2) after v1.
- **One deliberate divergence:** the text encoding writes Float64 as 16 hex digits, which costs about 17 bytes per number. That is fine for v0.x. Phase 4 should add a binary fast path for large numeric arrays.

---

## 4. Target architecture

```
Calc formula interpreter (main thread)
  └─ CallFromODS UNO component (C or C++, ~1–2k LOC)
       • XAddIn/XServiceInfo/XServiceName/XLocalizable
       • function interface:  JL(fn; varargs), JLEVAL(expr), JLINFO(), JLHANDLE…
       • Any/sequence<sequence<any>>  →  CallFromExcel-style tagged encoding
       • persistent connection, timeout, reconnect, optional Julia auto-launch
  └─ transport: HTTP/TCP 127.0.0.1 + token + port file (v0.x, as CallFromExcel)
                → framed named pipe / UDS (+TCP fallback) (v1)
Julia server (CallFromODS.jl, Sockets stdlib)
  • decoding/encoding, registry (@calc / @ods macro), dispatch, error formatting
  • handle store, generated-wrapper tooling, install()/uninstall()/status()
User functions
```

Design rules:
- The component stays stateless apart from the connection.
- Every policy, including error strings, array shaping and handle formatting, lives in Julia.
- The wire format is versioned from the first day.

---

## 5. UNO analysis, for a Julia integration

### 5.1 Components [F]
- A UNO component is a shared library that exports `component_getFactory`. In the modern style, it instead uses constructor functions listed in a `.components` XML file.
- It exports `component_getImplementationEnvironment` (or the `…Ext` variant), which returns the environment name: `"mscx"` for 64-bit MSVC (`"msci"` is 32-bit; confirmed by `mscx_uno.dll` in Phase 0), `"gcc3"` for GCC/Clang, and `"uno"` for the binary C ABI.
- The URE uses a bridge to map between the component's environment and the process's own.
- Types (interfaces, structs) are not compiled into the component. They live in `.rdb` type libraries, built from `.idl` with `unoidl-write`, and loaded by the type manager. C++ headers for the types come from `cppumaker`.

### 5.2 The Calc add-in contract [F]
- **Service:** the implementation must list `com.sun.star.sheet.AddIn` in `XServiceInfo::getSupportedServiceNames`. Calc enumerates every implementation of that service.
- **`XAddIn`** (inherits `XLocalizable`) has these methods:
  - `getProgrammaticFuntionName` (sic: the typo is part of the frozen API)
  - `getDisplayFunctionName`
  - `getFunctionDescription`
  - `getDisplayArgumentName`
  - `getArgumentDescription`
  - `getProgrammaticCategoryName`
  - `getDisplayCategoryName`
- **`XServiceName`:** `getServiceName()` returns the add-in's service name.
- **Your function interface**, e.g. `org.julialang.callfromods.XJulia`, declares the functions. Calc discovers them through *introspection and core reflection* on the instantiated object, then calls them by reflection, on the main thread and synchronously [F/C].
- **Allowed parameter types:**
  - `long` (int32), `double`, `string` and `any`
  - `sequence<sequence<long|double|string|any>>`, which pass ranges by value
  - `com.sun.star.table.XCellRange`, which passes a range by reference
  - `com.sun.star.beans.XPropertySet` as a hidden first argument. Calc fills it with the document's properties (e.g. `NullDate`) and the user never sees it.
  - `sequence<any>` as the *last* parameter, which gives varargs. This is how `JL(fn; args…)` works.
- **Allowed return types:** `long`, `double`, `string`, `any`, 2-D sequences (array results), and `com.sun.star.sheet.XVolatileResult`. The last is the push or asynchronous result mechanism, roughly Calc's equivalent of RTD. It is the key to non-blocking calls later.
- **`CalcAddIns.xcu`**, the `/org.openoffice.Office.CalcAddIns/AddInInfo` configuration [F/C]. It supplies display names, descriptions, categories and compatibility names. With it, Calc can list functions without instantiating the component at startup; types are read on first use. In practice this XML defines the visible function catalogue, which matters for the dynamic-function strategy in section 5.4.
- **`XCompatibilityNames`** (optional): maps functions to names used by other applications on OOXML import. This creates an opportunity to open CallFromExcel workbooks in Calc ([S]; see section 11).

### 5.3 Registration mechanics [F/C]
`unopkg add` reads `META-INF/manifest.xml`, which lists entries of these media types:
- `application/vnd.sun.star.uno-components` for the `.components` file
- `application/vnd.sun.star.uno-typelibrary;type=RDB` for the `.rdb`
- `application/vnd.sun.star.configuration-data` for the `.xcu`

`unopkg` then copies the extension into the user profile (`user/uno_packages/cache`) and registers all three. `description.xml` holds the identifier, version, platform filter (e.g. `windows_x86_64`, `linux_x86_64`, `macosx_aarch64`) and minimal LO version. One `.oxt` can hold several platform binaries, listed in `description.xml` and the `.components` file, or you can build one `.oxt` per platform. Recommendation: generate one `.oxt` per machine at install time.

### 5.4 Dynamic functions: the central design question
- Excel-DNA registers `jl.myfunc` at run time. Calc's function catalogue comes from the `.xcu` file and the IDL interface, and is read at startup [C].
- **Route 1 (v1): generic entry points.** `JL(name; args…)`, `JLEVAL(expr)`, `JLCALLV` (volatile) and `JLINFO()`. These need no per-user generation and work immediately.
- **Route 2 (v2): generated named functions.** At `CallFromODS.register_functions()` time, Julia emits:
  - IDL-equivalent type data: either a Julia writer for the UNOIDL binary `.rdb` format [S, moderate effort] or the SDK's `unoidl-write`
  - a `.xcu` file listing `JL.MYFUNC` and other names, with descriptions taken from docstrings
  - a regenerated `.oxt`, followed by `unopkg add --force` and a LibreOffice restart

  The native code must then serve methods it was not compiled with. In classic C++ that is impossible, because methods need compiled vtables. With a **binary-UNO dispatcher** (`uno_Interface::pDispatcher` receives the method's type description at run time), one compiled library can serve any generated interface [F, Phase 0: confirmed with a byte-identical DLL serving methods added later]. Phase 0 must test this.
- **Route 3 [S, low priority]:** insert type providers at run time through the TypeDescriptionManager's `XSet`. This could avoid the restart for types, but Calc's add-in collection probably still caches the function list.

### 5.5 Type conversion (Calc ↔ UNO ↔ Julia)

| Calc value | Arrives in add-in (`any`) | Julia | Notes |
|---|---|---|---|
| Number | `double` | `Float64` | Dates and times are also doubles. Use the hidden `XPropertySet` `NullDate` to convert them (default 1899-12-30). [F] |
| Boolean | `double` 1.0/0.0 | `Float64` | **Calc has no boolean cell type [F].** TRUE is a number with a boolean format, so Julia cannot distinguish booleans on input [F, Phase 0]. **A returned UNO boolean shows as 0 for both true and false** [F, Phase 0], so the native side must convert booleans to 1.0/0.0. |
| Text | `string` (UTF-16 `OUString`) | `String` | Transcode UTF-16 to UTF-8 in C or in Julia. Doing it in Julia keeps the native side dumb. |
| Empty | Scalar reference: **`double` 0.0**. Inside a range: **`string` ""**. Omitted argument: `void`. [F, Phase 0] | `nothing` only for an omitted argument | An empty cell cannot be told apart from 0, or from `""` in ranges, unless an `XCellRange` parameter is used. |
| Error cell | **Not passed:** Calc returns the error without calling the add-in. A range containing an error gives Err:504. [F, Phase 0] | N/A | You cannot receive `#N/A` as a value. |
| Range | `sequence<sequence<any>>` (by value, row-major) | `Matrix{Any}` → narrowed to `Matrix{Float64}` when homogeneous | Large ranges are copied. `XCellRange` avoids the copy but costs one UNO call per access. |
| Result array | `sequence<sequence<any>>` | `AbstractMatrix`/`Vector` | An array formula fills its range. A plain formula entered through the API shows only the top-left value, with **no spill in LO 26.8** [F via API; UI not yet checked]. |
| Error result | `IllegalArgumentException` → Err:502; `NoConvergenceException` → Err:523; any other → #VALUE!; NaN or Inf result → #NUM!; `void` result → #N/A. [F, Phase 0] | N/A | Arbitrary error kinds cannot be returned. Policy: return the string `"#JULIA: <msg>"`, as CallFromExcel probably does, plus an optional error mode. |
| Integer `long` param | int32 | `Int32` | Avoid `long`. Use `any` or `double` everywhere. |

---

## 6. Native implementation choice: C++ versus C (binary UNO) versus Java

- **Classic C++ (cppumaker headers + cppuhelper `WeakImplHelper`)** [F]
  - Pros: best documented, matches `scaddins`, about 600–1000 LOC.
  - Cons: needs the MSVC ABI on Windows, so it cannot be built in BinaryBuilder for Windows. The function set is fixed at compile time.
- **C, binary UNO (`"uno"` environment)** [F, Phase 0: works with Zig in MinGW mode, about 5 µs per call, no link-time LibreOffice dependency]
  - Pros: only a C ABI, so it can be built in BinaryBuilder for every platform. Its only link dependencies are a few C exports of `sal3`/`cppu3` (`rtl_uString_*`, `uno_any_*`, `typelib_*`), which can even be resolved at run time with `dlsym`/`GetProcAddress`, so there are no import libraries. It supports a dynamic function set.
  - Cons: barely documented. You must hand-write `queryInterface`, refcounting and dispatch for `XInterface`, `XTypeProvider`, `XServiceInfo`, `XAddIn` and the function interface. Debugging is harder.
- **Java**
  - Pros: no native ABI issue at all.
  - Cons: LO must have a JRE configured (a common point of failure), the JVM has to start, and Java does not fit the JLL model. Java has **no compelling advantage** over the C route, so I recommend against it.
- **Recommendation:**
  - Phase 0 spikes both C++ and C.
  - **Phase 0 outcome: the C spike works, so adopt C**, for one build system (BinaryBuilder) and dynamic functions.
  - If it does not, use C++ built in GitHub Actions: MSVC for Windows, plus BinaryBuilder or native runners for the others.

  Either way, keep the native code about 1–2k LOC and free of policy.

**Build inputs [C].** BinaryBuilder has no LibreOffice SDK. Vendor the following into the source repo:
- the needed URE headers (MPL-2.0, compatible with an MIT package)
- the pre-generated `cppumaker` headers for the few `offapi` interfaces used, or nothing at all for the C route
- the `.rdb` file

Link to `libuno_sal`/`libuno_cppu` with stubs, or resolve them at run time.

---

## 7. Transport analysis

| | HTTP (localhost) | Named pipes (Win) | Unix domain sockets | Raw TCP localhost |
|---|---|---|---|---|
| Portability | All platforms | Windows only | Linux/macOS; also Windows 10+ AF_UNIX, but Julia's libuv uses named pipes on Windows | All platforms, including Flatpak/Snap sandboxes |
| Native complexity | Medium: an HTTP client, or LibCURL_jll | Low (Win32 API) | Low (POSIX) | Low (BSD sockets) |
| Julia complexity | Low (HTTP.jl), but a heavy dependency with latency and compile cost | Low: `Sockets.listen("\\\\.\\pipe\\x")` via libuv [F] | Low: `Sockets.listen(path)` [F] | Low: `Sockets.listen(ip"127.0.0.1", port)` |
| Per-call latency | About 100–500 µs plus parsing [C] | About 10–30 µs [C] | About 5–20 µs [C] | About 20–50 µs [C] |
| Debugging | Best: curl and logs | Poor | Moderate (socat) | Good (netcat, Wireshark loopback) |
| Security | Port reachable by any local user, so needs a token | OS ACLs | File permissions | Needs a token |
| Match with CallFromExcel | Highest | Low | Low | Medium (same semantics, different framing) |

**First implementation: HTTP on localhost, copying CallFromExcel's `comms.jl` design.**
- POST `/eval`, `/call` and `/callkw`, a session token header, and a port file.
- CallFromExcel's tagged text encoding.
- The native side is a minimal HTTP/1.1 keep-alive POST client written by hand on BSD or Winsock sockets (about 300 LOC, no libcurl).

Why HTTP first:
- The Julia server, the security model and the encoding already exist and are tested, which gives the highest reuse.
- It is easy to debug with `curl`.
- It works inside Flatpak, because it is TCP.
- The cost is latency: about 100–500 µs per call, mostly HTTP.jl handling and header parsing. That is acceptable for v0.x.

**Production: framed messages over local IPC.**
- Frames are `[u32 length][u8 version][u8 msgtype][payload]`, keeping the same value encoding, with a binary fast path for numeric arrays.
- They travel over a named pipe on Windows and a UDS on Linux/macOS, chosen automatically.
- TCP plus token remains the fallback for sandboxed LibreOffice.
- In Julia, `Sockets.listen(path)` gives both pipe kinds, so the Julia code is identical [F].
- The HTTP endpoint is kept, behind a setting, for debugging and as a compatibility fallback.

This also drops the heavy HTTP.jl dependency from the hot path.

---

## 8. Deployment analysis

**Pieces:**
- `CallFromODS.jl` (General registry)
- `CallFromODS_jll` holding the native library. Options:
  - (a) A Yggdrasil recipe, if the C route works or for Linux/macOS.
  - (b) If MSVC is required for Windows: a JLL-shaped artifact built in the package's own CI and referenced from `Artifacts.toml` as GitHub release tarballs. Yggdrasil repackaging of prebuilt binaries is possible but discouraged [C].
- Run-time assembly of the `.oxt` in Julia (`ZipFile.jl` or `p7zip_jll`): native library, `.rdb`, `.components`, `description.xml`, `manifest.xml`, and the generated `.xcu`.

- Precedent: CallFromExcel commits its prebuilt `.xll` to `dist/` and uses a source-hash test to check it is current.
  - That works for a single platform.
  - For roughly 5 platforms × several MB of binaries it bloats the git history, so prefer artifacts.
  - Committed binaries remain a valid stopgap for v0.x.

**Architecture mismatch [C, important].** Julia's artifact selection uses Julia's host platform, but the component must match *LibreOffice's* architecture. Examples where they differ: Julia on arm64 with LO on x86_64 under Rosetta, or on Windows ARM64. Mitigations:
- Ship a macOS universal2 dylib.
- Make the artifact lazy and select it by LibreOffice's detected platform, read from the `soffice` binary or `program/` folder.

**Platform specifics:**

| | Windows | Linux | macOS |
|---|---|---|---|
| Find LO | Registry `HKLM\SOFTWARE\LibreOffice\…`, `Program Files\LibreOffice\program\unopkg.com` | `PATH`, `/usr/lib/libreoffice/program`, `/opt/libreoffice*`, Flatpak `org.libreoffice.LibreOffice`, Snap | `/Applications/LibreOffice.app/Contents/MacOS/unopkg` |
| Install | `unopkg.com add --force` (user scope, no admin) | Same; Flatpak/Snap through their run wrappers, with a TCP-only transport | Same |
| Special risks | MSVC ABI; ARM64 LO builds | Sandboxed LO cannot see host sockets or paths; distro LO versions are old | Hardened runtime and library validation may refuse unsigned dylibs **[S, test first]**: LO probably allows them via the `disable-library-validation` entitlement. The Mac App Store "Vanilla" build is sandboxed. Notarisation of the dylib may be needed. |

**Versioning:**
- Keep three version numbers separate: the extension version (in `description.xml`), the protocol version (in the handshake), and the Julia package version.
- The handshake exchanges `{protocol_version, component_version}`.
- The Julia side refuses or warns on a mismatch and tells the user to run `CallFromODS.install()`.
- `[compat]` pins the JLL to a minor version.

**Updates:**
- `Pkg.update` brings a new JLL.
- `status()` detects that the installed `.oxt` is stale, using the handshake or the identifier and version reported by `unopkg list`.
- The user closes LibreOffice and runs `install()`, which is idempotent (`--force`).
- Never install as a side effect of `Pkg.build`.

**Julia launch:**
- v0: the user runs `CallFromODS.serve()` in a REPL. This is good for development and works with Revise.
- v1: the component launches Julia on first call, if a config file written by `install()` exists. The file names the Julia executable, the project and the startup file. This mirrors CallFromExcel's launch behaviour.

---

## 9. Phased plan

Efforts are for one developer, given as a range.

### Phase 0: feasibility validation (3–4 weeks, high complexity because the documentation is thin)
- **Deliverables:**
  - A C++ add-in built against the SDK, exposing `=JLTEST(x)` (returns x+1), installed through `unopkg` on Windows, Linux and macOS.
  - A spike of the binary-UNO C component in the `"uno"` environment, including a build in BinaryBuilder for Windows (MinGW) that loads in MSVC-built LibreOffice.
  - Probes of the behaviours in section 12.1.
  - An Architecture Decision Record covering C versus C++ and the transport choice.
  - First contact with the CallFromExcel author (section 13, contact point 1).
- **Risks:** stale SDK examples; opaque failures (functions silently missing, `#NAME?`); the macOS signing behaviour.
- **Success criteria:**
  - `=JLTEST(1)` returns 2 on all three operating systems.
  - Each [S] item in section 12.1 is resolved to [F].
  - There is a go/no-go on the C route.

### Phase 1: minimal end to end, `=JLEVAL("1+1")` (1–2 weeks, low to medium complexity)

> **Status (13 Dec 2026): done on Windows** [F]: see `phase1-results.md`. About 90 µs per call over 10k cells. The package is in `CallFromODS.jl/`.

- **Deliverables:**
  - The native minimal HTTP client, reading the port file and token.
  - A Julia `serve()` adapted from CallFromExcel `comms.jl`, with `/eval` and `/ping` only.
  - Strings and doubles only, in the tagged encoding.
  - A timeout, reconnection, and a native log file enabled by an environment variable.
- **Risks:** blocking the main thread; Julia not running, which must produce a clean error string rather than a hang.
- **Success criteria:**
  - The cell shows 2.
  - Killing Julia gives `#JULIA: not connected` within the timeout.
  - Round trip latency is under 1 ms, measured with a 10k-cell recalculation. CallFromExcel measures 0.21 ms. The production transport target is 100 µs or less.

### Phase 2: marshalling (2–3 weeks, medium complexity)

> **Status (13 Dec 2026): done on Windows** [F]: see `phase2-results.md`. Marshalling is complete. The add-in's own cost is 15–35 ms for a 1000×1000 round trip, but the end-to-end targets copied from CallFromExcel are not reachable, because Calc's own array formulas cost about 0.75 µs per cell. The wire format is now binary.

- **Deliverables:**
  - The tagged binary codec for numbers, strings, empties, 2-D arrays, booleans (output only) and dates (with the null date from the hidden `XPropertySet`).
  - Homogeneous array fast paths: contiguous f64 blocks with no per-cell tag.
  - Codec property tests with a Julia mock of the native encoder.
- **Risks:** UTF-16 surrogate handling; array-formula sizing behaviour; the boolean limitation confusing users.
- **Success criteria:**
  - Round trip of a 1000×1000 numeric range in under 100 ms.
  - Parity or better with CallFromExcel's published figures: `identity` on 100k doubles in 43 ms or less; `sort` on 1M doubles in 0.42 s or less.
  - Fuzzed codec tests pass.
  - A documented conversion table exists.

### Phase 3: registration framework and errors (2–4 weeks, medium complexity)
- **Deliverables:**
  - A `@calc`-style macro and registry; `=JL("name"; args…)` through varargs.
  - Argument coercion based on method signatures.
  - Error capture as `"#JULIA: …"` strings, plus a full stack trace retrievable with `=JLLASTERROR()`.
  - Function-wizard metadata taken from docstrings, in the `.xcu`.
  - Before starting this phase: the shared-core decision with the CallFromExcel author (section 13, contact point 2).
  - If Phase 0's C route succeeded: generated first-class names (`=JL.MYFUNC()`) through `register_functions()` and a restart.
- **Risks:** the function wizard evaluating formulas while the user types, which means side effects run; unexpected world-age and Revise interactions; name clashes and case-insensitivity.
- **Success criteria:**
  - Registered functions are callable.
  - Unregistered names give a clear error.
  - Errors never crash LO.
  - Generated names survive a restart.

> **Status (13 Dec 2026): done on Windows** [F]: see `phase3-results.md`. `@calc` plus `register_functions()` gives first-class `=JL.NAME()` functions, served by the unchanged C add-in. Function Wizard text comes from a table in the `.oxt`, because Calc ignores `CalcAddIns.xcu` for an `XAddIn` add-in. Shared-core candidates are in the submodule `SheetBridgeCore` (`src/core/`).

### Phase 4: handles, state and performance (3–5 weeks, high complexity)
- **Deliverables:**
  - The handle store, reusing `handles.jl` and its `jl:<label>#<id>@<session>` format.
  - Lifetime: ~~`XVolatileResult` `removeResultListener` per cell~~ refuted in Phase 0. Instead, free all of a document's handles when it closes, sweep using the document model (enumerate formula cells, keep the handles still referenced), and support explicit `JLRELEASE`.
  - Fallback policy if that fails: a generation-based sweep on full recalculation, plus explicit `JLRELEASE`.
  - `XVolatileResult` asynchronous calls: return immediately, then push the result. This gives a non-blocking UI and streaming.
  - Batching: coalesce calls during a recalculation pass if profiling shows a benefit.
  - A PrecompileTools workload.
- **Risks:**
  - The caller-cell gap makes handle garbage collection heuristic.
  - `XVolatileResult` requires a listener callback from a non-main thread into Calc, so you need a thread-safety design with marshalling through the main loop [C].
  - Recalculation-order surprises.
- **Success criteria:**
  - Handles chain across cells.
  - Memory stays bounded across 1000 recalculations.
  - A 10-second Julia call does not freeze the UI in async mode.

> **Status (13 Dec 2026): done on Windows** [F]: see `phase4-results.md`. Async functions return an `XVolatileResult` computed by worker threads. Handles are memoised by arguments and freed by mark and sweep (a `calculateAll` of every calling document), because Calc releases volatile results only when a document closes, so CallFromExcel's RTD-style lifetime is not available. The PrecompileTools workload moves to Phase 5.

### Phase 5: packaging and deployment (4–8 weeks, high complexity, mostly platform tedium)

> **Status (13 Dec 2026): done on Windows; Linux and macOS built but not run** [F]: see `phase5-results.md`. Four Tier 1 targets cross-compile with Zig. `install()`/`uninstall()`/`status()`, LibreOffice discovery (including Flatpak), auto-launch of Julia and a watchdog all pass the deploy test. Time to first call is about 0.7 s with PrecompileTools. HTTP/TCP is kept (named pipes deferred). The CI workflow and the Yggdrasil recipe are written but unrun; they wait for a GitHub repository and a LICENSE.
- **Deliverables:**
  - The JLL or artifact pipeline.
  - `install()`, `uninstall()` and `status()`, with LibreOffice discovery on all platforms, including Flatpak and Snap.
  - Production transport (named pipe or UDS, with TCP fallback).
  - Auto-launch of Julia.
  - A CI matrix running headless `soffice --headless` on the oldest and newest LO for each operating system, loading a test `.ods`, recalculating through a UNO script driven by `soffice` macro arguments (no Python), and comparing cells.
  - Documentation and a security model.
  - Announcement coordinated with the CallFromExcel author before General registration (section 13, contact point 3).
- **Risks:** macOS signing and notarisation; architecture mismatches; distro LO quirks; the cost of CI images that include LibreOffice.
- **Success criteria:**
  - `Pkg.add` + `install()` + restart LO works on a clean VM for each OS.
  - An upgrade path is tested.
  - CI is green across the matrix.

**Total: about 15–26 person-weeks.** Phases 0 and 5 carry most of the uncertainty.

---

## 10. Risk register

| Risk | Likelihood | Impact | Mitigation |
|---|---|---|---|
| Static function set reduces UX parity | Certain | Medium | Generic `JL()` now, generated names later |
| Windows MSVC ABI versus BinaryBuilder | Certain for C++ | Medium | Binary-UNO C, or an MSVC CI artifact |
| Main-thread blocking freezes LO | High | High | Timeouts, async via `XVolatileResult`, cancellation messages |
| **Security:** opening an `.ods` with `JLEVAL` runs arbitrary code; LO's macro security does not cover add-ins [C] | Medium | High | `JLEVAL` off by default; only registered functions callable; token-authenticated transport; optional per-document allow-list |
| No caller cell, so handle leaks | Medium | Medium | `XVolatileResult` listener-removal as an RTD equivalent; generation-based garbage collection; explicit release |
| Divergence from CallFromExcel if code is copied | Medium | Low | Record provenance; diff periodically against upstream; consider a shared core package after v1 |
| macOS library validation or sandbox | Medium | High (no Mac support) | Test in Phase 0; sign and notarise the dylib |
| Flatpak/Snap sandboxes | High on Linux | Medium | TCP fallback, documentation |
| Recalculation-on-load setting shows stale cached values | Certain | Low | Document it; recommend "Always recalculate" for such files |
| Files shared with non-users show `#NAME?` on recalculation | Certain | Low | Cached values persist; document |
| Sparse or stale UNO documentation | Certain | Medium (schedule) | Read LO sources (`sc/source/core/tool/addincol.cxx`, `scaddins/`) |
| Thread-group calculation interaction | Low | Low | Calc excludes external calls from threaded calculation [C] |

---

## 11. Open questions

1. **Unknowns that need prototyping (Phase 0 probes):**
   - Does a `"uno"`-environment C component load and dispatch on all three operating systems?
   - Are error-valued arguments passed to the add-in or short-circuited?
   - Is there any caller-cell or calling-context API?
   - Does the target LO spill array results dynamically?
   - What does a returned boolean look like?
   - How do `unopkg` and a running `soffice` interact?
   - Does macOS load an unsigned dylib from an extension?
   - Exactly when does Calc read the `.xcu` and introspect, and does it cache?
   - Is there a varargs limit?
   - Can the add-in identify the calling *document* (its URL), through the hidden `XPropertySet` or otherwise? This is needed for a trusted-folders security model.
   - Does `XVolatileResult` reproduce the recalculation loop that Excel-DNA's `Observe` shows with volatile arguments?
2. **Areas with thin documentation:** binary UNO and `uno_Interface` dispatch; the current `CalcAddIns.xcu` schema (names differ between sources); the modern `.components`/constructor registration for non-C++ environments; the UNOIDL `.rdb` binary format, which is documented only in the source.
3. **Harder than it looks:**
   - finding LibreOffice robustly on every platform and packaging variant
   - the architecture mismatch between Julia and LO
   - `XVolatileResult` thread safety
   - handle lifetime
   - CI with real LibreOffice
   - the function wizard calling functions with partial arguments
4. **Where the project could fail:**
   - The C route fails *and* MSVC artifacts are unacceptable for the JLL requirement. You would fall back to repackaged CI artifacts.
   - macOS refuses third-party native code in signed LO builds.
   - Main-thread blocking makes real workloads unusable, and the async route proves unstable.
5. **Future expansion:**
   - `XCompatibilityNames` to map CallFromExcel `jl.*` names when importing `.xlsx` into Calc (cross-application workbooks [S])
   - streaming or RTD-style live data via `XVolatileResult`
   - a shared "core" package used by both CallFromExcel and CallFromODS
   - LibreOffice Basic or UNO automation calls into Julia
   - document-event hooks (on load or save)
   - a Writer or Impress bridge using the same transport
   - in-process embedding of libjulia (rejected for now: signal-handler conflicts, and a crash would bring down the office suite)

---

## 12. Verification: how this plan is validated

0. **First execution step, once plan mode ends:**
   - Clone `https://github.com/PGS62/CallFromExcel.jl` into `C:\Users\tim\OneDrive\Documents\Julia\CallFromExcel.jl-ref`, for reference only, outside the CallFromODS tree.
   - Read the files not covered so far (`JuliaHandles.cs`, `JuliaHttpClient.cs`, `test/runtests.jl`).
   - Update the section 3 estimates.
1. **Phase 0 probe workbook (`probe.ods`).** One sheet per unknown in section 11.1. Each probe is a cell calling a diagnostic function, e.g. `=JLTEST_TYPEOF(A1)` returns the UNO type name of its argument. The expected outcome is written next to each probe. Run it on Windows, Linux and macOS with the oldest and newest supported LibreOffice. Record the results in the ADR and turn the [S] tags into [F].
2. **Automated end-to-end test (from Phase 1).** Julia starts `serve()`, then launches `soffice --headless` with a Basic macro embedded in a test `.ods` that forces recalculation and writes cell values to CSV. Julia asserts on the CSV. No Python is involved.
3. **Benchmarks:** latency per call over 10k cells; array throughput for 1000×1000; memory after 1000 recalculations.
4. **Clean-machine install tests** on each operating system before each release: `Pkg.add`, `install()`, restart, run `probe.ods`.

---

## 13. Contacting the CallFromExcel.jl developer (PGS62)

**Recommendation:** make light contact early, **after reading the cloned source and before Phase 1 starts copying `comms.jl`/`encode.jl`**. In the schedule, that is the end of week 1–2 of Phase 0. Then hold two further, planned contact points.

**Why early, not after v1** [C]:
- **Avoid duplicate work.** The author may already have LibreOffice plans. Check `Enhancements.md` and `CHANGELOG.md` in the clone first.
- **Design choices that are expensive to change later** affect both packages:
  - protocol and encoding compatibility
  - whether to keep the `jl.` naming convention and the handle format `jl:<label>#<id>@<session>`
  - whether a shared core package is wanted
- **Courtesy and provenance.** MIT licensing means no permission is legally needed to copy code [F]. Even so, announcing that you intend to adapt `comms.jl`, `encode.jl`, `decode.jl`, `expose.jl` and `handles.jl` builds goodwill and avoids awkward surprises at announcement time.
- **Don't contact before the source has been read:** the questions you send should be specific.
- **Don't wait until after Phase 1:** by then the copied code will already have diverged.

**Contact points:**

| When | Purpose | What to bring or ask |
|---|---|---|
| **1. End of Phase 0 reading, before Phase 1** | Introduce the project; check for overlap | A one-page summary of this plan. Ask: any LibreOffice plans? Any objection to adapting the Julia files with attribution? Is the encoding format expected to stay stable? Is it acceptable to reuse the `jl.` and `@excel`-style conventions, or should CallFromODS use distinct names (e.g. `@calc`, `JL.`) to avoid confusion? |
| **2. Before Phase 3 (registration framework)** | Decide on a shared core | Phase 0 results and the Phase 2 encoding adaptations. Propose, or decide against, extracting a shared package (registry, encoding, handles) with host-specific hooks. Ask about a joint naming policy and a compatibility story for opening a workbook in both Excel and Calc. |
| **3. Before General registry registration or a public announcement** | Coordinate the announcement | Ask for a cross-link in the READMEs, agree the wording of "inspired by/adapted from", and settle any outstanding naming. Optionally ask for a review of the adapted Julia code. |

**Channel:**
- Prefer a GitHub Discussion or issue on `PGS62/CallFromExcel.jl`. It is public, linkable and the author's own space.
- Alternatively reply in the CallFromExcel Discourse announcement thread.
- Avoid private email unless the author invites it.

**Contingency:** if there is no reply after about 2 weeks, carry on with the independent copy-and-adapt approach (section 3.2, option 1). Record provenance in file headers, and treat a shared core package as out of scope. Nothing in Phases 0–2 depends on a reply.

**Sources consulted:**
- [CallFromExcel.jl announcement](https://discourse.julialang.org/t/callfromexcel-jl-call-julia-from-excel-worksheets-and-vba/143614)
- [CallFromExcel.jl source](https://github.com/PGS62/CallFromExcel.jl): `src/comms.jl`, `encode.jl`, `decode.jl`, `expose.jl`, `handles.jl`, `dotnet-addin/installer/Install.ps1`, `CallFromExcel.AddIn/src/{JuliaFunctions,NamedFunctions,JuliaLaunch,JuliaPort,JuliaExeLocation}.cs`
- [OOo wiki: Simple Calc Add-In](https://wiki.openoffice.org/wiki/SimpleCalcAddIn)
- [OOo wiki: CompleteAddIn](https://wiki.openoffice.org/wiki/Calc/Add-In/CompleteAddIn)
- [Java-LO Calc Add-ins chapter](https://flywire.github.io/lo-p/47-Calc_Add-ins.html)
- [Ask LibreOffice: developing Calc add-ins](https://ask.libreoffice.org/t/how-to-use-develop-addins-in-calc/28138)
- [LibreOffice dev list, 2013: C++ add-in](https://listarchives.libreoffice.org/global/dev/2013/msg00378.html)
- LibreOffice core sources (`scaddins/`, `sc/source/core/tool/addincol.cxx`), from knowledge, not fetched in this session
