# Named worksheet functions for Calc: the host side of SheetBridgeCore's registry.
#
# A Julia function exposed with @calc or expose_to_calc can be called at once as
# =JL("JL.f"; args...) and, after register_functions() and a LibreOffice restart, as =JL.F(args...).
# The named function is a method of the add-in's UNO interface, generated into the extension's
# type library (UnoidlWriter): `any jf<mangled name>([in] XPropertySet, [in] any a1, ...)`. The
# native add-in forwards every method of the interface to Julia generically (/invoke), so it is
# never rebuilt for new functions.
#
# Provenance: adapted from CallFromExcel.jl src/expose.jl (https://github.com/PGS62/CallFromExcel.jl,
# MIT, (c) Philip Swannell): the @calc macro follows @excel (its option parsing is CallFromExcel's),
# expose_to_calc follows expose_to_excel, and the birthday example in @calc's docstring is
# CallFromExcel's. The registry itself is in core/registry.jl.

using .SheetBridgeCore: SheetBridgeCore, SheetHost, Registry, Exposed, expose!, exposed_list,
                        call_exposed, exposed_entry, methods_before, methods_now, def_signature,
                        expose_defined!, HandleStore, handle_label, store_handle!, memo_handle,
                        resolve_handles, sweep_wanted, sweep_begin!, sweep_end!, sweep_abort!, handle_count,
                        handle_list, entry_and_version, prepare_call, call_prepared, repl_name

struct CalcHost <: SheetHost end

const REGISTRY = Registry(CalcHost())

"The objects that handles in Calc refer to."
const HANDLES = HandleStore()

"""
    handle_count()

How many objects are kept for handles.
"""
SheetBridgeCore.handle_count() = handle_count(HANDLES)

"""
    handle_list()

The handles kept, oldest first, with the memory each object uses: a header row ("Handle",
"Bytes") and a row per handle.
"""
SheetBridgeCore.handle_list() = handle_list(HANDLES)

const _sweep_requested = Ref(false)

"""
    sweep_handles()

Free the objects of handles that no formula uses any more. Calc does not say when a cell stops
using a handle, so a sweep makes Calc recalculate every document that has called Julia (as
Ctrl+Shift+F9 does) and frees the handles that no formula asked for. It starts at the next call
from Calc, since only Calc can start a recalculation.

Sweeps also start by themselves once there are `handle_sweep_threshold()` handles and twice as
many as the last sweep left. Recalculating runs every formula again, including asynchronous
functions, so set a higher threshold if that is expensive.
"""
sweep_handles() = (_sweep_requested[] = true; nothing)

"""
    handle_sweep_threshold()
    handle_sweep_threshold(n)

The number of handles at which a sweep starts by itself (default 1000); see [`sweep_handles`](@ref).
"""
handle_sweep_threshold() = HANDLES.threshold
handle_sweep_threshold(n::Integer) = (n >= 1 || throw(ArgumentError("The threshold must be at least 1.")); HANDLES.threshold = n)

_want_sweep() = _sweep_requested[] || sweep_wanted(HANDLES)

# The add-in's own functions (methods of the interface with these names), which exposed names
# must not shadow.
const BUILTIN_FUNCTIONS = ("JLEVAL", "JLCALL", "JL", "JLERROR")

SheetBridgeCore.default_sheet_name(::CalcHost, julia_name::AbstractString) = "JL." * julia_name
SheetBridgeCore.description_limit(::CalcHost) = 2000

# The exposed function that =JL(name; ...) means: the one called `name` or, if there is none, the
# one with the default prefix, so that JL("f") finds JL.f. `name` itself if there is neither, for
# the error message.
function jl_name(name::AbstractString)
    haskey(REGISTRY, name) && return name
    prefixed = SheetBridgeCore.default_sheet_name(REGISTRY.host, name)
    haskey(REGISTRY, prefixed) ? prefixed : name
end

