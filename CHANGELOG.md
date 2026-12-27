# Changelog

All notable changes to CallFromCalc.jl are recorded here.
The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the package uses [Semantic Versioning](https://semver.org/).

## [Unreleased]

LibreOffice 27.2 lets an add-in format its results, so dates from Julia now show as dates. Tested with its first release candidate.

After updating, close LibreOffice and run `CallFromCalc.installme()`, with the same options as before.

### Added

- **Dates, times, durations and Booleans show as such in LibreOffice 27.2 or later**: `=JLEVAL("today()")`, after `using Dates`, shows a date, where it showed a number such as 46383. This includes arrays, tables and asynchronous functions. A format you have given the cell is kept, and a `Day` or `Week` is still a number of days. In earlier versions of LibreOffice nothing changes.
- `test/e2e_formats.jl`, run in CI on every platform, checks what Calc shows for each of these.
- `test/e2e_spill.jl`, also run in CI, checks CallFromCalc's functions in formulas that spill, and inside `LAMBDA` with `MAP`, `BYROW`, `BYCOL`, `REDUCE`, `SCAN` and `MAKEARRAY`.
- The documentation covers LibreOffice 27.2's formulas that spill. Functions from extensions don't spill with Enter alone, but `=HSTACK(JLEVAL("1:10"))` does.

### Changed

- The compiled add-in has changed.

### Fixed

- If LibreOffice's `unopkg` hung while `installme`, `register_functions`, `uninstall` or `status` was using it, only its launcher was stopped after the time limit, and `unopkg.bin` was left running in the background. Both are now stopped.

## [0.1.0] - 2026-12-24

The first version for the General registry: install with `Pkg.add("CallFromCalc")`.

After updating, close LibreOffice and run `CallFromCalc.installme()` (the new name of `install`), with the same options as before, so that the extension and the package are the same version.

### Added

- `answer_again()` repeats the last call from Calc, for debugging. `display_results()` turns the echoing of calls in the REPL on or off, and `server_status()` describes the server. They match CallFromExcel.jl's.
- `last_question`, `last_answer` and `args_from_calc` are exported.
- If the extension and the Julia package are different versions, the message for a call that fails says so.
- A page of the documentation on the differences from CallFromExcel.jl, and benchmarks in `bench/`.
- `JL` accepts a function's name without the `JL.` prefix: `=JL("birthday"; 23)` calls `JL.birthday`, unless a function is exposed as exactly `birthday`. `=JL("JL.birthday"; 23)` still works.
- A TagBot workflow, to tag registered versions and make GitHub releases for them.

### Changed

- The names that spreadsheets store (`ORG.CALLFROMCALC.CALLFROMCALC.*`) and the extension's identifiers are now fixed, rather than provisional until 1.0.
- **Renamed to match CallFromExcel.jl**, without keeping the old names:
  - `CallFromCalc.install` is now `CallFromCalc.installme`;
  - `CallFromCalc.stop` is now `stop_server`, and is exported;
  - `serve(show_results=true)` is now `serve()` or `serve(true)`. Echoing calls in the REPL is on by default; `serve(false)` turns it off.
- `last_question` is an expression that repeats the call, also for your own worksheet functions; `args_from_calc` holds the arguments as the function received them; and after an error `last_answer` is the message sent to the cell. Asynchronous calls are no longer recorded.
- `register_functions()` keeps the `startup`, `launch` and `adhoc` settings last installed, unless you give new ones.
- Tables such as a `DataFrame` are encoded about 8 times faster.
- Julia started by Calc has threads for asynchronous functions on Julia 1.10 and 1.11 too (`--threads=auto,1`).
- The server's `/eval` and `/call` endpoints, which only the tests used, are gone.
- The compiled add-in has changed.

### Fixed

- **A cell could show another cell's result**, or a wrong error, when an asynchronous function ran at the same time as other calls.
- `register_functions()` without options dropped the startup file and turned `JLEVAL` and `JLCALL` back on after `adhoc=false`.
- A call passing more than about 8 million numbers (64 MiB) to Julia failed with HTTP.jl 2, saying that the connection to Julia failed.
- `Port.txt` was left behind when a Julia session that had served Calc exited.
- Cells holding the same asynchronous call computed it once for each cell, one after another. They now share one computation.
- Arguments: a single cell given to an argument such as `v::AbstractVector{T} where T<:Real`, and numbers for `x::T, v::Vector{T} where T<:Integer`, are converted. A number too large for the declared type gives a `MethodError`, as documented, not an `InexactError`.
- Exposing a function while other calls run is safe.
- Handle sweeps: documents after the first 64 are recalculated too, so the handles they show are no longer freed; and a sweep that fails no longer stops later ones.
- The add-in reports running out of memory in the cell, rather than crashing LibreOffice.

## [0.0.4] - 2026-12-21

The fourth pre-release. Not yet registered: install with
`Pkg.add(url="https://github.com/TimG1964/CallFromCalc.jl", rev="v0.0.4")`.
After updating, close LibreOffice and run `CallFromCalc.install()` again, with the same options as before, so that the extension and the package are the same version.

### Added

- `CallFromCalc.install(adhoc=false)` and `serve(adhoc=false)` turn off `JLEVAL` and `JLCALL`, which can run any Julia code, so that Calc can call only functions exposed with `@calc` or `expose_to_calc`. `install` sets it for the Julia that Calc starts, `serve` for one you start yourself. They stay on by default. The compiled add-in is unchanged.

### Changed

- **`JLLASTERROR` is renamed `JLERROR`**, which is easier to read. Spreadsheets saved with the old name need that formula entered again.
- `install`, `uninstall`, `status` and `stop` are no longer exported, as other packages may use such general names. Call them as `CallFromCalc.install()` and so on. `serve`, `register_functions` and the other exports are unchanged.

## [0.0.3] - 2026-12-17

The third pre-release. Not yet registered: install with
`Pkg.add(url="https://github.com/TimG1964/CallFromCalc.jl", rev="v0.0.3")`.
After updating, close LibreOffice and run `CallFromCalc.install()` again, with the same options as before, so that the extension and the package are the same version.

### Added

- A documentation site, built with Documenter from `docs/` and modelled on CallFromExcel.jl's, with animated demos. `docs/gifs/` holds the scripts that record them, with windows sized to suit the display's scaling.

### Changed

- More Julia results arrive in Calc in a form it can use, rather than as the text Julia's REPL shows:
  - complex numbers as text that Calc's `IMREAL`, `IMSUM` and so on read, such as `1-2i`, or as a number if the imaginary part is 0;
  - a `DataFrame`, or any other Tables.jl table, as a range with its column names in the first row;
  - a `Dict` or `NamedTuple` as two columns, and a vector of `Pair`s or of equal-length `Tuple`s as a row for each;
  - a `Set`, `keys(d)`, `values(d)`, `zip`, `enumerate`, `skipmissing` or a generator as the array `collect` gives;
  - a `Time`, and periods such as `Day` and `Hour`, as a number of days;
  - `@enum` values, `UUID`s, `VersionNumber`s and IP addresses as their plain text, and a `CategoricalValue` as the value it wraps;
  - a container inside an array as one line of text.
- As a result, a formula returning a table, `Dict` or other container needs to be an array formula (Ctrl+Shift+Enter). Entered with Enter alone, it shows only the first value, where it used to show the whole object as text. `string(x)` still gives text.
- Handles are unaffected: a function exposed with `handle=true` still returns a handle, whatever its result.
- Tables.jl and DataAPI.jl are new dependencies. The compiled add-in is the same as in 0.0.2.

### Fixed

- `install`, `uninstall` and `status` failed for a `profile` whose path contains a space or other character that a URL must escape.
- CI no longer fails on Linux when Microsoft's package server, which it doesn't need, refuses a request.

## [0.0.2] - 2026-12-14

The second pre-release. Not yet registered: install with
`Pkg.add(url="https://github.com/TimG1964/CallFromCalc.jl", rev="v0.0.2")`.

### Changed

- **Renamed from CallFromODS.jl to CallFromCalc.jl**: the functions run in LibreOffice Calc, whatever the file format. Everything carrying the name changes with it: the module, the repository (GitHub redirects the old URL), the extension (`org.callfromcalc.extension`) and the add-in's UNO names, so spreadsheets saved with 0.0.1 call `ORG.CALLFROMODS.CALLFROMODS.*` functions that no longer exist (re-enter those formulas); the `CALLFROMODS_*` environment variables (now `CALLFROMCALC_*`); the comms folder (`@CallFromCalc`, `~/.cache/CallFromCalc`); and the add-in files (`callfromcalc.uno.*`). Uninstall 0.0.1 first (`using CallFromODS; CallFromODS.uninstall()`), as the new extension has a different identifier. The package UUID is unchanged.
- The repository now holds only the package, at its root: install without `subdir`.
- CI no longer runs the Python end-to-end tests. It runs the unit tests, installs the extension into a fresh LibreOffice profile and checks `status()` and `uninstall()`, then runs the Julia end-to-end tests listed below.
- CI no longer tests on Intel macOS (GitHub is retiring its Intel Mac runners and Homebrew no longer supports them). The Intel Mac add-in is still built and released.

### Added

- The compiled add-in is published as GitHub release artifacts (tag `addin-v<version>`, built by the "Release add-in" workflow) and found through the package's `Artifacts.toml`, so installing no longer needs Zig. Each artifact holds only the library and its licence texts; a JLL will follow. A test checks that the released add-in was built from the current `native/callfromcalc.c`.
- `test/e2e_launch.jl`, run in CI on every platform: a headless LibreOffice converts a generated spreadsheet whose formulas call Julia, so the add-in has to start Julia; Julia must then stop once LibreOffice exits. It needs no Python or other tools.
- `test/e2e_flatpak.jl`, run in CI on Linux: Flathub's LibreOffice calls a Julia started by hand, with the released add-in.
- `test/e2e_sweep.jl`, run in CI on every platform: a Basic macro in a test profile drives Calc through two handle sweeps while the asynchronous workers are busy, then checks that the handle an asynchronous cell shows still works. It fails with the add-in from before the fix below.
- A Julia started by the add-in writes to `julia.log` when it starts serving and when it exits, with the exit code.

### Fixed

- Installing into a LibreOffice profile that LibreOffice had never started (a LibreOffice never opened, or a new Flatpak) did nothing: LibreOffice's first start rebuilds the profile and drops extensions that `unopkg` had registered in it, so the functions showed `#NAME?`. `install` now starts LibreOffice once, headless, to create the profile first.
- With a Flatpak LibreOffice, `install`, `uninstall` and `status` failed: `unopkg` is not on the sandbox's PATH. It is now run by its path in the Flatpak (`/app/libreoffice/program/unopkg` in Flathub's build).
- A sweep could free the handle shown by a cell of an `async=true, handle=true` function. The sweep recalculates that cell, but its request goes through the add-in's worker queue, and when the workers were busy it reached Julia only after the sweep had ended. Nothing then marked the handle as in use, unless another cell passed it to Julia. During a sweep, the add-in now sends Julia a quick synchronous `/touch` for such calls, which marks the handle without computing anything. Functions that return handles carry a new `h` flag in the add-in's function table.
- Handle session tags were fixed when the package was precompiled, so they were the same in every Julia. A handle left in a cell from an earlier Julia could then name a different object instead of being reported as gone. Each Julia now gets its own tag.
- On Linux, the watchdog could miss LibreOffice's exit: `kill(pid, 0)` also succeeds for a process that has exited but not yet been reaped (a zombie). It now checks `/proc` for that.
- `install`, `uninstall` and `status` no longer wait forever when LibreOffice's `unopkg` blocks, as it can on Linux and macOS while LibreOffice is using the profile. Each `unopkg` call now has a time limit.

