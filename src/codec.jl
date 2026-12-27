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
# New here: the forms of complex numbers, tables, dictionaries, other containers and durations.
# The binary format and its code are new.
#
# All integers are UInt32 and all numbers Float64, little-endian (the byte order of every
# platform LibreOffice and Julia support). Each value starts with a one-byte tag:
#
#   E                         empty (nothing, missing; an empty Calc cell)
#   D <f64>                   number
#   B <u8>                    Bool (Julia -> Calc only; Calc has no Boolean values)
#   F <u8 kind> <f64>         number with a format (Julia -> Calc only, if the request allows it):
#                             kind 1 date, 2 time, 3 date and time, 4 duration
#   S <u32 n> <n bytes>       String, UTF-8
#   N <u8 code>               Calc error value: 1 #N/A, 2 #NUM!, 3 #VALUE!, 4 #DIV/0!
#   V <u32 n> <n f64>         Vector{Float64}             (a column in Calc)
#   M <u32 r> <u32 c> <r*c f64, column-major>  Matrix{Float64}
#   v <u32 n> <n values>      vector of scalar values     (a column in Calc)
#   m <u32 r> <u32 c> <r*c values, column-major>  matrix of scalar values
#   X <u32 n> <n bytes>       (responses only, top level) the call failed: message, UTF-8
#
# Elements of v and m are scalars (E, D, B, F, S, N): arrays do not nest.
#
# Requests: /invoke (and /touch) send
#   S <method name>  <u32 nargs>  nargs values
# with the header X-CallFromCalc-NullDate: yyyy-mm-dd, the document's null date, and, if
# LibreOffice can take number formats from an add-in (27.2 or later), X-CallFromCalc-Formats: 1.
# Without that header a reply has no F, and dates and times are plain numbers (D).

const T_EMPTY = UInt8('E')
const T_DOUBLE = UInt8('D')
const T_BOOL = UInt8('B')
const T_FORMATTED = UInt8('F')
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

# The kinds of number that Calc is asked to format (tag F). They must match native/callfromcalc.c.
const F_DATE = 0x01
const F_TIME = 0x02
const F_DATETIME = 0x03
const F_DURATION = 0x04

"Whether the call being answered takes number formats: false unless `with_formats` says so."
formats_on() = get(task_local_storage(), :callfromcalc_formats, false)::Bool

"Run `f()` with number formats on or off, for this task."
with_formats(f, on::Bool) = task_local_storage(f, :callfromcalc_formats, on)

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

# Arrays do not nest in the format, so there are two functions. write_scalar writes exactly one
# scalar value (E, D, B, F, S or N) whatever it is given, and is used for array elements.
# write_value, for a whole result, also lays containers and tables out as arrays.

write_scalar(io::IO, x::Float64) = isnan(x) ? write(io, T_ERROR, ERR_NA.code) : write(io, T_DOUBLE, x)
write_scalar(io::IO, x::Bool) = write(io, T_BOOL, UInt8(x))
write_scalar(io::IO, x::Real) = write_scalar(io, Float64(x))
write_scalar(io::IO, x::AbstractString) = (s = calc_valid(x); write(io, T_STRING, UInt32(ncodeunits(s)), s))
write_scalar(io::IO, x::AbstractChar) = write_scalar(io, string(isvalid(x) ? x : '�'))
write_scalar(io::IO, x::Symbol) = write_scalar(io, String(x))
write_scalar(io::IO, ::Union{Nothing,Missing}) = write(io, T_EMPTY)
write_scalar(io::IO, x::CalcError) = write(io, T_ERROR, x.code)
write_scalar(io::IO, x::Date) = write_formatted(io, F_DATE, Float64(Dates.value(x - _nulldate[])))
write_scalar(io::IO, x::DateTime) =
    write_formatted(io, F_DATETIME, Dates.value(x - DateTime(_nulldate[])) / 86_400_000)
