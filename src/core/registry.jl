# The registry of Julia functions exposed as named worksheet functions.
#
# Provenance: adapted from CallFromExcel.jl src/expose.jl (MIT, (c) Philip Swannell):
# _expose_chosen, _expose, _pick_method, _method_score, _reachable, _method_text, _nrequired,
# _declared_types, _def_signature, _expose_defined, _exposed_args, _check_broadcast_result,
# _check_shapes and _repl_name. Differences: the registry is an object holding its host
# (SheetHost) instead of module globals; names are compared case-insensitively by key; Excel's
# name rules and types moved to the host; arguments are coerced to the method's declared types
# (coerce.jl); trailing omitted arguments are dropped; `async` added (hosts that can compute a
# result in the background); volatile= is recorded but not acted on by CallFromCalc.

"""
    Exposed

One exposed function: the Julia function `f`, the method its sheet function follows, its sheet
`name`, descriptions (shortened to the host's limit, and in full), argument names, how many
arguments are required, which arguments broadcast, the declared argument types, and whether it
returns a handle, is volatile, or is computed asynchronously.
"""
struct Exposed
    f::Any
    julia::String
    name::String
    method::Method
    description::String
    fulldescription::String
    argnames::Vector{String}
    argdescriptions::Vector{String}
    fullargdescriptions::Vector{String}
    nrequired::Int
    bcast::Vector{Bool}
    argtypes::Vector{Any}
    handle::Bool
    volatile::Bool
    async::Bool
end

"""
    Registry(host)

The functions exposed to one host's sheets. `version` counts changes, so a host can tell when
to register its functions again. Hosts may call functions on several threads while another call
exposes one, so `lock` guards the other fields.
"""
mutable struct Registry{H<:SheetHost}
    host::H
    entries::Dict{String,Exposed}   # lowercase(name) => entry
    version::Int
    lock::ReentrantLock
end
Registry(host::SheetHost) = Registry(host, Dict{String,Exposed}(), 0, ReentrantLock())

Base.isempty(r::Registry) = length(r) == 0
Base.length(r::Registry) = @lock r.lock length(r.entries)
Base.haskey(r::Registry, name::AbstractString) = @lock r.lock haskey(r.entries, lowercase(name))
Base.empty!(r::Registry) = @lock r.lock (empty!(r.entries); r.version += 1; r)

"The exposed functions, sorted by sheet name."
exposed_list(r::Registry) = sort!(@lock(r.lock, collect(values(r.entries))); by=e -> lowercase(e.name))

"The function exposed as `name` and the registry's version, read together."
function entry_and_version(r::Registry, name::AbstractString)
    e, version = @lock r.lock (get(r.entries, lowercase(name), nothing), r.version)
    e === nothing && throw(ArgumentError("`$name` isn't exposed in this Julia session. Run the code that exposes it (with @calc or expose_to_calc) again."))
    e, version
end
exposed_entry(r::Registry, name::AbstractString) = first(entry_and_version(r, name))

"""
    expose!(r, f::Function; name=nothing, nargs=nothing, method=nothing, description="",
            argdescriptions=String[], broadcast=false, handle=false, volatile=false)
    expose!(r, fn_name::AbstractString; ...)

Expose `f` (or the function `fn_name` names, evaluated in `Main`) as a worksheet function.
Returns a sentence saying which method it follows. See CallFromCalc's `expose_to_calc` for the
options; they are CallFromExcel's `expose_to_excel` options.
"""
function expose!(r::Registry, fn_name::AbstractString; nargs=nothing, method=nothing, kwargs...)
    f = Main.eval(Meta.parse(fn_name))
    expose_chosen!(r, f, String(fn_name), nargs, method; kwargs...)
end
expose!(r::Registry, f::Function; nargs=nothing, method=nothing, kwargs...) =
    expose_chosen!(r, f, string(nameof(f)), nargs, method; kwargs...)