### Known limitations

- The Mac App Store edition of LibreOffice (LibreOffice Vanilla) is sandboxed and not supported. LibreOffice's own signed and notarized macOS build loads the unsigned add-in: CI installs it on both kinds of Mac (Homebrew's cask is that build).
- There is no `CallFromCalc_jll` yet: the add-in comes from GitHub release artifacts. Until the package is registered, Pkg reports a "Failure" downloading each one from the Julia package server before it fetches it from GitHub.
- Released add-ins cover the Tier 1 platforms only. For ARM Windows or ARM Linux, build one with `native/build.sh`.
- With Flatpak LibreOffice, Julia must be started by hand (`serve()`). Snap is not supported.
- Any document that uses `JLEVAL` or `JLCALL` can run arbitrary Julia code; see the README's Security section.
- Not yet in the General registry.

## [0.0.1] - 2026-12-13

The first pre-release. Not yet registered: install with
`Pkg.add(url="https://github.com/TimG1964/CallFromODS.jl")`.

Until 1.0, names stored in documents may change, so a document saved now might need its formulas re-entering later. That covers the add-in's implementation name and the function-name mangling.

### Added

- **Worksheet functions**:
  - `JLEVAL`, `JLCALL` (with `.` for broadcasting), `JL` and `JLLASTERROR`.
  - `@calc` and `expose_to_calc` expose Julia functions.
  - `register_functions()` gives them their own names (`=JL.NAME(...)`), with Function Wizard text taken from their docstrings.
