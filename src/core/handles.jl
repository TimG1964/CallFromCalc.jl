# Object handles: a worksheet cell shows "jl:<label>#<id>@<session>" for a Julia object that
# stays in Julia, and functions given that text receive the object.
#
# Provenance: the handle format, labels, session tags and the store are adapted from
# CallFromExcel.jl src/handles.jl (MIT, (c) Philip Swannell): handle_label, _clean_label,
# _store_handle, _parse_handle_key, _lookup_handle, handle_free, handle_list.
#
# Differences, because the host may give no signal when a cell stops using a handle (Excel-DNA's
# RTD does; LibreOffice Calc does not):
#   * The store is an object (HandleStore), not module globals, and is locked: hosts may call
#     functions on several threads (asynchronous functions).
#   * Results are memoised by a key the host computes from the call (function, version,
#     arguments): recalculating with unchanged arguments returns the same handle rather than a
#     new one, so handles do not pile up between sweeps.
#   * Mark and sweep: every request for a handle (from its memo key, or by its text as an
#     argument) marks it with the current generation. A host that can make every formula
#     recalculate starts a sweep (sweep_begin!), recalculates, and ends it (sweep_end!), which
#     frees the handles not asked for since the sweep began. `sweep_wanted` tells the host when
#     enough handles have accumulated to make a sweep worthwhile.

"""
    handle_label(x)

The label in a handle for `x`, `jl:<label>#<id>@<session>`, for people reading the sheet;
looking up the object ignores it. By default the name of `x`'s type, without its module or
parameters. Add methods for your own types, e.g. `handle_label(c::Curve) = "Curve_\$(c.ccy)"`.
"""
handle_label(x) = string(nameof(typeof(x)))

# '#' and '@' mark where the id and session start, so a label can't contain them.
_clean_label(label) = replace(string(label), r"[#@\s\p{Z}\p{Cc}\p{Cf}]" => "_")

const HANDLE_PATTERN = r"^jl:[^#@\s]*#([0-9]+)@([A-Za-z0-9]+)$"

mutable struct HandleStore
    objects::Dict{Int,Any}
    texts::Dict{Int,String}
    seen::Dict{Int,Int}          # id => generation in which it was last asked for
    memo::Dict{Any,Int}          # memo key => id
    keys::Dict{Int,Any}          # id => memo key
    counter::Int
    session::String
    generation::Int
    sweeping::Bool
    sweep_started::Float64       # time() at the last sweep_begin!
    after_last_sweep::Int        # how many handles the last sweep left
    threshold::Int               # want a sweep when there are this many, and twice after_last_sweep
    lock::ReentrantLock
end

"""
    HandleStore(; threshold=1000)

A store of objects referred to by handle text. A sweep is wanted once there are at least
`threshold` handles and twice as many as the last sweep left.
"""
HandleStore(; threshold::Integer=1000) =
    HandleStore(Dict{Int,Any}(), Dict{Int,String}(), Dict{Int,Int}(), Dict{Any,Int}(), Dict{Int,Any}(),
                0, randstring(RandomDevice(), 4), 0, false, 0.0, 0, threshold, ReentrantLock())

"""
    store_handle!(s, x; key=nothing)

Store `x` and return its handle text. With `key`, a later `memo_handle(s, key)` finds it.
"""
function store_handle!(s::HandleStore, x; key=nothing)
    label = _clean_label(handle_label(x))
    @lock s.lock begin
        id = (s.counter += 1)
        text = string("jl:", label, "#", id, "@", s.session)
        s.objects[id] = x
        s.texts[id] = text
        s.seen[id] = s.generation
        if key !== nothing
            old = get(s.memo, key, nothing)
            old === nothing || delete!(s.keys, old)
            s.memo[key] = id
            s.keys[id] = key
        end
        text
    end
end

"""
    memo_handle(s, key)

The handle text stored under memo `key`, marking it as in use, or `nothing`.
"""
function memo_handle(s::HandleStore, key)
    @lock s.lock begin
        id = get(s.memo, key, nothing)
        id === nothing && return nothing
        s.seen[id] = s.generation
        s.texts[id]
    end
end

"Whether `x` is text in handle form (whether or not its object still exists)."
is_handle_text(x) = x isa AbstractString && startswith(x, "jl:") && occursin(HANDLE_PATTERN, x)