# Calc's rules for a function name: a letter or _ first, then letters, digits, _ and . (checked
# with dotted names in Phase 0). Like Excel, Calc reads A1-style names as cell references.
const CALC_NAME = r"^[\p{L}_][\p{L}\p{N}_.]*$"
const CELL_REFERENCE = r"^([A-Za-z]{1,3}[0-9]+|[RrCc]|[Rr][0-9]*[Cc][0-9]*|[Rr][0-9]+|[Cc][0-9]+)$"i

function SheetBridgeCore.check_sheet_name(::CalcHost, name::String, is_default::Bool, existing)
    how = is_default ? " Give a valid name with `name=`." : ""
    if length(name) > 255
        throw(ArgumentError("`$name` is too long for a Calc function name (more than 255 characters).$how"))
    elseif !occursin(CALC_NAME, name)
        throw(ArgumentError("`$name` isn't a valid Calc function name: it may contain only letters, digits, `_` and `.`, and must start with a letter or `_`.$how"))
    elseif occursin(CELL_REFERENCE, first(split(name, '.')))
        throw(ArgumentError("`$name` can't be a Calc function name: Calc would read it, or its part before the first `.`, as a cell reference."))
    elseif uppercase(name) in BUILTIN_FUNCTIONS
        throw(ArgumentError("`$name` is the name of one of CallFromCalc's own functions.$how"))
    end
    for other in existing
        other != name && lowercase(other) == lowercase(name) &&
            throw(ArgumentError("`$name` would replace `$other` in Calc, which ignores case in function names. Give a different name with `name=`."))
    end
end

const MAX_DAYS = 1e7    # numbers beyond this (about 27,000 years; also NaN) are not dates

# Calc-specific conversions, after SheetBridgeCore's generic ones: numbers to dates (counted
# from the document's null date), and Calc's empty cells inside ranges (which arrive as "") to
# missing or nothing where the argument allows them.
function SheetBridgeCore.coerce_value(::CalcHost, @nospecialize(T), x)
    if x isa Float64 && !(Float64 <: T)
        abs(x) <= MAX_DAYS || return x
        Date <: T && isinteger(x) && return _nulldate[] + Day(Int(x))
        DateTime <: T && return DateTime(_nulldate[]) + Millisecond(round(Int, x * 86_400_000))
    elseif x isa AbstractString && isempty(x)
        Missing <: T && return missing
        Nothing <: T && return nothing
    end
    x
end

"""
    expose_to_calc(f; name=nothing, nargs=nothing, method=nothing, description="",
                   argdescriptions=String[], broadcast=false, handle=false, async=false)
    expose_to_calc(fn_name::AbstractString; ...)

Make the Julia function `f` (or the one `fn_name` names, evaluated in `Main`) callable from
Calc as a worksheet function, by default named `JL.<its name>`:

- at once, as `=JL("f"; args...)` or `=JL("JL.f"; args...)`;
- as `=JL.F(args...)` after `CallFromCalc.register_functions()` and a LibreOffice restart.

Returns a sentence saying which method the Calc function follows: its argument names and
descriptions (from the docstring, as in CallFromExcel's `expose_to_excel`), and which
arguments are optional. Choose another method with `method=which(f, (types...))` or `nargs=n`.

Arguments are converted to the method's declared types where that is exact: a whole number for
an `Int`, 0 or 1 for a `Bool`, a number for a `Date` (from the document's null date), text for a
`Symbol`, a single cell for a `Vector`, a row or column for a `Vector`, empty cells in a range
for `missing`.

`broadcast=true` (or the argument names to broadcast) makes a function written for single
values work on ranges, as `f.(...)` would: arguments declared with an array type are passed
whole. Ranges broadcast together must fit together as in Julia's broadcasting.

`handle=true` keeps the result in Julia: the cell shows a handle, `jl:<label>#<id>@<session>`,
and functions given that cell receive the object (see [`handle_label`](@ref)). While the
arguments are unchanged, recalculating returns the same handle without calling the function
again. Handles no cell uses any more are freed by a sweep (see [`sweep_handles`](@ref)).

`async=true` computes the result in the background, so that Calc stays usable: the cell shows
`#N/A` until the result arrives. The function runs on another Julia thread (when Julia has
more than one, as it does by default from Julia 1.12) at the same time as other calls, so it
must not change state that other functions use without locking. Changes to `async` take effect
after `register_functions()` and a LibreOffice restart.
"""
expose_to_calc(f; kwargs...) = (_check_options(kwargs); expose!(REGISTRY, f; kwargs...))