- **Value conversion**:
  - Numbers, text, empty cells, ranges as vectors and matrices, and array results.
  - Dates use the document's null date.
  - Booleans and `CalcError` values (`ERR_NA`, …) can be returned.
  - Arguments are converted to a method's declared types when the conversion is exact.
- **`handle=true`** keeps results in Julia as handles such as `jl:Model#3@k3x9`. They are memoised by argument and freed by an automatic sweep (`sweep_handles`, `handle_sweep_threshold`).
- **`async=true`** computes in the background through `XVolatileResult`, so Calc is not blocked.
- **Native add-in**: plain C against LibreOffice's binary-UNO interface. It is built with Zig from vendored LibreOffice headers for Julia's Tier 1 platforms (Windows x86-64, Linux x86-64, macOS x86-64 and aarch64). One library serves any set of registered functions.
- **Extension built in Julia**: the `.oxt` and its UNOIDL type library are generated in Julia, with no SDK, zip tool or Python.
- **Installing**:
  - `install`, `uninstall` and `status`.
  - LibreOffice is found on each platform, including Flatpak, and its own architecture is detected.
- **Automatic start**:
  - Julia starts on the first worksheet call, with the user's startup file.
  - A watchdog stops Julia when LibreOffice exits.
- **Security**:
  - The server listens on loopback only and needs the session token from the port file.
  - It refuses `Origin` headers and checks the `Host` header and the server token.
  - On Linux and macOS, the port file is readable by its owner only.
