# CallFromCalc.jl - call Julia from LibreOffice Calc

[![CI][ci-img]][ci-url]
[![stable][docs-stable-img]][docs-stable-url]
[![dev][docs-dev-img]][docs-dev-url]
[![License][license-img]](LICENSE)

[ci-img]: https://img.shields.io/github/actions/workflow/status/TimG1964/CallFromCalc.jl/CI.yml?branch=main&event=push&style=flat-square&logo=githubactions&logoColor=white&labelColor=475569&label=CI
[ci-url]: https://github.com/TimG1964/CallFromCalc.jl/actions/workflows/CI.yml?query=branch%3Amain
[docs-stable-img]: https://img.shields.io/badge/docs-stable-059669?style=flat-square&logo=gitbook&logoColor=white&labelColor=475569
[docs-stable-url]: https://timg1964.github.io/CallFromCalc.jl/stable/
[docs-dev-img]: https://img.shields.io/badge/docs-dev-D97706?style=flat-square&logo=gitbook&logoColor=white&labelColor=475569
[docs-dev-url]: https://timg1964.github.io/CallFromCalc.jl/dev/
[license-img]: https://img.shields.io/badge/license-MIT-0284C7?style=flat-square&logo=readme&logoColor=white&labelColor=475569

Call Julia from LibreOffice Calc worksheet formulas.

<a href="#no-click">
  <img src="images/demo.gif" alt="Calling Julia from Calc: eigenvalues with JLCALL, a Julia function made into the worksheet function JL.birthday with @calc, and 60 factorial in full, with the Julia REPL echoing each call" />
</a>

```julia
using CallFromCalc

"""
    birthday(people, days=365)

The probability that, in a group of people, at least two share a birthday.

# Arguments
- `people`: the number of people in the group.
- `days`: the number of days in the year.
"""
@calc broadcast=true function birthday(people::Int, days::Int=365)
    1 - prod((days - k) / days for k in 0:people-1)
end
```

In Calc, `=JL.BIRTHDAY(23)` then gives 0.507. The Function Wizard shows the docstring, and `=JL.BIRTHDAY(A1:A10)` broadcasts over a range.

