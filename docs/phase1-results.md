# Phase 1 results: `=JLEVAL("1+1")` end to end

Date: 13 Dec 2026. Platform: Windows 11 x64, LibreOffice 26.8.3.1, Julia 1.13.4, HTTP.jl 2.17.1, Zig 0.17.1.
Tags as in the plan: **[F]** measured or observed here, **[C]** conclusion.

## Verdict

All three Phase 1 success criteria are met on Windows [F]:

| Criterion | Result |
|---|---|
| The cell shows 2 | `=JLEVAL("1+1")` shows 2 |
| Killing Julia gives "#JULIA: not connected" within the timeout | Shows `#JULIA: not connected (Julia is not answering; run serve() again)` after one 0.5 s connect timeout per recalculation; later cells fail immediately (see below). After a restart of Julia (new port and tokens), the cells work again without restarting LibreOffice. |
| Round trip under 1 ms per call over 10k cells (CallFromExcel: 0.21 ms) | 85–100 µs per cell (`calculateAll` over 10,000 distinct `=JLEVAL("1+<i>")` cells, best of 3, three runs) |

## What was built

The package is now in `CallFromODS.jl/`:

- **`src/server.jl`**: `serve()` and `stop()`, adapted from CallFromExcel's `comms.jl`. It provides:
  - HTTP.jl on 127.0.0.1 from port 2800, with `POST /eval` and `/ping`.
  - Session and server tokens, and the same request checks: POST only, no `Origin`, loopback `Host`, constant-time token comparison.
  - `friendly_error`, and `invokelatest` around evaluation.
  - A port file, `Port.txt`, written atomically to `CALLFROMODS_COMMS_DIR` or `<tempdir>/@CallFromODS`. It holds one item per line: port, session token, package version, server token.
- **`src/encode.jl`** (replaced in Phase 2 by the binary `codec.jl`): a subset of CallFromExcel's tagged encoding:
  - `#` + hex for Float64; every Real is sent as Float64, because Calc has one number type.
  - `£` for strings, `T`/`F` for booleans, `E` for empty, `X` for a failure.
  - `!NA` / `!NUM` replace Excel's `!20xx` error codes.
  - Anything else is shown as text, as in REPL `show`.
- **`src/extension.jl`**: builds and installs the `.oxt` with no SDK, zip tool or Python:
  - generates the `.rdb` (with `UnoidlWriter`, moved from experiment 004), the `.components` file, `description.xml` and the manifest
  - zips them with a small store-only zip writer
  - `install(; profile)` runs `unopkg add --force`
- **`native/callfromods.c`** (about 900 lines): the binary-UNO add-in from experiment 003. The add-in plumbing is unchanged; added to it:
  - Generic UTF-16 ↔ UTF-8 conversion, with surrogates handled.
  - A hand-written HTTP/1.1 keep-alive client over Winsock or BSD sockets (the POSIX path is written but untested):
    - `TCP_NODELAY`
    - a non-blocking connect with timeout (`CALLFROMODS_CONNECT_TIMEOUT_MS`, default 500)
    - a reply timeout (`CALLFROMODS_TIMEOUT_MS`, default 60000)
    - a check of the server token on every reply
    - one retry on a fresh connection when a kept-alive connection turns out to be dead
    - a lock around the connection
  - Logging, enabled by `CALLFROMODS_LOG`.
  - Builds with `native/build.sh` (Zig, `-lws2_32`) and imports only KERNEL32, WS2_32 and the UCRT.
- **`test/runtests.jl`**: 35 tests for encoding, zip (CRC check value), type library, the server round trip and refused requests. All pass.
- **`experiments/005-phase1-jleval/driver_jleval.py`**: the test-only end-to-end harness, using LibreOffice's Python.

## Observations [F]

- **Values:** the harness checked 16 cases twice, before and after a Julia restart. All pass:
  - Numbers arrive exactly, e.g. `0.1+0.2` = 0.30000000000000004.
  - Strings, including é, 世界 and 😀 (a non-BMP character, so a surrogate pair), come through unchanged.
  - `true` shows 1; `nothing` shows an empty string.
  - `1/0` shows #NUM! and `NaN` shows #N/A.
  - A Julia error shows `#JULIA: DomainError with -1.0: … Julia REPL has more details and stacktrace`.
  - State persists between calls (`cfo_x = 41`, then `cfo_x + 1` = 42).
  - A method defined in one call is callable in the next (world age).
- **Arrays** are shown as their REPL text for now (`2-element Vector{Int64}: …`); returning them as arrays is Phase 2.
- **Fail-fast when Julia is gone:** after a failed connect, the add-in fails immediately for 2 s unless the port file changes. Without this, every cell would wait for the connect timeout: 10k cells × 0.5 s. The second recalculation after the kill took 0.001 s.
- **Reconnect** happens automatically when Julia restarts, because the new port file is read when the old connection fails (seen in `native.log`).
- **The first call after Julia starts** takes about 1.4 s, all of it Julia compiling `eval` paths. `warm_up` covers only `/ping`. Phase 5 should add a PrecompileTools workload.
- **Latency** is about 0.09 ms per call, against CallFromExcel's 0.21 ms (a different machine and host, so only indicative). The pure add-in overhead measured in Phase 0 was about 5 µs, so about 85 µs is HTTP plus Julia `parse`/`eval`. Identical and distinct expressions cost the same: Calc does not cache identical add-in calls.

## Decisions taken, provisional

- **Implementation and interface names:**
  - Implementation name: `org.callfromods.CallFromODS`; interface: `org.callfromods.XCallFromODS`.
  - ODF stores calls as `ORG.CALLFROMODS.CALLFROMODS.JLEVAL`, so these names are frozen once files exist in the wild.
  - The `org.julialang` prefix was avoided so as not to imply JuliaLang endorsement.
  - Confirm the names before v1.0.
- **One port file per user** (`Port.txt`), not one per LibreOffice process: in Phase 1, Julia is started by the user and does not know LibreOffice's PID. Revisit when the add-in launches Julia (Phase 5).
- **Errors are returned as strings** (`#JULIA: …`), as the plan proposed. Julia `NaN` becomes #N/A and `Inf` becomes #NUM!.

## Not yet done

- Linux and macOS builds (the POSIX socket path is written but has not been compiled).
- The function wizard and UI checks.
- Calling registered functions (`JL("f"; args…)`, `/call`): Phase 3.
- Arrays and dates: Phase 2.
- Contact with the CallFromExcel author (plan §13, contact point 1), which the plan scheduled before Phase 1: still to do. The adapted files carry provenance headers.
