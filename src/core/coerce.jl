# Converting what a sheet passes to what a method declares.
#
# New in CallFromCalc (CallFromExcel passes values as they come). A sheet passes only numbers
# (Float64), text (String), nothing (an omitted argument) and arrays of these, so a method
# declaring n::Int, flag::Bool, s::Symbol, d::Date or v::Vector{Float64} would otherwise get a
# MethodError. Conversions happen only where the value doesn't already fit the declared type,
# and only when they are exact (2.0 -> 2, but 2.5 stays 2.5 and the MethodError says why).
# Anything the rules don't cover is left to the host's coerce_value, then unchanged.

coerce_args(host::SheetHost, e::Exposed, args::AbstractVector) =
    Any[k <= length(e.argtypes) ? coerce_arg(host, e.argtypes[k], x) : x for (k, x) in enumerate(args)]

"""
    coerce_arg(host, T, x)

`x`, as a sheet passed it, converted for an argument declared as `T` where an exact conversion
exists; otherwise `x`. An array given to an argument declared as a scalar (a broadcasting
argument) has each element converted.
"""
function coerce_arg(host::SheetHost, @nospecialize(T), x)
    (T === Any || x isa T) && return x
    if x isa AbstractArray
        is_array_type(T) && return coerce_array(host, T, x)
        typeintersect(T, AbstractArray) === Union{} && return map(el -> coerce_arg(host, T, el), x)
        return x
    end
    if is_array_type(T) && typeintersect(T, typeof(x)) === Union{}
        # A single cell for an array argument: a 1-element vector (or 1x1 matrix).
        return coerce_array(host, T, T <: AbstractMatrix ? fill(x, 1, 1) : [x])
    end
    coerce_scalar(host, T, x)
end

is_array_type(@nospecialize(T)) = T isa Type && T <: AbstractArray

# The declared element type of an array type; for `Vector{T} where T<:Real`, `Real` (eltype gives Any).
function element_type(@nospecialize(T))
    A = Base.unwrap_unionall(T)
    A isa DataType || return eltype(T)          # a Union of array types
    while A.name !== Base.unwrap_unionall(AbstractArray).name
        A = supertype(A)
    end
    E = Base.rewrap_unionall(A.parameters[1], T)
    E isa Type ? E : Any
end

function coerce_scalar(host::SheetHost, @nospecialize(T), x)
    (T === Any || x isa T) && return x
    if x === nothing
        Missing <: T && return missing
    elseif x isa Float64
        if isinteger(x) && !(Float64 <: T)
            I = integer_target(T)
            if I !== nothing
                try
                    return I(x)
                catch             # out of I's range: leave it for the MethodError
                end
            end
        end
        Bool <: T && !(Float64 <: T) && (x == 0 || x == 1) && return x == 1
    elseif x isa AbstractString
        Symbol <: T && return Symbol(x)
        Char <: T && length(x) == 1 && return only(x)
    end
    coerce_value(host, T, x)
end

# The integer type to convert a whole number to, for an argument declared as T: T itself if it
# is a concrete integer type, Int if T admits Int (Integer, Signed, Union{Int,String}...).
function integer_target(@nospecialize(T))
    T isa DataType && T <: Integer && isconcretetype(T) && T !== Bool && return T
    Int <: T && return Int
    nothing
end

function coerce_array(host::SheetHost, @nospecialize(T), x::AbstractArray)
    # Shapes: a row or column for a vector argument; a vector for a matrix argument.
    if T <: AbstractVector && x isa AbstractMatrix && (size(x, 1) == 1 || size(x, 2) == 1)
        x = vec(x)
    elseif T <: AbstractMatrix && x isa AbstractVector
        x = reshape(x, :, 1)
    end
    x isa T && return x
    E = element_type(T)
    y = E === Any ? x : map(identity, map(el -> coerce_scalar(host, E, el), x))
    y isa T && return y
    try
        convert(T, y)
    catch
        y
    end
end