function expose_chosen!(r::Registry, f, julia_name, nargs, method; kwargs...)
    m = pick_method(r.host, f, julia_name, nargs, method)
    name = expose_method!(r, f, julia_name, m, nrequired_args(f, m); kwargs...)
    # Which method was chosen decides the argument names, the help and what broadcast=true
    # broadcasts, so say which, and whether it was a guess.
    names = Base.method_argnames(m)[2:end]
    prefix(o) = o.nargs < m.nargs && Base.method_argnames(o)[2:end] == names[1:o.nargs-1]
    nchoices = count(o -> !o.isva && (o === m || !prefix(o)), methods(f))
    follows = "$name follows $(method_text(m))"
    if method === nothing && nchoices > 1
        follows *= ", chosen from $nchoices methods"
        @info "$follows of $julia_name. Choose another with `method=which($julia_name, (types...))` or `nargs=`."
    end
    e = exposed_entry(r, name)
    any(e.bcast) && (follows *= "; broadcasts " * join(e.argnames[e.bcast], ", "))
    follows
end

function expose_method!(r::Registry, f, julia_name::String, m::Method, nrequired::Int; name=nothing,
                        description::AbstractString="", argdescriptions=String[], broadcast=false,
                        handle::Bool=false, volatile::Bool=false, async::Bool=false)
    async && volatile && throw(ArgumentError("`volatile=true` can't be combined with `async=true`."))
    handle && volatile && throw(ArgumentError("`volatile=true` can't be combined with `handle=true`: a handle keeps its object while the arguments are unchanged."))
    argnames = [isempty(string(a)) || startswith(string(a), "#") ? "arg$k" : string(a)
                for (k, a) in enumerate(Base.method_argnames(m)[2:end])]
    sheet_name = name === nothing ? default_sheet_name(r.host, julia_name) : String(name)
    check_new_name(r, sheet_name, name === nothing)   # before the work below; and again when adding

    types = declared_types(m)
    bcast = if broadcast === false
        fill(false, length(argnames))
    elseif broadcast === true
        [!(T <: AbstractArray) for T in types]
    else
        listed = broadcast isa Symbol || broadcast isa AbstractString ? [String(broadcast)] :
                 string.(collect(broadcast))
        for a in listed
            a in argnames || throw(ArgumentError("`broadcast` names `$a`, which isn't an argument of $julia_name ($(join(argnames, ", ")))."))
        end
        [a in listed for a in argnames]
    end

    limit = description_limit(r.host)
    doc = _docstring(f, m)
    desc, fulldesc = isempty(description) ? (_doc_description(doc), _doc_full_description(doc)) :
                     (String(description), String(description))
    if handle
        note = "Returns a handle."
        desc = isempty(desc) ? note : _fit(desc, limit - length(note) - 1) * " " * note
        fulldesc = isempty(fulldesc) ? note : fulldesc * "\n\n" * note
    end
    docargs = _doc_arguments(doc)
    argdescs = map(enumerate(argnames)) do (k, a)
        d, full = if k <= length(argdescriptions) && !isempty(argdescriptions[k])
            String(argdescriptions[k]), String(argdescriptions[k])
        else
            raw = get(docargs, a, "")
            _plain(raw), _plain_paragraphs(raw)
        end
        if k > nrequired && !startswith(lowercase(d), "optional")
            d = rstrip("Optional. " * uppercasefirst(d))
            full = rstrip("Optional. " * uppercasefirst(full))
        end
        _fit(d, limit), String(full)
    end
    e = Exposed(f, julia_name, sheet_name, m, _fit(desc, limit), fulldesc,
        argnames, first.(argdescs), last.(argdescs), nrequired, bcast, types, handle, volatile, async)
    @lock r.lock begin
        check_new_name(r, sheet_name, name === nothing)
        r.entries[lowercase(sheet_name)] = e
        r.version += 1
    end
    sheet_name
end

# Exposing a function under a name already used replaces the entry; check_sheet_name rejects
# names that differ from an existing one only in case.
function check_new_name(r::Registry, name::String, is_default::Bool)
    existing = [e.name for e in exposed_list(r) if e.name != name]
    check_sheet_name(r.host, name, is_default, existing)
end