# Calc's times and durations are numbers of days. Days and weeks get no format, so that the
# difference between two dates shows as 3, not 72:00:00.
write_scalar(io::IO, x::Time) = write_formatted(io, F_TIME, Dates.value(x) / 86_400_000_000_000)
write_scalar(io::IO, x::Dates.FixedPeriod) = write_formatted(io, F_DURATION, x / Day(1))
write_scalar(io::IO, x::Union{Day,Week}) = write_scalar(io, x / Day(1))
write_formatted(io::IO, kind::UInt8, x::Float64) =
    formats_on() ? write(io, T_FORMATTED, kind, x) : write_scalar(io, x)
# Types whose plain text (print) suits a cell better than what the REPL shows.
write_scalar(io::IO, x::Union{Enum,Base.UUID,VersionNumber,Sockets.IPAddr}) = write_scalar(io, string(x))

# A complex number: the text that Calc's IM... functions read, or a number if it is real.
function write_scalar(io::IO, z::Complex)
    re, im = Float64(real(z)), Float64(imag(z))
    (isnan(re) || isnan(im)) && return write_scalar(io, ERR_NA)
    (isinf(re) || isinf(im)) && return write_scalar(io, ERR_NUM)
    iszero(im) ? write_scalar(io, re) : write_scalar(io, calc_complex(re, im))
end

"""
    calc_complex(re, im)

A complex number as Calc writes one, such as `1-2i` or `0.5+1E-20i`. Calc's parser allows no
spaces. A coefficient of 1 is written out (`1+1i`; Calc also reads `1+i`), so that
`parse(ComplexF64, s)` can read the text if it is passed back to Julia.
"""
calc_complex(re::Float64, im::Float64) = string(_calc_digits(re), signbit(im) ? "" : "+", _calc_digits(im), "i")
_calc_digits(x::Float64) = replace(replace(string(x), r"\.0(?=e|$)" => ""), "e-" => "E-", "e" => "E+")

# Iterables sent as the array that collect gives. They are listed because collecting just any
# iterator could consume it (a Channel) or never end.
const Collectable = Union{AbstractSet,Base.ValueIterator,Base.Generator,Base.SkipMissing,
                          Iterators.Zip,Iterators.Enumerate}

# A container inside an array: text, on one line.
write_scalar(io::IO, x::Union{AbstractArray,Tuple,NamedTuple,AbstractDict,Pair,Collectable}) =
    write_scalar(io, sprint(show, x))
# Anything else: the value it wraps (a CategoricalValue), or what the REPL would show (as
# CallFromExcel's wrapshow).
function write_scalar(io::IO, x)
    v = DataAPI.unwrap(x)
    write_scalar(io, v === x ? repl_text(x) : v)
end

repl_text(x) = sprint(show, MIME"text/plain"(), x)

write_value(io::IO, x::Union{Number,AbstractString,Symbol,Nothing,Missing}) = write_scalar(io, x)
write_value(io::IO, x) = Tables.istable(x) ? write_table(io, x) : write_scalar(io, x)

# Arrays. A vector is a column. Arrays of numbers go as raw Float64 blocks, as do those of Bools
# unless Calc can show them as TRUE and FALSE.
as_bools(x) = eltype(x) === Bool && formats_on()
function write_value(io::IO, x::AbstractVector{<:Real})
    isempty(x) && return write(io, T_EMPTY)
    as_bools(x) && return write_cells(io, x)
    write(io, T_FVEC, UInt32(length(x)))
    x isa Vector{Float64} ? write(io, x) : write(io, Float64[Float64(v) for v in x])
end
function write_value(io::IO, x::AbstractMatrix{<:Real})
    isempty(x) && return write(io, T_EMPTY)
    as_bools(x) && return write_cells(io, x)
    write(io, T_FMAT, UInt32(size(x, 1)), UInt32(size(x, 2)))
    x isa Matrix{Float64} ? write(io, x) : write(io, Float64[Float64(v) for v in x])
end
function write_value(io::IO, x::AbstractVector)
    Tables.istable(x) && same_names(x) && return write_table(io, x)   # such as a vector of NamedTuples
    isempty(x) && return write(io, T_EMPTY)
    n = row_width(x)
    n > 0 ? write_rows(io, x, n) : write_cells(io, x)
