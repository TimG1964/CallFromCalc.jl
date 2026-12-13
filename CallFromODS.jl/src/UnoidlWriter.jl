"""
    UnoidlWriter

Write LibreOffice UNOIDL binary type libraries (`.rdb`, "new" format, magic
`UNOIDL\\xFF\\0`) from Julia, without the SDK's `unoidl-write`.

Scope: what CallFromODS needs, i.e. interface types (bases plus methods with in
parameters, no attributes, exceptions or annotations), placed in nested modules.
Referenced types (`com.sun.star.uno.XInterface`, `double`, `[]any`, ...) are not
written; LibreOffice resolves them from its own type libraries.

Format: LibreOffice `unoidl/README.md`, "Specification of the New UNOIDL
types.rdb Format". Layout conventions follow `unoidl-write` (depth-first, children
in sorted order, every Idx-String de-duplicated), so the output for the same input
is byte-identical to `unoidl-write`'s when the same banner is used.

Moved here from experiments/004-rdb-writer (where its output is tested byte-for-byte
against unoidl-write).
"""
module UnoidlWriter

export UnoParam, UnoMethod, UnoInterface, write_rdb, rdb_bytes

"Method parameter. `direction`: 0 = in, 1 = out, 2 = inout."
struct UnoParam
    name::String
    type::String
    direction::UInt8
end
UnoParam(name::AbstractString, type::AbstractString) = UnoParam(String(name), String(type), 0x00)

struct UnoMethod
    name::String
    return_type::String
    params::Vector{UnoParam}
end

"Interface type with fully qualified `name`, e.g. `org.julialang.callfromods.XFunctions`."
struct UnoInterface
    name::String
    bases::Vector{String}
    methods::Vector{UnoMethod}
    published::Bool
end
UnoInterface(name, methods; bases = ["com.sun.star.uno.XInterface"], published = false) =
    UnoInterface(String(name), String.(bases), methods, published)

const MAGIC = UInt8['U', 'N', 'O', 'I', 'D', 'L', 0xff, 0x00]
const DEFAULT_BANNER = "\0** Created by CallFromODS.jl UnoidlWriter **\0"

mutable struct Writer
    io::IOBuffer
    strings::Dict{String,UInt32}   # Len-String offsets, for Idx-String de-duplication
end

pos(w::Writer) = UInt32(position(w.io))
u8(w::Writer, v) = write(w.io, UInt8(v))
u32(w::Writer, v) = write(w.io, htol(UInt32(v)))

function check_ascii(s::AbstractString)
    isascii(s) || throw(ArgumentError("UNOIDL names must be US-ASCII: $(repr(s))"))
    occursin('\0', s) && throw(ArgumentError("NUL in name: $(repr(s))"))
    return s
end

"Idx-String: offset (with bit 31 set) of an earlier Len-String, or a new Len-String."
function idx_string(w::Writer, s::String)
    check_ascii(s)
    off = get(w.strings, s, nothing)
    if off === nothing
        w.strings[s] = pos(w)
        u32(w, ncodeunits(s))
        write(w.io, codeunits(s))
    else
        u32(w, off | 0x80000000)
    end
    return nothing
end

function write_entity(w::Writer, t::UnoInterface)
    p = pos(w)
    u8(w, 0x05 | (t.published ? 0x80 : 0x00))       # kind 5 = interface type
    u32(w, length(t.bases))                           # direct mandatory bases
    foreach(b -> idx_string(w, b), t.bases)
    u32(w, 0)                                         # direct optional bases
    u32(w, 0)                                         # direct attributes
    u32(w, length(t.methods))
    for m in t.methods
        idx_string(w, m.name)
        idx_string(w, m.return_type)
        u32(w, length(m.params))
        for prm in m.params
            u8(w, prm.direction)
            idx_string(w, prm.name)
            idx_string(w, prm.type)
        end
        u32(w, 0)                                     # exceptions
    end
    return p
end

# A module tree node maps a simple name to either a child module (Dict) or an entity.
const Node = Dict{String,Any}

function build_tree(types)
    root = Node()
    for t in types
        parts = split(check_ascii(t.name), '.')
        node = root
        for m in parts[1:end-1]
            child = get!(Node, node, String(m))
            child isa Node || throw(ArgumentError("$(t.name): '$m' is both a module and a type"))
            node = child
        end
        haskey(node, parts[end]) && throw(ArgumentError("duplicate type $(t.name)"))
        node[String(parts[end])] = t
    end
    return root
end

"Write the children of `node` (payload, then NUL-name); return their sorted Entries."
function write_children(w::Writer, node::Node)
    entries = Tuple{UInt32,UInt32}[]
    for name in sort!(collect(keys(node)))         # sorted: readers binary-search Maps
        child = node[name]
        payload = child isa Node ? write_module(w, child) : write_entity(w, child)
        nameoff = pos(w)
        write(w.io, codeunits(name)); u8(w, 0)
        push!(entries, (nameoff, payload))
    end
    return entries
end

function write_module(w::Writer, node::Node)
    entries = write_children(w, node)
    p = pos(w)
    u8(w, 0x00)                                       # kind 0 = module
    u32(w, length(entries))
    for (n, pl) in entries
        u32(w, n); u32(w, pl)
    end
    return p
end

"""
    rdb_bytes(types; banner) -> Vector{UInt8}

Serialise interface types to the UNOIDL binary format.
"""
function rdb_bytes(types::AbstractVector{UnoInterface}; banner::AbstractString = DEFAULT_BANNER)
    w = Writer(IOBuffer(), Dict{String,UInt32}())
    write(w.io, MAGIC)
    u32(w, 0); u32(w, 0)                              # root Map offset and size, patched below
    write(w.io, codeunits(banner))
    entries = write_children(w, build_tree(types))
    root = pos(w)
    for (n, pl) in entries
        u32(w, n); u32(w, pl)
    end
    bytes = take!(w.io)
    bytes[9:12] = reinterpret(UInt8, [htol(root)])
    bytes[13:16] = reinterpret(UInt8, [htol(UInt32(length(entries)))])
    return bytes
end

"""
    write_rdb(path, types; banner)

Write a `.rdb` type library containing `types` to `path`.
"""
write_rdb(path::AbstractString, types::AbstractVector{UnoInterface}; kw...) =
    write(path, rdb_bytes(types; kw...))

end # module
