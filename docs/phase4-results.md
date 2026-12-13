# Phase 4 results: handles and asynchronous functions

Date: 13 Dec 2026. Platform: Windows 11 x64, LibreOffice 26.8.3.1, Julia 1.13.4 (default threads: 1 default + 1 interactive).
Tags as in the plan: **[F]** measured or observed here, or read in LibreOffice's source; **[C]** conclusion; **[S]** speculation.

## Verdict

Handles and asynchronous functions work end to end on Windows. All 26 checks in `experiments/008-phase4-handles-async/driver_phase4.py` pass (`out-run5.txt`), and 8,157 unit tests pass.

| Plan criterion | Result |
|---|---|
| Handles chain across cells | `=JL.MAKEMODEL(2)` shows `jl:Model#1@Gwzq`, and `=JL.APPLY(E1;5)` gives 10. Changing E1's arguments gives a new handle, and F1 follows. |
| Memory stays bounded across 1000 recalculations | Giving one cell 1,000 different arguments left at most 5 handles alive at any sample (sweep threshold 5 for the test). That is 1.6 ms per call, sweeps included. |
| A 10-second Julia call does not freeze the UI in async mode | `=JL.SLOWDOUBLE(21)` (3 s) returns in 0.09 s and shows `#N/A`. Other Julia calls answer meanwhile, and the result arrives about 3 s later. Ten such cells take 0.00 s to enter. Checked through the API on a headless LibreOffice; the visible UI was not tested. |

Not done: a PrecompileTools workload (moved to Phase 5, where install-time latency is measured). Batching calls within a recalculation was not needed: profiling showed nothing to gain.

## What Calc does with `XVolatileResult` (from its source [F])

Read in `sc/source/core/tool/interpr4.cxx` (`ScInterpreter::ScExternal`), `addinlis.cxx` and `addincol.cxx` (`ScUnoAddInCall::SetResult`):

- A function declared to return `any` may return an object implementing `XVolatileResult` inside it. So the interface stays all-`any`, and asynchrony is a run-time decision of the add-in.
- Calc identifies a result **by object identity**:
  - for an object it has seen before, it uses the value that object's listener last received;
  - for a new object, it calls `addResultListener`, and the add-in must report the value at once (`modified`), otherwise the cell shows `#N/A`.
- `modified` takes the SolarMutex itself, so it may be called from any thread. It marks the cells that use the result dirty, and their recalculation **calls the function again**. Returning a new object at that point would start another computation, which would loop for ever.
- **`removeResultListener` is called only when the document closes** (`ScAddInListener::RemoveDocument`). It is also called at once for the Function Wizard's temporary listener. There is no per-cell release: Calc keeps every result object it has seen, with its last value, until the document closes.
- **The hidden first parameter is the document's model** (`ScModelObj`, `SetCallerFromObjectShell`), not a cell. So no API tells the add-in which cell is calling. This settles the Phase 0 open question: the add-in *can* identify the calling document, e.g. its URL via `XModel`, which a trusted-folders security model would need.

## Design

### Asynchronous functions (`@calc async=true`)

- The flag travels in the extension's function table (`callfromods.functions`, which gains a flags field). That is how the add-in knows to return at once. Changing `async` therefore needs `register_functions()` and a LibreOffice restart.
- The add-in keys result objects by the request: the function, the encoded arguments and the null date.
  - A new request creates an object, queues the call, and returns the object to Calc, which shows `#N/A`.
  - A request already pending returns the same object.
- **Worker threads** (default 4, `CALLFROMODS_ASYNC_THREADS`) each have their own connection to Julia (timeout `CALLFROMODS_ASYNC_TIMEOUT_MS`, default 1 hour). When an answer arrives, the worker stores it and calls `modified` on each listener, without holding any lock of its own.
- **Consumed on recall.** When the recalculation that `modified` causes asks for the result again, it gets the same object, and the entry leaves the table. A later recalculation (Ctrl+Shift+F9, or an input changing) then computes afresh. This matches Excel-DNA's async functions. The run confirmed the function was computed once, with no loop, and computed again after `calculateAll`.
- **Julia side.** The request carries `X-CallFromODS-Async: 1`. HTTP.jl handles requests on the interactive thread, and an async request runs on the default thread pool (`Threads.@spawn :default`), so calls Calc makes meanwhile are answered. The document's null date is now held per task, not globally, because requests can run at the same time.
- Errors and array results work as for ordinary functions.

