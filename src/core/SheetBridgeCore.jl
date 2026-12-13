"""
    SheetBridgeCore

The parts of CallFromODS that do not depend on the spreadsheet: candidates for a core package
shared with CallFromExcel.jl (plan §3.2 option 2, §13 contact point 2).

Rules for this folder, so that it can be lifted out as a package unchanged:
- depend only on Julia's standard library (here: Dates, Random);
- know nothing about LibreOffice, UNO, HTTP or the wire encoding;
- anything host-specific (name rules, the types a sheet passes, description limits, how to
  convert a sheet value to a declared argument type) goes through a `SheetHost` subtype that
  the host package defines (see `hosts.jl`).

Provenance: much of this is adapted from CallFromExcel.jl (MIT, (c) Philip Swannell),
`src/expose.jl` and `src/comms.jl`; each file says what it came from.
"""
module SheetBridgeCore

using Dates
using Random: RandomDevice, randstring

export SheetHost, Registry, Exposed, friendly_error, tokens_equal,
       expose!, exposed_entry, exposed_list, call_exposed, coerce_args,
       HandleStore, handle_label, store_handle!, memo_handle, lookup_handle, resolve_handles,
       is_handle_text, free_handle!, handle_count, handle_list, handle_clear!,
       sweep_wanted, sweep_begin!, sweep_end!, sweep_abort!

include("util.jl")
include("hosts.jl")
include("docstrings.jl")
include("registry.jl")
include("coerce.jl")
include("handles.jl")

end
