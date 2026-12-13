# Phase 3 results: registration framework and errors

Date: 13 Dec 2026. Platform: Windows 11 x64, LibreOffice 26.8.3.1, Julia 1.13.4.
Tags as in the plan: **[F]** measured or observed here, **[C]** conclusion, **[S]** speculation.

## Verdict

Phase 3 is done on Windows. Every success criterion in the plan is met [F]:

| Criterion | Result |
|---|---|
| Registered functions are callable | `=JL.BIRTHDAY(23)`, `=JL("JL.birthday";23)` and 10 other cases give the expected values. |
| Unregistered names give a clear error | A function registered with LibreOffice but not exposed in the running session gives `#JULIA: ArgumentError: `JL.gone` isn't exposed in this Julia session. Run the code that exposes it (with @calc or expose_to_calc) again.` |
| Errors never crash LO | Method errors, thrown errors, missing arguments and unknown names all come back as `#JULIA: …` text. Too many arguments gives Calc's own Err:504. |
| Generated names survive a restart | Names are registered with LibreOffice closed, then work in a new LibreOffice session served by a different Julia session. |

- End-to-end harness: `experiments/007-phase3-registration/driver_registration.py`; the last run is in `out-run3.txt` (`RESULT: PASS`).
- Unit tests: 8,113 pass.
- `register_functions()` takes about 4 s. That covers building the `.rdb` and `.oxt` and running `unopkg add --force`.

## What a user does

```julia
using CallFromODS

"""
    birthday(people, days=365)

The probability that, in a group of people, at least two share a birthday.

# Arguments
- `people`: the number of people in the group.
- `days`: the number of days in the year.
"""
@calc broadcast=true function birthday(people::Int, days::Int=365) ... end

register_functions()   # once, with LibreOffice closed; again whenever the set of names changes
serve()                # every session
```

In Calc the function is then available as `=JL.BIRTHDAY(23)`. The Function Wizard shows the docstring's summary and argument descriptions. `=JL("JL.birthday"; 23)` works without registration, and `=JLLASTERROR()` shows the last error with its stack trace.

Changing a function's *body* needs only `include` again, or Revise. Running `register_functions()` again (and restarting LibreOffice) is needed only when names, or the number or names of arguments, change [F, by design: the add-in forwards every call to Julia by name].

## Design

- **Generated interface.** `register_functions` writes a UNOIDL `.rdb` from Julia. The interface `org.callfromods.XCallFromODS` has the four built-in methods (`jlEval`, `jlCall`, `jl`, `jlLastError`) plus one method per exposed function: `any jf<mangled>(XPropertySet, any p<mangled arg>...)`.
- **The DLL is not regenerated.** The C add-in forwards *any* method of that interface to Julia's `/invoke`, using the method's type description at run time. The method name says which function is meant. Julia does all the dispatch, coercion and error formatting.
- **Name mangling.** UNO identifiers are ASCII, so names are mangled:
  - letters and digits are kept;
  - `_` becomes `_0`, and `.` becomes `_1`;
  - any other character becomes `_x<hex>z`.

  For example, `JL.σ` becomes `jfJL_1_x3c3z`. The C side demangles to build the display name.
- **Function Wizard text comes from a table, not from `CalcAddIns.xcu`.**
  - Finding [F]: Calc ignores `CalcAddIns.xcu` for an add-in that implements `XAddIn`. The xcu was installed and was visible in the configuration, but Calc showed the answers from `XAddIn`.
  - So the `.oxt` now carries `callfromods.functions`, written by `functions_table()` in `src/extension.jl`. It has one record per function: method, display name, description, then a name and description for each argument. Records are separated by 0x1E and fields by 0x1F.
  - The add-in finds the file next to its own DLL (`GetModuleHandleExW` + `GetModuleFileNameW`; `dladdr` on POSIX) and reads it once.