CallFromCalc is independent of [CallFromExcel.jl](https://github.com/PGS62/CallFromExcel.jl), but follows its design and adapts parts of its code (MIT licence, © Philip Swannell; each adapted file says which parts). The birthday example is CallFromExcel's.

CallFromCalc is released under the MIT licence; see [LICENSE](LICENSE), which also carries CallFromExcel.jl's licence notice.

> **Status: early release (0.1.x).** The names that spreadsheets store for CallFromCalc's functions, and the extension's identifiers, are now fixed, so later versions will still open spreadsheets you save now. The Julia functions and their options may still change before 1.0.

## Requirements

- LibreOffice 7.6 or later, installed normally (on macOS, from libreoffice.org or Homebrew) or from Flathub. Snap and the Mac App Store edition (LibreOffice Vanilla) are sandboxed and not supported.
- Julia 1.10 or later.
- Platforms: Windows x86-64, Linux x86-64 (glibc) and macOS (Intel and Apple Silicon). These are Julia's Tier 1 platforms that LibreOffice is built for. CI tests each with a real LibreOffice, except Intel macOS: its add-in is built and released but no longer tested, as GitHub and Homebrew are dropping Intel Macs.

## Installation

```julia
using Pkg
Pkg.add("CallFromCalc")
```

Pkg downloads the compiled add-in for your platform (a GitHub release artifact holding only the library and its licence). Close LibreOffice and run:

```julia
using CallFromCalc
CallFromCalc.installme(startup="C:/path/to/myfunctions.jl")
```

`installme` finds LibreOffice, builds the extension for LibreOffice's own platform, and installs it with LibreOffice's `unopkg`.

`startup` is a file with your `@calc` definitions. When a worksheet function finds no Julia running, the add-in starts Julia in the active project. That Julia includes this file, serves Calc, and exits when LibreOffice does; Calc waits for it the first time. To start Julia yourself instead, use `CallFromCalc.installme(launch=false)` and run `serve()` in your Julia session. A Flatpak LibreOffice can't start programs outside its sandbox, so with it you always run `serve()` yourself.

`CallFromCalc.status()` reports what was found and what is installed. `CallFromCalc.uninstall()` removes the extension.

## Using it

| In Calc | Does |
|---|---|
| `=JLEVAL("1+1")` | Evaluates Julia code. |
| `=JLCALL("sum"; A1:B10)` | Calls a Julia function by name, or an expression such as `"x -> 2x"`. A trailing `.` (`"sqrt."`) broadcasts. |
| `=JL("birthday"; 23)` | Calls a function exposed with `@calc` or `expose_to_calc`, without registering it. |
| `=JL.BIRTHDAY(23)` | The same, under its own name, after `register_functions()`, which keeps the installed settings. |
| `=JLERROR()` | The last error, with its stack trace. |

- **Registering names.** `register_functions(startup=…)` adds each exposed function to Calc under its own name. Close LibreOffice first and restart it afterwards. You need to register again only when names or arguments change. A changed function body just needs `include`, or Revise.
- **Arguments** are converted to the types your method declares, where that is exact:
  - a whole number for an `Int`;
  - 0 or 1 for a `Bool`;
  - a date serial number for a `Date` (using the document's null date);
  - a range for a `Vector` or `Matrix`;
  - empty cells for `missing`.

  Calc itself has no Boolean or date values; they are numbers with a format.
- **Results:** numbers, text, `Bool`, `Date`, `missing`/`nothing` (empty), complex numbers (as Calc's `IM…` functions read them), and `CalcError` values (`ERR_NA`, …). Vectors, matrices, a `DataFrame` or other table, and dictionaries fill a range (as array formulas). From LibreOffice 27.2, dates, times and `Bool`s show as such; before that, as numbers. Any other value shows as its text. An error shows as `#JULIA: <message>`.
- **`handle=true`** keeps the result in Julia. The cell shows a handle such as `jl:Model#3@k3x9`, and functions given that cell receive the object.
  - Recalculating with the same arguments returns the same handle.
  - Calc never says when a cell stops using a handle, so unused handles are freed by an occasional *sweep*: a full recalculation of the documents that use CallFromCalc. See `sweep_handles` and `handle_sweep_threshold`.
- **`async=true`** computes in the background, so Calc stays usable. The cell shows `#N/A` until the result arrives.
  - Such functions run on another Julia thread, at the same time as other calls, so they must lock any state they share.
  - Changing `async` needs `register_functions()` and a restart.

## Security

A document that calls `JLEVAL` or `JLCALL` can run any Julia code when it recalculates. LibreOffice's macro security does not cover add-in functions. Treat documents that use CallFromCalc like code, and open them only from sources you trust.

- **Protected:** Julia listens only on 127.0.0.1 and answers only requests that carry the session token from its port file. That file is readable only by you on Linux and macOS, and it lives in your own temp folder on Windows. Requests from web pages are refused (the `Origin` and `Host` headers are checked). The add-in checks that it is talking to the Julia that wrote the port file.
- **Not protected:** what a document's formulas ask Julia to do. Calc doesn't recalculate on load by default, but any edit or F9 does.
- **To allow only your own functions:** `CallFromCalc.installme(adhoc=false)` turns off `JLEVAL` and `JLCALL` in the Julia that Calc starts, and `serve(adhoc=false)` does so in one you start yourself. No worksheet formula can turn them back on. A document can still call any function you have exposed, with any arguments, so take care what you expose.
- **To limit exposure:** with `CallFromCalc.installme(launch=false)`, Julia runs only when you start it. Prefer `@calc` functions over `JLEVAL` in documents you share.

## Settings

These are environment variables, read where LibreOffice runs:

| Variable | Meaning | Default |
|---|---|---|
| `CALLFROMCALC_COMMS_DIR` | Folder of Julia's port file | Set by `installme`; otherwise `<temp>/@CallFromCalc`, or `~/.cache/CallFromCalc` on Linux |
| `CALLFROMCALC_TIMEOUT_MS` | How long a call waits for Julia | 60000 |
| `CALLFROMCALC_CONNECT_TIMEOUT_MS` | How long to wait for a connection to Julia | 500 |
| `CALLFROMCALC_LAUNCH_TIMEOUT_MS` | How long the first call waits for Julia that the add-in starts | 120000 |
| `CALLFROMCALC_ASYNC_THREADS` | How many `async` calls run at once | 4 |
| `CALLFROMCALC_ASYNC_TIMEOUT_MS` | How long an `async` call may take | 3600000 |
| `CALLFROMCALC_LOG` | A log file for the add-in | none |

Julia started by the add-in writes its output to `julia.log` in the comms folder.

## How it works

- A small C add-in (`native/callfromcalc.c`) uses LibreOffice's binary-UNO C interface, so it involves no C++ ABI and no LibreOffice SDK at build time.
- It forwards every worksheet function to Julia over a local HTTP connection. The connection is authenticated by a session token in the port file.
- Julia decides what each function means.
- The extension's type library and function descriptions are generated in Julia, so registering new functions never rebuilds the add-in.

## Building the add-in

Releases of the compiled add-in are made by pushing a tag `addin-v<version>`: the "Release add-in" workflow builds it for every platform with [Zig](https://ziglang.org) 0.17 and publishes the artifacts, with an `Artifacts.toml` and `addin-source.sha256` to commit to the package. The tests check that `addin-source.sha256` matches `native/callfromcalc.c`, so a change to the add-in needs a new add-in release.

To work on the add-in, run `native/build.sh` (with Git Bash on Windows). A build in `native/out` takes precedence over the released one.