### Handles (`@calc handle=true`)

- The format is CallFromExcel's, `jl:<label>#<id>@<session>`, with `handle_label` to customise the label. The store is in the shared core (`src/core/handles.jl`): host-neutral and locked.
- Handle text passed to any function (`JL.*`, `JL(...)`, `JLCALL`), alone or inside a range, is replaced by the object. A freed handle, or one from an earlier session, gives "`Handle … not found: it has been freed, or Julia has restarted since it was created. Recalculate the cell that made it.`"
- **Memoised by the call.** The memo key is the function name, the registry version, the null date and a SHA-256 of the request. While the arguments are unchanged, recalculating returns the same handle without calling the function again (the run confirmed it was built once). Re-exposing any function changes the registry version, so the next recalculation builds the objects again.
- **Mark and sweep.** Calc gives no per-cell release, so CallFromExcel's RTD-based lifetime is not available here.
  - Every request for a handle marks it: by its memo key, or by its text as an argument.
  - When Julia has `handle_sweep_threshold()` handles (default 1000), and at least twice as many as the last sweep left, its replies carry `X-CallFromODS-Sweep: 1`. `sweep_handles()` asks for a sweep by hand.
  - The add-in then starts a sweep thread. It tells Julia the sweep has begun, calls `calculateAll` on every document that has called the add-in, and tells Julia it has ended. Julia frees the handles that no formula asked for.
  - A closed document is noticed because its model stops reporting a NullDate (`calculateAll` on it silently does nothing [F]), and it is dropped.
- `async=true` and `handle=true` combine: the run checked `=JL.SLOWMODEL(4)` passed to `JL.APPLY`.

## Limitations and costs

- **A sweep is a hard recalculation** of every document that uses CallFromODS. It runs asynchronous functions again, and Calc's volatile functions (`RAND`, `NOW`). With the default threshold, that happens about once per 1,000 new handles, and less often as the number of live handles grows [C]. Raise `handle_sweep_threshold` if recalculating is expensive.
- **Calc keeps every async result object until the document closes [F, source].** Each asynchronous evaluation therefore leaves a small object, plus a copy of its last value, in Calc's listener list. Repeatedly recomputing a large asynchronous array result grows memory until the document is closed [C].
- **Concurrency.** An asynchronous function runs on another Julia thread at the same time as other calls, so it must lock any state it shares. With Julia started on one thread only (`-t 1,0`), async calls still return at once in Calc, but Julia computes them one after another, and other calls wait [C].
- At most `CALLFROMODS_ASYNC_THREADS` (4) asynchronous calls run at once; ten 3-second calls took 9.1 s [F].
- **The Function Wizard** evaluates as you type. An async function then starts computing, and its result is dropped when the wizard closes [C, source].
- **Saved files with handles** [C, untested]. A reopened document shows the cached handle text, whose object doesn't exist in the new session, so dependent cells give "not found" until the handle cells recalculate (Ctrl+Shift+F9). Cells with async functions recalculate on load, because Calc sets `ONLOAD_LENIENT` on them [F, source].

## Other changes

- **Linux/macOS build fix.** The connection result enum used `R_OK`, which `<unistd.h>` defines as a macro. It is now `RR_OK` etc. A Zig syntax check for `x86_64-linux-gnu` and `aarch64-macos` passes.
- The add-in's connection state is now a structure per thread: the main one for Calc's calls, plus one per worker and one for sweeps.
- `volatile=true` is rejected with an explanation: Calc add-in functions cannot be volatile.

## Files

- Julia: `src/core/handles.jl` (new); `src/server.jl` (`_call_named`, async run, `/sweep-begin` and `/sweep-end`, the sweep header); `src/expose.jl` (`HANDLES`, `sweep_handles`, `handle_sweep_threshold`); `src/codec.jl` (null date per task); `src/extension.jl` (flags in the function table).
- C: `native/callfromods.c`. New sections: "asynchronous functions" (`VRes`, `async_invoke`, `worker_main`) and "sweeps" (`add_model`, `recalc_document`, `sweep_main`).
- Harness: `experiments/008-phase4-handles-async/`.
