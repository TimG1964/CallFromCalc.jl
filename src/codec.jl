# The binary value encoding used between the Calc add-in (native/callfromcalc.c) and Julia.
#
# Phase 1 used a subset of CallFromExcel.jl's text encoding (hex doubles, UTF-16-counted
# lengths), which suits a C# client. CallFromCalc's only client is its own C add-in, so Phase 2
# replaces it with a length-prefixed binary format: no hex conversion, no character counting,
# and homogeneous numeric arrays are copied as raw Float64 blocks. The tag letters and the
# value semantics still follow CallFromExcel's design.
#
# Provenance: the design follows CallFromExcel.jl src/encode.jl and src/decode.jl
# (https://github.com/PGS62/CallFromExcel.jl, MIT, (c) Philip Swannell): the tag letters, which
# Julia values map to which sheet values, and showing other values as their REPL text (wrapshow).
# The binary format and its code are new.
#
# All integers are UInt32 and all numbers Float64, little-endian (the byte order of every
# platform LibreOffice and Julia support). Each value starts with a one-byte tag:
#
#   E                         empty (nothing, missing; an empty Calc cell)
#   D <f64>                   number
#   B <u8>                    Bool (Julia -> Calc only; Calc has no Boolean values)
#   S <u32 n> <n bytes>       String, UTF-8
#   N <u8 code>               Calc error value: 1 #N/A, 2 #NUM!, 3 #VALUE!, 4 #DIV/0!
#   V <u32 n> <n f64>         Vector{Float64}             (a column in Calc)
#   M <u32 r> <u32 c> <r*c f64, column-major>  Matrix{Float64}
#   v <u32 n> <n values>      vector of scalar values     (a column in Calc)
#   m <u32 r> <u32 c> <r*c values, column-major>  matrix of scalar values
#   X <u32 n> <n bytes>       (responses only, top level) the call failed: message, UTF-8
#
# Elements of v and m are scalars (E, D, B, S, N): arrays do not nest.
#
# Requests: /eval sends the expression as UTF-8 text. /call sends
#   S <function name>  <u32 nargs>  nargs values
# Both may send the header X-CallFromCalc-NullDate: yyyy-mm-dd, the document's null date.

const T_EMPTY = UInt8('E')
const T_DOUBLE = UInt8('D')
const T_BOOL = UInt8('B')
const T_STRING = UInt8('S')
const T_ERROR = UInt8('N')
const T_FVEC = UInt8('V')
const T_FMAT = UInt8('M')
const T_VEC = UInt8('v')
const T_MAT = UInt8('m')
const T_FAIL = UInt8('X')

"""
    CalcError(code)

A Calc error value. Return `ERR_NA`, `ERR_NUM` or `ERR_VALUE` (or put them in
an array) to show `#N/A`, `#NUM!` or `#VALUE!`.
"""
struct CalcError
    code::UInt8
end
const ERR_NA = CalcError(0x01)
const ERR_NUM = CalcError(0x02)
const ERR_VALUE = CalcError(0x03)
const ERR_DIV0 = CalcError(0x04)
Base.show(io::IO, e::CalcError) =
    print(io, e.code == 0x01 ? "#N/A" : e.code == 0x02 ? "#NUM!" : e.code == 0x03 ? "#VALUE!" : e.code == 0x04 ? "#DIV/0!" : "CalcError($(e.code))")

"""
The document's null date, the day that Calc shows as number 0. Each request sets it for its
own task (task-local storage), since requests can run at the same time on different threads;
`_nulldate[]` reads it, falling back to a global default that `_nulldate[] = d` sets.
"""
struct _NullDate end
const _nulldate = _NullDate()
const _nulldate_default = Ref(Date(1899, 12, 30))
Base.getindex(::_NullDate) = get(task_local_storage(), :callfromcalc_nulldate, _nulldate_default[])::Date
Base.setindex!(::_NullDate, d::Date) = (_nulldate_default[] = d)

"Run `f()` with the null date `d` for this task."
with_nulldate(f, d::Date) = task_local_storage(f, :callfromcalc_nulldate, d)

# Strings sent to Calc must be valid UTF-8: invalid sequences become U+FFFD.
calc_valid(s::AbstractString) = isvalid(s) ? String(s) : map(c -> isvalid(c) ? c : '�', String(s))

# ------------------------------------------------------------------ encoding

encode_value(x) = (io = IOBuffer(); write_value(io, x); take!(io))

function encode_failure(message::AbstractString)
    io = IOBuffer()
    write_failure(io, message)
    take!(io)
end
function write_failure(io::IO, message::AbstractString)
    s = calc_valid(message)
    write(io, T_FAIL, UInt32(ncodeunits(s)), s)
end

write_value(io::IO, x::Float64) = isnan(x) ? write(io, T_ERROR, ERR_NA.code) : write(io, T_DOUBLE, x)
write_value(io::IO, x::Bool) = write(io, T_BOOL, UInt8(x))
write_value(io::IO, x::Real) = write_value(io, Float64(x))
write_value(io::IO, x::AbstractString) = (s = calc_valid(x); write(io, T_STRING, UInt32(ncodeunits(s)), s))
write_value(io::IO, x::AbstractChar) = write_value(io, string(isvalid(x) ? x : '�'))
write_value(io::IO, x::Symbol) = write_value(io, String(x))
write_value(io::IO, ::Union{Nothing,Missing}) = write(io, T_EMPTY)
write_value(io::IO, x::CalcError) = write(io, T_ERROR, x.code)
write_value(io::IO, x::Date) = write_value(io, Float64(Dates.value(x - _nulldate[])))
write_value(io::IO, x::DateTime) =
    write_value(io, Dates.value(x - DateTime(_nulldate[])) / 86_400_000)