- **Argument index [F].** Calc's `getDisplayArgumentName(f, k)` and `getArgumentDescription(f, k)` count the hidden `XPropertySet` parameter, so visible argument *i* is asked for as *k* = *i* + 1. The first run showed every name shifted by one; this is now fixed.
- **Optional arguments [F].** Trailing `any` parameters may be left out, and Calc passes void. `call_exposed` drops trailing empties beyond the method's required count, so Julia's default values apply (`=JL.BIRTHDAY(23)` uses `days=365`). A trailing `double` parameter cannot be left out (Err:504), which is why every generated parameter is `any`.
- **Coercion by declared type** (`src/core/coerce.jl`):
  - Float64 becomes an integer type only when exact; otherwise the result is a MethodError.
  - 0/1 becomes `Bool`.
  - A number becomes `Date` or `DateTime` through the document's NullDate.
  - Strings become `Symbol` or `Char`.
  - An empty value becomes `missing` or `nothing`.
  - Ranges are reshaped to `Vector` or `Matrix`.
  - A range given to a scalar parameter broadcasts when `broadcast=true`.
- **Shared-core candidates are separated** into the submodule `CallFromODS.SheetBridgeCore` (`src/core/`). It is stdlib-only and knows nothing about LibreOffice, UNO or HTTP; the host plugs in through `SheetHost` hooks. It holds the registry, docstring parsing, coercion and error formatting, adapted from CallFromExcel's `expose.jl` (provenance is noted in the file headers). It can be lifted into a separate package unchanged if PGS62 wants a shared core.

## Observations

- **Saved files store the programmatic name [F].** The `.ods` holds `of:=ORG.CALLFROMODS.CALLFROMODS.JFJL_1BIRTHDAY(23)`. Calc shows `JL.BIRTHDAY` when editing. So the implementation name and the mangling scheme are now a file-format commitment: changing either breaks saved documents. Opening such a file on a machine without the function registered gives `#NAME?` on recalculation [C].
- **Calc upper-cases display names, including non-ASCII ones [F].** `JL.σ` appears as `JL.Σ`, and both are accepted when typing.
- **Every generated argument shows as optional in the Function Wizard [F].** All parameters are `any`, and Calc marks trailing `any` parameters as optional. A required argument that is left out reaches Julia as `nothing`. That gives a MethodError such as `no method matching birthday(::Nothing)`, which is clear enough [C].
- **Too many arguments is refused by Calc (Err:504)** before the add-in is called [F].
- **The category is "Add-In"** (category 11) for every function. Per-function categories are possible later, but have not been tried [S].
- **`handle=true` and `volatile=true` are rejected for now.** They belong to Phase 4.

## Not yet verified

- Reopening the saved `.ods` in a fresh LibreOffice session. This is expected to work, because the programmatic name is stable [C].
- Behaviour while the Function Wizard is open: Calc evaluates the formula as you type, so side effects run (the risk is noted in the plan).
- Revise interaction (re-exposing after editing a function) has not been tried.
- Linux and macOS.

## Booleans and dates: why the type has to come from the Julia method

- UNO itself has `boolean` and `com.sun.star.util.Date`, but **Calc cells hold only doubles, strings and errors [F]**. TRUE is 1 with a Boolean number format, and a date is a day count with a date format. Formats are not passed to add-in functions: TRUE arrives as 1.0 (Phase 0), and a returned UNO `boolean` showed as 0 or 1.
- The information is therefore lost **at the Calc boundary, not on the wire**. The codec could carry Bool and Date tags, but there is nothing to fill them from on the way in, and Calc cannot display them on the way out.
- Disambiguation on input is done by the declared types of the Julia method. `f(x::Bool)` receives `true` from 1.0, and `f(d::Date)` receives a `Date` computed with the document's own NullDate.
- On output, returned `Bool` and `Date` values become numbers. The user formats the cell, or uses Calc's format inference [S]: for example `=DATE(1899;12;30)+JL.F()` takes on a date format, and `=JL.F()=1` gives a Boolean.
- Other options, deferred:
  - an `XCellRange` parameter, so the add-in could look up each cell's NumberFormat, at the cost of one UNO call per cell and only for references;
  - handles (Phase 4) for lossless Julia-to-Julia chaining.
- CallFromExcel has half of this problem [C, from its source]. Excel has a real Boolean cell type, so Booleans round-trip. Excel dates are plain doubles too, so the date ambiguity is the same; CallFromExcel's date tag serves VBA's `Date` type, not worksheet cells.