"""
    lookup_handle(s, text)

The object for handle `text`, marking it as in use. Throws if it has been freed or belongs to
another Julia session.
"""
function lookup_handle(s::HandleStore, text::AbstractString)
    m = match(HANDLE_PATTERN, text)
    m === nothing && throw(ArgumentError("`$text` isn't a handle."))
    id = parse(Int, m[1])
    @lock s.lock begin
        if m[2] == s.session && haskey(s.objects, id)
            s.seen[id] = s.generation
            return s.objects[id]
        end
    end
    throw(ArgumentError("Handle $text not found: it has been freed, or Julia has restarted since it was created. Recalculate the cell that made it."))
end

"""
    resolve_handles(s, x)

`x` with handle text replaced by the objects: `x` itself if text, or the elements of an
array of mixed values. Arrays of numbers are returned unchanged.
"""
resolve_handles(s::HandleStore, x) = is_handle_text(x) ? lookup_handle(s, x) : x
function resolve_handles(s::HandleStore, x::AbstractArray)
    eltype(x) <: Number && return x
    any(is_handle_text, x) || return x
    map(y -> resolve_handles(s, y), x)
end

function _free!(s::HandleStore, id::Int)
    delete!(s.objects, id)
    delete!(s.texts, id)
    delete!(s.seen, id)
    key = pop!(s.keys, id, nothing)
    key === nothing || get(s.memo, key, 0) == id && delete!(s.memo, key)
    nothing
end

"""
    free_handle!(s, text)

Drop the object for handle `text`. Returns whether there was one.
"""
function free_handle!(s::HandleStore, text::AbstractString)
    m = match(HANDLE_PATTERN, text)
    m === nothing && return false
    id = parse(Int, m[1])
    @lock s.lock begin
        (m[2] == s.session && haskey(s.objects, id)) || return false
        _free!(s, id)
        true
    end
end

"Number of objects stored."
handle_count(s::HandleStore) = @lock s.lock length(s.objects)

"""
    handle_list(s)

A header row ("Handle", "Bytes") and a row for each stored object, oldest first, with its
handle and `Base.summarysize`.
"""
function handle_list(s::HandleStore)
    @lock s.lock begin
        ids = sort!(collect(keys(s.objects)))
        result = Matrix{Any}(undef, 1 + length(ids), 2)
        result[1, 1], result[1, 2] = "Handle", "Bytes"
        for (i, id) in enumerate(ids)
            result[i+1, 1] = s.texts[id]
            result[i+1, 2] = try Base.summarysize(s.objects[id]) catch; missing end
        end
        result
    end
end

"Drop every stored object. Returns how many there were."
function handle_clear!(s::HandleStore)
    @lock s.lock begin
        n = length(s.objects)
        foreach(empty!, (s.objects, s.texts, s.seen, s.memo, s.keys))
        s.after_last_sweep = 0
        n
    end
end

const SWEEP_TIMEOUT = 600.0   # seconds

"""
    sweep_wanted(s)

Whether enough handles have accumulated since the last sweep for another to be worthwhile. Not
during a sweep, unless it began so long ago that the host must have lost track of it.
"""
sweep_wanted(s::HandleStore) = @lock s.lock begin
    (!s.sweeping || time() - s.sweep_started > SWEEP_TIMEOUT) &&
        length(s.objects) >= max(s.threshold, 2 * s.after_last_sweep, 1)
end

"""
    sweep_begin!(s)

Start a sweep: from now on, handles are marked when asked for. The host then makes every
formula that could ask for a handle recalculate, and calls `sweep_end!`.
"""
sweep_begin!(s::HandleStore) = @lock s.lock begin
    s.generation += 1
    s.sweeping = true
    s.sweep_started = time()
    s.generation
end

"""
    sweep_end!(s)

Free the handles not asked for since `sweep_begin!`. Returns how many were freed.
"""
function sweep_end!(s::HandleStore)
    @lock s.lock begin
        s.sweeping || return 0
        dead = [id for (id, g) in s.seen if g < s.generation]
        foreach(id -> _free!(s, id), dead)
        s.sweeping = false
        s.after_last_sweep = length(s.objects)
        length(dead)
    end
end

"""
    sweep_abort!(s)

End a sweep without freeing anything: for a host that could not make every formula ask in
time. Handles asked for meanwhile stay marked.
"""
sweep_abort!(s::HandleStore) = @lock s.lock (s.sweeping = false; nothing)