- **Faster start-up**: a PrecompileTools workload.

### Known limitations

- Only Windows has been tested with a real LibreOffice. Linux and macOS are cross-compiled; CI for them is being brought up. (Since resolved: CI now runs a real LibreOffice on all four.)
- There is no `CallFromODS_jll` yet, so the native add-in must be built locally with Zig (`native/build.sh`). (Since resolved: the add-in is now downloaded from GitHub release artifacts.)
- With Flatpak LibreOffice, Julia must be started by hand (`serve()`). Snap is not supported.
- Any document that uses `JLEVAL` or `JLCALL` can run arbitrary Julia code; see the README's Security section.

[Unreleased]: https://github.com/TimG1964/CallFromCalc.jl/compare/v0.1.0...HEAD
[0.1.0]: https://github.com/TimG1964/CallFromCalc.jl/compare/v0.0.4...v0.1.0
[0.0.4]: https://github.com/TimG1964/CallFromCalc.jl/compare/v0.0.3...v0.0.4
[0.0.3]: https://github.com/TimG1964/CallFromCalc.jl/compare/v0.0.2...v0.0.3
[0.0.2]: https://github.com/TimG1964/CallFromCalc.jl/compare/v0.0.1...v0.0.2
[0.0.1]: https://github.com/TimG1964/CallFromCalc.jl/releases/tag/v0.0.1