function _check_options(kwargs)
    get(kwargs, :volatile, false) == true &&
        throw(ArgumentError("`volatile=true` is not supported by CallFromCalc: Calc add-in functions can't be volatile."))
end

"""
    @calc [name="..."] [description="..."] [argdescriptions=[...]] [broadcast=...] [handle=...] [async=...] function f(...) ... end

Define a function and expose it to Calc (see [`expose_to_calc`](@ref)), following the method
defined here. A docstring goes before `@calc`, as before the function.

```julia
\"\"\"
    birthday(people, days=365)

The probability that, in a group of people, at least two share a birthday.

# Arguments
- `people`: the number of people in the group.
- `days`: the number of days in the year.
\"\"\"
@calc broadcast=true function birthday(people::Int, days::Int=365)
    1 - prod((days - k) / days for k in 0:people-1)
end
```
"""
macro calc(exprs...)
    isempty(exprs) && throw(ArgumentError("@calc needs a function definition."))
    def = exprs[end]
    kw = map(exprs[1:end-1]) do o
        (o isa Expr && o.head === :(=) && o.args[1] in (:name, :description, :argdescriptions, :broadcast, :handle, :async)) ||
            throw(ArgumentError("@calc's options are name=..., description=..., argdescriptions=..., broadcast=..., handle=... and async=...; not `$o`."))
        Expr(:kw, o.args[1], esc(o.args[2]))
    end
    fname, argnames, nrequired = def_signature(def, "@calc")
    quote
        $methods_before[] = $methods_now($__module__, $(QuoteNode(fname)))
        Base.@__doc__ $(esc(def))
        $expose_defined!($REGISTRY, $(esc(fname)), $(string(fname)), $argnames, $nrequired; $(kw...))
    end
end

"""
    exposed_functions()

The functions exposed to Calc in this session: sheet name => the method it follows.
"""
exposed_functions() = [e.name => SheetBridgeCore.method_text(e.method) for e in exposed_list(REGISTRY)]

# ------------------------------------------------------------ UNO names

"""
    mangle(name)

A sheet name (letters of any script, digits, `_`, `.`) as an ASCII UNO identifier, reversibly:
ASCII letters and digits stay, `_` becomes `_0`, `.` becomes `_1`, any other character `_x` +
its hex code point + `z`. The native add-in reverses it (demangle in callfromcalc.c).
"""
function mangle(name::AbstractString)
    io = IOBuffer()
    for c in name
        if isascii(c) && (isletter(c) || isdigit(c))
            print(io, c)
        elseif c == '_'
            print(io, "_0")
        elseif c == '.'
            print(io, "_1")
        else
            print(io, "_x", string(UInt32(c), base=16), "z")
        end
    end
    String(take!(io))
end

function demangle(s::AbstractString)
    io = IOBuffer()
    i = firstindex(s)
    while i <= lastindex(s)
        c = s[i]
        if c == '_' && i < lastindex(s)
            d = s[i+1]
            if d == '0'
                print(io, '_'); i += 2; continue
            elseif d == '1'
                print(io, '.'); i += 2; continue
            elseif d == 'x'
                j = findnext('z', s, i + 2)
                j === nothing && throw(ArgumentError("bad mangled name $s"))
                print(io, Char(parse(UInt32, s[i+2:j-1], base=16)))
                i = j + 1
                continue
            end
        end
        print(io, c)
        i = nextind(s, i)
    end
    String(take!(io))
end

"The UNO method name of an exposed function."
method_name(e::Exposed) = "jf" * mangle(e.name)

"The sheet name of a generated method name (as `method_name`), or `nothing`."
sheet_name_of(method::AbstractString) = startswith(method, "jf") ? demangle(method[3:end]) : nothing