end
write_value(io::IO, x::AbstractMatrix) = isempty(x) ? write(io, T_EMPTY) : write_cells(io, x)

# An array, not empty, as one scalar after another.
function write_cells(io::IO, x::AbstractVecOrMat)
    x isa AbstractVector ? write(io, T_VEC, UInt32(length(x))) :
                           write(io, T_MAT, UInt32(size(x, 1)), UInt32(size(x, 2)))
    for v in x
        write_scalar(io, v)
    end
end
write_value(io::IO, x::Tuple) = write_value(io, collect(Any, x))
write_value(io::IO, x::AbstractArray{<:Any,0}) = write_value(io, x[])
# Arrays of 3 or more dimensions: as text (Calc ranges are 2-D).
write_value(io::IO, x::AbstractArray) = write_scalar(io, repl_text(x))

# Pairs and tuples in a vector are rows, if all have the same length.
write_value(io::IO, x::Pair) = write_rows(io, (x,), 2)
write_value(io::IO, x::AbstractDict) = isempty(x) ? write(io, T_EMPTY) : write_rows(io, x, 2)
write_value(io::IO, x::NamedTuple) =
    Tables.istable(x) ? write_table(io, x) : write_rows(io, collect(pairs(x)), 2)
write_value(io::IO, x::Collectable) =
    Base.IteratorSize(x) isa Base.IsInfinite ? write_scalar(io, x) : write_value(io, collect(x))

# NamedTuples with different names don't make a table, though Tables.istable says they do.
same_names(x::AbstractVector) = true
same_names(x::AbstractVector{<:NamedTuple}) =
    isconcretetype(eltype(x)) || (!isempty(x) && all(r -> keys(r) == keys(first(x)), x))

"The length that the elements of `x` share if they are all pairs or all tuples, otherwise 0."
function row_width(x::AbstractVector)
    v = first(x)
    v isa Pair && return all(r -> r isa Pair, x) ? 2 : 0
    v isa Tuple && return all(r -> r isa Tuple && length(r) == length(v), x) ? length(v) : 0
    0
end

# `rows`, each an iterable of `n` values, as a matrix.
function write_rows(io::IO, rows, n::Integer)
    m = Matrix{Any}(undef, length(rows), n)
    for (i, row) in enumerate(rows), (j, v) in enumerate(row)
        m[i, j] = v
    end
    write_value(io, m)
end

# A Tables.jl table (a DataFrame, a vector of NamedTuples...): the column names above the values.
function write_table(io::IO, x)
    cols = Tables.columns(x)
    names = collect(Tables.columnnames(cols))
    isempty(names) && return write(io, T_EMPTY)
    data = [Tables.getcolumn(cols, name) for name in names]
    # A NamedTuple of vectors need not have columns of equal length: short ones end in blanks.
    nrows = maximum(length, data)
    write(io, T_MAT, UInt32(1 + nrows), UInt32(length(names)))
    for (name, col) in zip(names, data)
        write_scalar(io, string(name))
        write_column(io, col, nrows)
    end
end

# A function of its own, so that it is compiled for the column's type: values needn't be boxed.
function write_column(io::IO, col, nrows::Int)
    for v in col
        write_scalar(io, v)
    end
    for _ in length(col)+1:nrows
        write_scalar(io, missing)
    end
end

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
    tag == T_FORMATTED && return (read(io, UInt8); read(io, Float64))   # only the tests read these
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

"The method name and the arguments of an /invoke request."
function decode_call(body::AbstractVector{UInt8})
    io = IOBuffer(body)
    fn = read_value(io)
    fn isa String || throw(DecodeError("the function name is not a string"))
    n = read_u32(io)
    args = Any[read_value(io) for _ in 1:n]
    eof(io) || throw(DecodeError("$(bytesavailable(io)) bytes left over"))
    fn, args
end

"An /invoke request body: what the add-in sends (used by the precompile workload and the tests)."
function encode_call(fn::AbstractString, args...)
    io = IOBuffer()
    write_value(io, String(fn))
    write(io, UInt32(length(args)))
    for a in args
        write_value(io, a)
    end
    take!(io)
end