# Anything else: what the REPL would show (as CallFromExcel's wrapshow).
write_value(io::IO, x) = write_value(io, repl_text(x))

repl_text(x) = sprint(show, MIME"text/plain"(), x)

# Arrays. A vector is a column. Arrays of numbers go as raw Float64 blocks.
function write_value(io::IO, x::AbstractVector{<:Real})
    isempty(x) && return write(io, T_EMPTY)
    write(io, T_FVEC, UInt32(length(x)))
    x isa Vector{Float64} ? write(io, x) : write(io, Float64[Float64(v) for v in x])
end
function write_value(io::IO, x::AbstractMatrix{<:Real})
    isempty(x) && return write(io, T_EMPTY)
    write(io, T_FMAT, UInt32(size(x, 1)), UInt32(size(x, 2)))
    x isa Matrix{Float64} ? write(io, x) : write(io, Float64[Float64(v) for v in x])
end
function write_value(io::IO, x::AbstractVector)
    isempty(x) && return write(io, T_EMPTY)
    write(io, T_VEC, UInt32(length(x)))
    for v in x
        write_element(io, v)
    end
end
function write_value(io::IO, x::AbstractMatrix)
    isempty(x) && return write(io, T_EMPTY)
    write(io, T_MAT, UInt32(size(x, 1)), UInt32(size(x, 2)))
    for v in x
        write_element(io, v)
    end
end
write_value(io::IO, x::Tuple) = write_value(io, collect(Any, x))
write_value(io::IO, x::AbstractArray{<:Any,0}) = write_value(io, x[])
# Arrays of 3 or more dimensions: as text (Calc ranges are 2-D).
write_value(io::IO, x::AbstractArray) = write_value(io, repl_text(x))

# An array element: a scalar. Arrays inside arrays are shown as text.
write_element(io::IO, x) = write_value(io, x)
write_element(io::IO, x::Union{AbstractArray,Tuple}) = write_value(io, repl_text(x))

# ------------------------------------------------------------------ decoding

struct DecodeError <: Exception
    msg::String
end
Base.showerror(io::IO, e::DecodeError) = print(io, "CallFromCalc could not decode a request: ", e.msg)

read_u32(io::IO) = Int(ltoh(read(io, UInt32)))

function read_floats(io::IO, dims...)
    a = Array{Float64}(undef, dims...)
    bytesavailable(io) >= 8 * length(a) || throw(DecodeError("truncated number array"))
    read!(io, a)
    a
end

function read_scalar(io::IO, tag::UInt8)
    tag == T_DOUBLE && return read(io, Float64)
    tag == T_STRING && return String(read(io, read_u32(io)))
    tag == T_EMPTY && return nothing
    tag == T_BOOL && return read(io, UInt8) != 0x00
    tag == T_ERROR && return CalcError(read(io, UInt8))
    throw(DecodeError("unexpected tag $(repr(Char(tag)))"))
end

"""
    narrow(a)

An array of `Any` from Calc, as the narrowest array type that holds its elements: all numbers
gives `Array{Float64}`, all strings `Array{String}`, numbers and empty cells
`Array{Union{Nothing,Float64}}`, and so on.
"""
narrow(a::AbstractArray) = map(identity, a)

function read_value(io::IO)
    tag = read(io, UInt8)
    if tag == T_FVEC
        return read_floats(io, read_u32(io))
    elseif tag == T_FMAT
        r = read_u32(io)
        return read_floats(io, r, read_u32(io))
    elseif tag == T_VEC
        n = read_u32(io)
        return narrow(Any[read_scalar(io, read(io, UInt8)) for _ in 1:n])
    elseif tag == T_MAT
        r = read_u32(io)
        c = read_u32(io)
        a = Matrix{Any}(undef, r, c)
        for i in eachindex(a)
            a[i] = read_scalar(io, read(io, UInt8))
        end
        return narrow(a)
    end
    read_scalar(io, tag)
end

"`decode_value(bytes)`: the value encoded in `bytes` (the inverse of `encode_value`)."
decode_value(bytes::AbstractVector{UInt8}) = read_value(IOBuffer(bytes))

"The function name and the arguments of a /call request."
function decode_call(body::AbstractVector{UInt8})
    io = IOBuffer(body)
    fn = read_value(io)
    fn isa String || throw(DecodeError("the function name is not a string"))
    n = read_u32(io)
    args = Any[read_value(io) for _ in 1:n]
    eof(io) || throw(DecodeError("$(bytesavailable(io)) bytes left over"))
    fn, args
end

"A /call request body: what the add-in sends (used by the tests)."
function encode_call(fn::AbstractString, args...)
    io = IOBuffer()
    write_value(io, String(fn))
    write(io, UInt32(length(args)))
    for a in args
        write_value(io, a)
    end
    take!(io)
end