# The method a sheet function follows: `method` if given; else, among the non-varargs methods
# with `nargs` positional arguments (if not given, the most any reachable one has), the best by
# method_score.
function pick_method(host::SheetHost, f, julia_name, nargs, method)
    ms = collect(methods(f))
    isempty(ms) && throw(ArgumentError("`$julia_name` has no methods."))
    if method !== nothing
        nargs === nothing || throw(ArgumentError("Give `nargs` or `method`, not both."))
        method isa Method || throw(ArgumentError("`method` must be a Method, such as `which($julia_name, (AbstractMatrix,))` returns, not $(repr(method))."))
        any(m -> m === method, ms) || throw(ArgumentError("`method` isn't a method of $julia_name: $method."))
        return method
    end
    fixed = filter(m -> !m.isva, ms)
    if nargs === nothing
        isempty(fixed) && return ms[argmax([m.nargs for m in ms])]
        reachable = filter(m -> is_reachable(host, f, m), fixed)
        nargs = maximum(m.nargs - 1 for m in (isempty(reachable) ? fixed : reachable))
    end
    candidates = filter(m -> m.nargs - 1 == nargs, fixed)
    if isempty(candidates)
        counts = sort(unique(m.nargs - 1 for m in fixed))
        has = isempty(counts) ? "only varargs methods" :
              "methods with $(join(counts, ", ", " or ")) positional arguments"
        throw(ArgumentError("$julia_name has no method with $nargs positional arguments (not counting varargs methods); it has $has."))
    end
    candidates[argmax([method_score(host, f, m, candidates) for m in candidates])]
end

# Ranks methods with the same number of arguments: reachable from a sheet, then the most
# general, then taking matrices of numbers, then numbers. Ties go to the first.
function method_score(host::SheetHost, f, m::Method, candidates)
    takes(T) = Tuple{typeof(f), ntuple(_ -> T, m.nargs - 1)...} <: m.sig
    (is_reachable(host, f, m), count(o -> o !== m && o.sig <: m.sig, candidates), takes(Matrix{Float64}), takes(Float64))
end

# Whether each of m's arguments can take something a sheet passes - after coercion, which
# also lets a number reach an Integer, Bool or Date argument.
function is_reachable(host::SheetHost, f, m::Method)
    n = m.nargs - 1
    at(k, T) = Tuple{typeof(f), ntuple(i -> i == k ? T : Any, n)...}
    types = (sheet_types(host)..., Int, Bool, Date)
    all(k -> any(T -> typeintersect(m.sig, at(k, T)) !== Union{}, types), 1:n)
end

method_text(m::Method) = "$(first(split(string(m), " @ "))) @ $(m.module) $(basename(string(m.file))):$(m.line)"

# How many of m's arguments are required: the fewest any non-varargs method takes whose
# arguments are named as m's first ones are (so default values make arguments optional).
function nrequired_args(f, m::Method)
    names = Base.method_argnames(m)[2:end]
    nrequired = length(names)
    for other in methods(f)
        n = other.nargs - 1
        if !other.isva && n < nrequired && Base.method_argnames(other)[2:end] == names[1:n]
            nrequired = n
        end
    end
    nrequired
end

# The declared type of each of m's arguments (Any for varargs). Each is a complete type: an
# argument declared `v::Vector{T}` in a method with `where T<:Real` gives `Vector{T} where T<:Real`,
# and one declared `x::T` gives `Real`.
function declared_types(m::Method)
    sig = Base.unwrap_unionall(m.sig)
    Any[T isa Core.TypeofVararg ? Any : Base.rewrap_unionall(T, m.sig) for T in sig.parameters[2:end]]
end

# ------------------------------------------------------------- macro support

# The methods the function had before a macro's definition, so expose_defined! can tell which
# method the definition made.
const methods_before = Ref(Method[])

methods_now(mod::Module, name::Symbol) = isdefined(mod, name) ? collect(methods(getfield(mod, name))) : Method[]
methods_now(::Module, _) = Method[]

"""
    def_signature(def, macroname)

The function name, positional argument names and number of arguments without default values
of a function definition `def`.
"""
function def_signature(def, macroname="@calc")
    ok = def isa Expr && def.head in (:function, :(=)) && def.args[1] isa Expr
    call = ok ? def.args[1] : nothing
    while call isa Expr && call.head in (:where, :(::))
        call = call.args[1]
    end
    (call isa Expr && call.head === :call) ||
        throw(ArgumentError("$macroname must be followed by a function definition, as in `$macroname f(x) = 2x`."))
    argname(p) = p isa Symbol ? p :
                 p.head === :(::) ? (length(p.args) == 1 ? nothing : argname(p.args[1])) :
                 p.head in (:kw, :...) ? argname(p.args[1]) : nothing
    params = filter(p -> !(p isa Expr && p.head === :parameters), call.args[2:end])
    firstdefault = findfirst(p -> p isa Expr && p.head === :kw, params)
    call.args[1], [argname(p) for p in params], something(firstdefault, length(params) + 1) - 1
end

"Exposes the method of `f` that a macro's definition just made."
function expose_defined!(r::Registry, f, julia_name, argnames, nrequired; kwargs...)
    before = methods_before[]
    methods_before[] = Method[]
    matches(m) = m.nargs - 1 == length(argnames) &&
        all(a === nothing || a === b for (a, b) in zip(argnames, Base.method_argnames(m)[2:end]))
    ms = filter(m -> matches(m) && !any(b -> b === m, before), collect(methods(f)))
    length(ms) == 1 || throw(ArgumentError("Couldn't tell which method of $julia_name the definition made."))
    expose_method!(r, f, julia_name, only(ms), nrequired; kwargs...)
end

# ------------------------------------------------------------------- calling

"""
    call_exposed(r, name, args)

Call the function exposed as `name` with the arguments a sheet passed: trailing omitted
arguments (`nothing`) beyond the required ones are dropped, the rest are coerced to the
method's declared types, and ranges given to broadcasting arguments are broadcast over.
"""
function call_exposed(r::Registry, name::AbstractString, args::AbstractVector)
    e = exposed_entry(r, name)
    call_prepared(e, prepare_call(r, e, args)...)
end

"""
    prepare_call(r, e, args)

`(xs, broadcasting)`: what to pass to `e.f` for the arguments a sheet passed, and whether to
call it as `e.f.(xs...)` rather than `e.f(xs...)`. When broadcasting, arguments to pass whole
are wrapped in a `Ref`, so the REPL can repeat the call just like that.
"""
function prepare_call(r::Registry, e::Exposed, args::AbstractVector)
    xs = prepare_args(r, e, args)
    ks = [k for k in eachindex(xs) if k <= length(e.bcast) && e.bcast[k] && xs[k] isa AbstractArray]
    isempty(ks) && return xs, false
    check_shapes(e.name, e.argnames, xs, ks)
    Any[k in ks ? x : Ref(x) for (k, x) in enumerate(xs)], true
end

"Call `e.f` with what `prepare_call` returned."
call_prepared(e::Exposed, xs, broadcasting::Bool) =
    broadcasting ? check_broadcast_result(e.name, Base.invokelatest(broadcast, e.f, xs...)) :
                   Base.invokelatest(e.f, xs...)

# The arguments as the exposed function receives them (without broadcasting).
function prepare_args(r::Registry, e::Exposed, args::AbstractVector)
    n = length(args)
    while n > e.nrequired && args[n] === nothing
        n -= 1
    end
    n > length(e.argnames) && throw(ArgumentError("$(e.name) takes $(length(e.argnames)) argument$(length(e.argnames) == 1 ? "" : "s") in Julia now, but the sheet passed $n. If it changed, register the functions again (CallFromCalc.register_functions())."))
    coerce_args(r.host, e, args[1:n])
end

function check_broadcast_result(name::String, result)
    any(r -> r isa AbstractArray, result) && throw(ArgumentError("$name returns an array for each element of a broadcast range, which can't be shown in one range. Pass that range whole instead: leave its argument out of `broadcast`, or declare it with an array type."))
    result
end

"The function's name as the REPL can use it: plain if `Main` sees that very function."
function repl_name(f)
    name = nameof(f)
    isdefined(Main, name) && getfield(Main, name) === f ? string(name) : string(parentmodule(f), ".", name)
end

function check_shapes(name, argnames, xs, ks)
    shape(a) = join(ndims(a) == 1 ? (length(a), 1) : size(a), "x")
    for i in eachindex(ks), j in i+1:length(ks)
        a, b = xs[ks[i]], xs[ks[j]]
        for d in 1:max(ndims(a), ndims(b))
            sa, sb = size(a, d), size(b, d)
            sa == sb || sa == 1 || sb == 1 || throw(ArgumentError(
                "$name: $(argnames[ks[i]]) is $(shape(a)) and $(argnames[ks[j]]) is $(shape(b)). Ranges broadcast together must have the same number of rows, or one of them a single row, and likewise columns."))
        end
    end
end
