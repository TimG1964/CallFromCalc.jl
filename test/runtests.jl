using CallFromCalc
using CallFromCalc: encode_value, decode_value, encode_failure, encode_call, decode_call, zip_bytes, crc32,
                   rdb_bytes, addin_interface, session_token, server_token, _nulldate, mangle, demangle,
                   sheet_functions, functions_table, REGISTRY
using CallFromCalc.SheetBridgeCore
const Core_ = CallFromCalc.SheetBridgeCore
using Dates
using HTTP
using Random
using Test

# Each group of tests is a top-level testset, with a one-line summary. To list the testsets inside
# each group too: Pkg.test("CallFromCalc"; test_args=["verbose=true"])
# The groups' labels are padded to one width, longer than any label inside them, so that the
# columns of their summaries line up.
const VERBOSE = "verbose=true" in ARGS

# ---------------------------------------------------------------------------------------------
# A Julia model of the add-in's argument encoder (put_range/put_scalar in native/callfromcalc.c):
# Calc passes a range as rows of cells, each a Float64 (numbers, also booleans and dates), a
# String (text; also every empty cell inside a range) or nothing (an omitted argument).
function mock_cell(io, x)
    if x isa Float64
        write(io, UInt8('D'), x)
    elseif x isa String
        write(io, UInt8('S'), UInt32(ncodeunits(x)), x)
    else
        write(io, UInt8('E'))
    end
end
function mock_range(m::Matrix)
    io = IOBuffer()
    nr, nc = size(m)
    if nr == 0 || nc == 0
        write(io, UInt8('E'))
    elseif nr == 1 && nc == 1
        mock_cell(io, m[1, 1])
    else
        alld = all(x -> x isa Float64, m)
        write(io, UInt8(nc == 1 ? (alld ? 'V' : 'v') : (alld ? 'M' : 'm')), UInt32(nr))
        nc > 1 && write(io, UInt32(nc))
        for c in 1:nc, r in 1:nr
            alld ? write(io, m[r, c]::Float64) : mock_cell(io, m[r, c])
        end
    end
    take!(io)
end
# What Julia should receive for that range.
expected(m::Matrix) = size(m) == (1, 1) ? m[1, 1] : size(m, 2) == 1 ? map(identity, vec(m)) : map(identity, m)

randcell(rng) = (k = rand(rng, 1:10);
    k <= 5 ? randn(rng) * 10.0^rand(rng, -5:5) :
    k <= 7 ? randstring(rng, rand(rng, 0:8)) :
    k == 8 ? "" :
    k == 9 ? join(rand(rng, ['a', 'é', '世', '😀', '\0'], rand(rng, 1:4))) : Float64(rand(rng, -3:3)))

isequalish(a, b) = isequal(a, b) && typeof(a) == typeof(b)

# For a request that should fail: the server prints the error in the REPL, which is hidden here.
quiet_post(args...) = redirect_stdout(() -> HTTP.post(args...), devnull)

include("concurrency.jl")

# A toy host, to test SheetBridgeCore on its own.
struct ToyHost <: SheetHost end
Core_.check_sheet_name(::ToyHost, name, is_default, existing) =
    startswith(name, "bad") && throw(ArgumentError("bad name"))

"""
    toyf(x, n=2)

Toy function.

# Arguments
- `x`: the value.
- `n`: the power.
"""
toyf(x::Real, n::Int=2) = x^n
toyvec(v::Vector{Float64}) = sum(v)
toyparam(v::AbstractVector{T}) where {T<:Real} = (T, sum(v))
toysame(x::T, v::Vector{T}) where {T<:Integer} = (T, x + sum(v))
toysmall(n::UInt8) = n
toywhole(m::Matrix{Float64}, x::Float64) = sum(m) + x
struct ToyUnequal end                           # == gives missing, as for some statistical types
Base.:(==)(::ToyUnequal, ::Any) = missing
toyunequal(x::Union{Missing,ToyUnequal}) = x isa ToyUnequal
toydate(d::Date) = d
const toycount = Ref(0)
"A toy object for handles."
struct ToyModel
    scale::Float64
end
toymodel(x::Float64) = (toycount[] += 1; ToyModel(x))
toyapply(m::ToyModel, x::Float64) = m.scale * x
toyslow(x::Float64) = (sleep(0.5); 2x)
toytable(n::Int) = (n=collect(1:n), z=[complex(k, 1) for k in 1:n])
toydict(x::Float64) = Dict("x" => x)
@enum ToyColour toyred toygreen
struct ToyWrapped; x; end                       # wraps a value, as a CategoricalValue does
CallFromCalc.DataAPI.unwrap(w::ToyWrapped) = w.x

@testset verbose=VERBOSE "Values sent to Calc                           " begin
    @testset "numbers and text" begin
        @test encode_value(2) == [UInt8('D'); reinterpret(UInt8, [2.0])]
        @test decode_value(encode_value(0.1)) === 0.1
        @test decode_value(encode_value(-0.0)) === -0.0
        @test decode_value(encode_value(Inf)) === Inf
        @test encode_value(NaN) == UInt8['N', 0x01]
        @test encode_value(true) == UInt8['B', 0x01]
        @test decode_value(encode_value("héllo 😀")) == "héllo 😀"
        @test decode_value(encode_value('x')) == "x"
        @test decode_value(encode_value(:sym)) == "sym"
        @test encode_value(nothing) == encode_value(missing) == UInt8['E']
        @test encode_value(1 // 4) == encode_value(0.25)
        @test encode_value(ERR_NUM) == UInt8['N', 0x02]
        @test decode_value(encode_value(String([0x61, 0xff]))) == "a�"
        @test decode_value(encode_value(1 + 2im)) == "1+2i"
        @test encode_failure("bad") == [UInt8('X'); reinterpret(UInt8, [UInt32(3)]); codeunits("bad")]
    end

    @testset "dates" begin
        @test decode_value(encode_value(Date(1899, 12, 31))) == 1.0
        @test decode_value(encode_value(Date(2026, 12, 13))) == 46369.0
        @test decode_value(encode_value(DateTime(1899, 12, 31, 6))) == 1.25
        _nulldate[] = Date(1904, 1, 1)
        @test decode_value(encode_value(Date(1904, 1, 2))) == 1.0
        _nulldate[] = Date(1899, 12, 30)
    end

    @testset "number formats" begin
        plain(x) = encode_value(x)
        sent(x) = CallFromCalc.with_formats(() -> encode_value(x), true)
        F(kind, x) = [UInt8('F'); UInt8(kind); reinterpret(UInt8, [x])]
        @test sent(Date(1899, 12, 31)) == F(1, 1.0)
        @test sent(Time(6)) == F(2, 0.25)
        @test sent(DateTime(1899, 12, 31, 6)) == F(3, 1.25)
        @test sent(Hour(36)) == sent(Millisecond(129_600_000)) == F(4, 1.5)
        @test sent(Day(3)) == plain(3) && sent(Week(1)) == plain(7)             # not 72:00:00
        @test sent(Date(2026, 12, 13) - Date(2026, 12, 10)) == plain(3)
        # Without the add-in's request for them, nothing changes.
        @test plain(Date(1899, 12, 31)) == plain(1.0) && plain(Time(6)) == plain(0.25) && plain(Hour(36)) == plain(1.5)
        @test plain([true, false]) == plain([1.0, 0.0]) && plain([true false]) == plain([1.0 0.0])
        # Bools are sent one by one, so that the add-in sees what they are; numbers still as a block.
        @test sent([true, false]) == [UInt8('v'); reinterpret(UInt8, [UInt32(2)]); sent(true); sent(false)]
        @test sent([true false])[1] == UInt8('m') && sent(trues(2))[1] == UInt8('v')
        @test sent([1, 2]) == plain([1, 2]) && sent(true) == plain(true) == UInt8['B', 0x01]
        @test sent(Bool[]) == UInt8['E']
        table = (d=[Date(1899, 12, 31), missing], n=[1.5, 2.5])
        @test isequal(decode_value(sent(table)), decode_value(plain(table)))
        @test count(==(UInt8('F')), sent(table)) == 1
        @test !CallFromCalc.formats_on()
    end

    @testset "arrays" begin
        @test decode_value(encode_value([1, 2, 3])) == [1.0, 2.0, 3.0]
        @test decode_value(encode_value(1:3)) isa Vector{Float64}
        @test decode_value(encode_value([1 2; 3 4])) == [1.0 2.0; 3.0 4.0]
        @test decode_value(encode_value(["a", "b"])) == ["a", "b"]
        @test isequal(decode_value(encode_value(Any[1, "a", nothing, true])), Any[1.0, "a", nothing, true])
        @test decode_value(encode_value((1, "x"))) == Any[1.0, "x"]
        @test decode_value(encode_value(Float64[])) === nothing
        @test decode_value(encode_value(fill(7))) == 7.0
        @test decode_value(encode_value([[1, 2], [3]])) == ["[1, 2]", "[3]"]
        @test decode_value(encode_value(zeros(2, 2, 2))) isa String
        @test encode_value([NaN, 1.0])[1] == UInt8('V')   # NaN in a number block: the add-in shows #N/A
        m = rand(300, 200)
        @test decode_value(encode_value(m)) == m
    end

    @testset "complex numbers" begin
        sent(x) = decode_value(encode_value(x))
        @test sent(1.0 - 2.0im) == "1-2i"
        @test sent(0.5 + 1e-20im) == "0.5+1E-20i"
        @test sent(1e20 - 1.5e-7im) == "1E+20-1.5E-7i"
        @test sent(1 + 1im) == "1+1i" && sent(im) == "0+1i"
        @test sent(1 // 2 - 3im) == "0.5-3i"
        @test sent(3.0 + 0.0im) === 3.0 && sent(3.0 - 0.0im) === 3.0
        @test sent(complex(NaN, 1)) == ERR_NA && sent(complex(1, Inf)) == ERR_NUM
        @test sent([1 + 2im, 3 + 0im]) == Any["1+2i", 3.0]
        @test sent([1+2im 3-4im]) == ["1+2i" "3-4i"]
        rng = MersenneTwister(7)
        for _ in 1:1000
            z = complex(randn(rng) * 10.0^rand(rng, -300:300), randn(rng) * 10.0^rand(rng, -300:300))
            s = sent(z)
            # the form Calc's parser takes: no spaces, a signed imaginary part, then i
            @test occursin(r"^-?\d+(\.\d+)?(E[+-]\d+)?[+-]\d+(\.\d+)?(E[+-]\d+)?i$", s)
            @test parse(ComplexF64, s) === z
        end
    end

    @testset "tables and other containers" begin
        sent(x) = decode_value(encode_value(x))
        same(x, y) = isequal(sent(x), y)
        # tables: the column names, then the values
        @test same((a=[1, 2], b=["x", missing]), Any["a" "b"; 1.0 "x"; 2.0 nothing])
        @test same([(a=1, b="x"), (a=2, b="y")], Any["a" "b"; 1.0 "x"; 2.0 "y"])
        @test same((a=[1, 2], b=[3]), Any["a" "b"; 1.0 3.0; 2.0 nothing])       # unequal columns
        @test same((a=Int[], b=String[]), ["a" "b"])                            # no rows
        @test same((d=[Date(1899, 12, 31)], z=[1 - 2im]), Any["d" "z"; 1.0 "1-2i"])
        @test same([(a=1, b=2), (a=2, b="y")], Any["a" "b"; 1.0 2.0; 2.0 "y"])
        @test same([(a=1,), (b=2,)], ["(a = 1,)", "(b = 2,)"])                 # not a table
        @test same(NamedTuple[], nothing)
        # keys and values
        @test same(Dict("a" => 1), Any["a" 1.0])
        @test same((a=1, b="x"), Any["a" 1.0; "b" "x"])
        @test same(Dict(), nothing) && same((;), nothing)
        @test same("a" => 1, Any["a" 1.0])
        @test same(["a" => 1, "b" => 2], Any["a" 1.0; "b" 2.0])
        @test same([(1, "a"), (2, "b")], Any[1.0 "a"; 2.0 "b"])
        @test same([(1, 2), (3,)], ["(1, 2)", "(3,)"])                          # unequal lengths
        # what collect gives
        @test sort(sent(Set([1, 2]))) == [1.0, 2.0] && same(Set(), nothing)
        @test same(keys(Dict("a" => 1)), ["a"]) && same(values(Dict("a" => 1)), [1.0])
        @test same((i^2 for i in 1:3), [1.0, 4.0, 9.0])
        @test same((i + j for i in 1:2, j in 1:2), [2.0 3.0; 3.0 4.0])
        @test same(skipmissing([1, missing]), [1.0])
        @test same(zip(1:2, ["a", "b"]), Any[1.0 "a"; 2.0 "b"])
        @test same(enumerate(["a"]), Any[1.0 "a"])
        @test sent((i for i in Iterators.countfrom(1))) isa String              # never ends
        # arrays don't nest: a container in an array is one line of text
        @test same(Any[1, Dict("a" => 1), (a=1,), Set([1]), 1 => 2, (a=[1],)],
                   Any[1.0, "Dict(\"a\" => 1)", "(a = 1,)", "Set([1])", "1 => 2", "(a = [1],)"])
        @test same((v=[[1, 2]],), ["v"; "[1, 2]";;])
        @test same(Union{}[], nothing) && same([], nothing)
    end

    @testset "durations and values with a plain text" begin
        sent(x) = decode_value(encode_value(x))
        @test sent(Time(12, 30)) == 12.5 / 24
        @test sent(Date(2026, 12, 17) - Date(2026, 12, 1)) === 16.0
        @test sent(DateTime(2026, 1, 2, 6) - DateTime(2026, 1, 1)) === 1.25
        @test sent(Week(1)) === 7.0 && sent([Hour(6), Day(2)]) == [0.25, 2.0]
        @test sent(Month(2)) == "2 months"                                      # no fixed length
        @test sent(toygreen) == "toygreen" && sent([toyred]) == ["toyred"]
        @test sent(v"1.2.3") == "1.2.3" && sent(CallFromCalc.Sockets.IPv4("127.0.0.1")) == "127.0.0.1"
        @test sent(Base.UUID(1)) == "00000000-0000-0000-0000-000000000001"
        @test sent(ToyWrapped("a")) == "a" && sent([ToyWrapped(1), ToyWrapped(missing)]) == [1.0, nothing]
        @test sent(sin) isa String && sent(toymodel) isa String
    end
end

@testset verbose=VERBOSE "Random values, both ways                      " begin
    @testset "ranges from Calc (mock add-in encoder)" begin
        rng = MersenneTwister(2026)
        for trial in 1:2000
            nr, nc = rand(rng, 0:6), rand(rng, 0:6)
            kind = rand(rng, 1:3)
            m = Matrix{Any}(undef, nr, nc)
            for i in eachindex(m)
                m[i] = kind == 1 ? randn(rng) : randcell(rng)
            end
            bytes = mock_range(m)
            got = decode_value(bytes)
            if nr == 0 || nc == 0
                @test got === nothing
            else
                @test isequalish(got, expected(m))
            end
            # a request with this range among other arguments
            io = IOBuffer()
            write(io, encode_value("f"), UInt32(3), encode_value(1.5), bytes, encode_value("z"))
            fn, args = decode_call(take!(io))
            @test fn == "f" && length(args) == 3 && args[1] === 1.5 && args[3] == "z"
            @test isequal(args[2], got)
        end
    end

    @testset "results round trip" begin
        rng = MersenneTwister(62)
        for trial in 1:2000
            nr, nc = rand(rng, 1:5), rand(rng, 1:5)
            x = rand(rng, Bool) ? randn(rng, nr, nc) : [randcell(rng) for _ in 1:nr, _ in 1:nc]
            x = rand(rng, Bool) ? x : vec(x)
            @test isequal(decode_value(encode_value(x)), map(identity, x))
        end
    end
end

@testset verbose=VERBOSE "Exposed functions                             " begin
    @testset "registry, with a toy host" begin
        r = Registry(ToyHost())
        msg = expose!(r, toyf)
        @test startswith(msg, "jl.toyf follows toyf(x::Real, n::Int64)")
        e = exposed_entry(r, "JL.TOYF")
        @test e.argnames == ["x", "n"] && e.nrequired == 1
        @test e.description == "Toy function."
        @test e.argdescriptions == ["the value.", "Optional. The power."]
        @test call_exposed(r, "jl.toyf", Any[3.0]) == 9.0
        @test call_exposed(r, "jl.toyf", Any[3.0, 3.0]) == 27.0        # 3.0 -> Int
        @test call_exposed(r, "jl.toyf", Any[3.0, nothing]) == 9.0     # omitted trailing argument
        @test_throws MethodError call_exposed(r, "jl.toyf", Any[3.0, 2.5])
        @test_throws ArgumentError call_exposed(r, "jl.toyf", Any[1.0, 2.0, 3.0])
        @test_throws ArgumentError expose!(r, toyf; name="badname")
        expose!(r, toyf; name="jl.bcast", broadcast=true)
        @test call_exposed(r, "jl.bcast", Any[[1.0, 2.0], 3.0]) == [1.0, 8.0]
        @test call_exposed(r, "jl.bcast", Any[[1.0 2.0], [1.0, 2.0]]) == [1.0 2.0; 1.0 4.0]
        expose!(r, toyvec)
        @test call_exposed(r, "jl.toyvec", Any[[1.0 2.0]]) == 3.0      # row -> Vector
        @test call_exposed(r, "jl.toyvec", Any[5.0]) == 5.0            # cell -> Vector
        @test_throws ArgumentError call_exposed(r, "jl.nosuch", Any[])
        @test length(r) == 3 && r.version == 3
        @test tokens_equal("abc", "abc") && !tokens_equal("abc", "abd") && !tokens_equal("", "")
        @test startswith(friendly_error(ErrorException("boom"); io=devnull, backtrace=[]), "boom Julia REPL")
    end

    @testset "coercion of arguments" begin
        H = ToyHost()
        @test Core_.coerce_arg(H, Int32, 4.0) === Int32(4)
        @test Core_.coerce_arg(H, Integer, 4.0) === 4
        @test Core_.coerce_arg(H, Bool, 1.0) === true
        @test Core_.coerce_arg(H, Bool, 2.0) === 2.0
        @test Core_.coerce_arg(H, Symbol, "a") === :a
        @test Core_.coerce_arg(H, Char, "a") === 'a'
        @test Core_.coerce_arg(H, Union{Missing,Float64}, nothing) === missing
        @test Core_.coerce_arg(H, Matrix{Float64}, [1.0, 2.0]) == reshape([1.0, 2.0], 2, 1)
        @test Core_.coerce_arg(H, Vector{Int}, [1.0, 2.0]) == [1, 2]
        @test Core_.coerce_arg(H, Int, [1.0, 2.0]) == [1, 2]                # broadcast element-wise
        @test Core_.coerce_arg(H, Float64, "x") == "x"                      # left for the MethodError
    end

    @testset "arguments with type parameters, and values that don't fit" begin
        r = Registry(ToyHost())
        foreach(f -> expose!(r, f), (toyparam, toysame, toysmall, toyvec))
        call(name, args...) = call_exposed(r, "jl.$name", Any[args...])
        @test exposed_entry(r, "jl.toyparam").argtypes == [AbstractVector{T} where T<:Real]
        @test exposed_entry(r, "jl.toysame").argtypes == [Integer, Vector{T} where T<:Integer]
        @test call("toyparam", 5.0) == (Float64, 5.0)                       # a single cell
        @test call("toyparam", [1.0 2.0]) == (Float64, 3.0)
        @test call("toysame", 1.0, [2.0, 3.0]) === (Int, 6)                 # both arguments converted
        @test call("toysmall", 200.0) === 0xc8
        for x in (300.0, -1.0, 1e300)                                       # out of range: as it came
            @test_throws MethodError call("toysmall", x)
        end
        H = ToyHost()
        @test Core_.coerce_arg(H, Int, 1e20) === 1e20
        @test Core_.coerce_arg(H, Vector{Any}, [1.0]) isa Vector{Any}
        @test Core_.coerce_arg(H, Vector{Any}, 1.0) isa Vector{Any}
        @test Core_.coerce_arg(H, Vector{T} where T<:AbstractString, "a") == ["a"]
        C = CallFromCalc.CalcHost()
        for x in (1e20, -1e300, Inf, NaN), T in (Date, DateTime)
            @test Core_.coerce_arg(C, T, x) === x
        end
        @test Core_.coerce_arg(C, Date, 46369.0) == Date(2026, 12, 13)
        @test Core_.coerce_arg(C, Union{Missing,Float64}, "") === missing
        @test Core_.coerce_arg(C, Union{Missing,Float64}, ToyUnequal()) isa ToyUnequal
    end

    @testset "exposing functions while others are called" begin
        r = Registry(ToyHost())
        expose!(r, toyvec)
        done = Threads.Atomic{Bool}(false)
        readers = [Threads.@spawn begin
                       n = 0
                       while !done[]
                           call_exposed(r, "jl.toyvec", Any[[1.0, 2.0]]) == 3.0 || error("wrong answer")
                           n += length(exposed_list(r)); yield()
                       end
                       n
                   end for _ in 1:4]
        for k in 1:500
            expose!(r, toysmall; name="jl.f$k"); yield()
        end
        done[] = true
        @test all(t -> fetch(t) > 0, readers) && length(r) == 501
    end

    @testset "names in Calc and in the add-in" begin
        @test demangle(mangle("JL.σ_x2")) == "JL.σ_x2"
        @test mangle("JL.f_1") == "JL_1f_01"
        @test occursin(r"^[A-Za-z0-9_]+$", mangle("JL.😀é"))
        @test !occursin("__", mangle("a__b._"))
        @test CallFromCalc.sheet_name_of("jf" * mangle("JL.ab")) == "JL.ab"
    end

    @testset "functions exposed to Calc" begin
        empty!(REGISTRY)
        @test_throws ArgumentError expose_to_calc(toyf; name="A1")
        @test_throws ArgumentError expose_to_calc(toyf; name="JLEVAL")
        @test_throws ArgumentError expose_to_calc(toyf; name="1abc")
        @test_throws ArgumentError expose_to_calc(toyf; volatile=true)
        expose_to_calc(toyf)
        @test_throws ArgumentError expose_to_calc(toyvec; name="jl.TOYF")   # case-insensitive clash
        expose_to_calc(toyvec; name="JL.σ")
        @eval Main @calc weekday_(d::Dates.Date) = Dates.dayname(d)
        @test Core_.call_exposed(REGISTRY, "JL.weekday_", Any[46369.0]) == "Sunday"
        fs = sheet_functions()
        @test [f.display for f in fs] == ["JLEVAL", "JLCALL", "JL", "JLERROR", "JL.TOYF", "JL.WEEKDAY_", "JL.Σ"]
        @test fs[5].method == "jfJL_1toyf" && fs[5].params[2] == ("pn", "n", "Optional. The power.")
        rdb = String(rdb_bytes([addin_interface()]))
        @test occursin("jfJL_1toyf", rdb) && occursin("jfJL_1_x3c3z", rdb)
        recs = split(functions_table(), '\x1e')
        @test length(recs) == 7
        @test split(recs[5], '\x1f') == ["jfJL_1toyf", "JL.TOYF", "Toy function.", "", "x", "the value.", "n", "Optional. The power."]
        @test split(recs[4], '\x1f') == ["jlError", "JLERROR", "The last error in Julia, with its stack trace.", ""]
        expose_to_calc(toyf; name="JL.toyasync", async=true)
        rec = only(filter(r -> startswith(r, "jfJL_1toyasync"), split(functions_table(), '\x1e')))
        @test split(rec, '\x1f')[4] == "a"
        expose_to_calc(toymodel; handle=true)
        @test endswith(Core_.exposed_entry(REGISTRY, "JL.toymodel").description, "Returns a handle.")
        expose_to_calc(toymodel; name="JL.toyasyncmodel", handle=true, async=true)
        rec = only(filter(r -> startswith(r, "jfJL_1toyasyncmodel"), split(functions_table(), '\x1e')))
        @test split(rec, '\x1f')[4] == "ah"
        empty!(REGISTRY)
    end
end

@testset verbose=VERBOSE "Handles                                       " begin
    s = HandleStore(; threshold=3)
    local h1, h2        # made in the first testset, swept in the second

    @testset "store, look up and resolve" begin
        h1 = store_handle!(s, [1, 2]; key=:a)
        @test occursin(r"^jl:Array#1@[A-Za-z0-9]{4}$", h1)
        @test is_handle_text(h1) && !is_handle_text("jl:x") && !is_handle_text(1.0)
        @test lookup_handle(s, h1) == [1, 2]
        @test memo_handle(s, :a) == h1 && memo_handle(s, :b) === nothing
        m = Matrix{Any}(undef, 2, 2); m[1, 1] = h1; m[1, 2] = "x"; m[2, 1] = 2.0; m[2, 2] = ""
        r = resolve_handles(s, m)
        @test r[1, 1] == [1, 2] && r[1, 2] == "x" && r[2, 1] == 2.0 && m[1, 1] == h1
        @test resolve_handles(s, [1.0, 2.0]) == [1.0, 2.0]
        other = replace(h1, r"@.*" => "@zzzz")
        @test_throws ArgumentError lookup_handle(s, other)      # another session
        @test !free_handle!(s, other)
        h2 = store_handle!(s, ToyModel(2.0); key=:b)
        @test startswith(h2, "jl:ToyModel#2@")
        Core_.handle_label(m::ToyModel) = "Toy $(m.scale)"         # cleaned: no spaces
        @test startswith(store_handle!(s, ToyModel(3.0)), "jl:Toy_3.0#3@")
        @test handle_count(s) == 3 && size(handle_list(s)) == (4, 2)
    end

    @testset "sweep and free" begin
        # mark and sweep: only h1 is asked for during the sweep
        @test sweep_wanted(s)
        sweep_begin!(s)
        @test !sweep_wanted(s)
        @test memo_handle(s, :a) == h1
        h4 = store_handle!(s, 4.0)                                 # created during the sweep: kept
        @test sweep_end!(s) == 2
        @test handle_count(s) == 2 && lookup_handle(s, h4) == 4.0
        @test memo_handle(s, :b) === nothing
        @test_throws ArgumentError lookup_handle(s, h2)
        @test !sweep_wanted(s)                                     # 2 < max(3, 2*2)
        store_handle!(s, 5.0); store_handle!(s, 6.0)
        @test sweep_wanted(s)
        @test free_handle!(s, h1) && !free_handle!(s, h1)
        @test handle_clear!(s) == 3 && handle_count(s) == 0
        # a memo key used again for a new object points at the new one only
        a = store_handle!(s, 1; key=:k); b = store_handle!(s, 2; key=:k)
        @test memo_handle(s, :k) == b
        sweep_begin!(s); memo_handle(s, :k); @test sweep_end!(s) == 1
        n = handle_count(s); sweep_begin!(s); @test sweep_abort!(s) === nothing
        @test handle_count(s) == n && sweep_end!(s) == 0            # aborted: nothing freed, not sweeping
        # a sweep whose end never came does not stop later ones for ever
        s2 = HandleStore(; threshold=1); store_handle!(s2, 1)
        sweep_begin!(s2); @test !sweep_wanted(s2)
        s2.sweep_started -= 2 * Core_.SWEEP_TIMEOUT
        @test sweep_wanted(s2)
    end

    @testset "a session for each Julia" begin
        # each Julia gets its own handle session (not one fixed when the package was precompiled)
        sessions = Set(readchomp(`$(Base.julia_cmd()) --project=$(pkgdir(CallFromCalc)) --startup-file=no -e
                                   'using CallFromCalc; print(CallFromCalc.HANDLES.session)'`) for _ in 1:2)
        @test length(sessions) == 2
    end
end

@testset verbose=VERBOSE "Add-in and extension                          " begin
    @testset "exported and public names" begin
        for f in (:installme, :uninstall, :status)
            @test !Base.isexported(CallFromCalc, f) && isdefined(CallFromCalc, f)
            VERSION >= v"1.11" && @test Base.ispublic(CallFromCalc, f)
        end
        # those that CallFromExcel has too, by the same names, then ours
        @test all(f -> Base.isexported(CallFromCalc, f), (:stop_server, :server_status, :display_results,
                  :last_question, :last_answer, :answer_again, :serve, :args_from_calc, :register_functions, :expose_to_calc))
        @test !any(f -> isdefined(CallFromCalc, f), (:install, :stop))
    end

    @testset "native library" begin
        out = joinpath(pkgdir(CallFromCalc), "native", "out")
        for (plat, arch) in ("windows_x86_64" => "x86_64", "linux_x86_64" => "x86_64",
                             "macosx_x86_64" => "x86_64", "macosx_aarch64" => "aarch64")
            f = joinpath(out, plat, CallFromCalc.native_library_name(plat))
            isfile(f) && @test CallFromCalc.binary_arch(f) == arch
        end
        @test CallFromCalc.binary_arch(@__FILE__) === nothing
        @test CallFromCalc.native_library_name("macosx_aarch64") == "callfromcalc.uno.dylib"
        withenv("CALLFROMCALC_NATIVE_LIBRARY" => "/x/y.so") do
            @test CallFromCalc.native_library("linux_x86_64") == "/x/y.so"
        end
        @test_throws ErrorException withenv(() -> CallFromCalc.native_library("nowhere_x"), "CALLFROMCALC_NATIVE_LIBRARY" => nothing)
        @test string(CallFromCalc.binary_platform("linux_x86_64")) == string(Base.BinaryPlatforms.Platform("x86_64", "linux"; libc="glibc"))
        @test CallFromCalc.binary_platform("nowhere_x") === nothing
        # The released add-ins (Artifacts.toml) must have been built from this source: a
        # protocol change needs a new add-in release (.github/workflows/release-addin.yml).
        root = dirname(@__DIR__)
        if isfile(CallFromCalc.artifacts_toml())
            recorded = split(read(joinpath(root, "native", "addin-source.sha256"), String))[1]
            @test recorded == bytes2hex(CallFromCalc.sha256(replace(read(joinpath(root, "native", "callfromcalc.c"), String), "\r\n" => "\n")))   # as checked out on Windows, too
            lib = CallFromCalc.artifact_library(CallFromCalc.host_platform())
            @test lib !== nothing && isfile(lib)
        end
    end

    @testset "a launcher that hangs is stopped with what it started" begin
        # As LibreOffice's unopkg does, the launcher starts another program and waits for it. That
        # one writes to a file for as long as it lives (a minute at most). The launcher is a shell
        # script, as a Julia process on Windows would take its child with it when killed.
        dir = mktempdir()
        beat, child = joinpath.(dir, ("beat", "child.jl"))
        launcher = joinpath(dir, Sys.iswindows() ? "launcher.bat" : "launcher.sh")
        write(child, "for _ in 1:600; open(io -> write(io, '.'), ARGS[1], \"a\"); sleep(0.1); end")
        command = join(("\"$arg\"" for arg in `$(Base.julia_cmd()) --startup-file=no $child $beat`), " ")
        write(launcher, Sys.iswindows() ? "@$command\r\n@exit /b 0\r\n" : "$command\ntrue\n")
        lo = CallFromCalc.LibreOffice(dir, :installed, "test",
                                      Sys.iswindows() ? `cmd /c $launcher` : `sh $launcher`, ``)
        @test_throws "did not finish" CallFromCalc._unopkg(lo, `list`; timeout=12, capture=true)
        @test isfile(beat)                                      # it had started
        sleep(1)
        size = filesize(beat)
        sleep(1.5)
        @test filesize(beat) == size                            # and is no longer running
    end

    @testset "configuration and launch" begin
        cfg = CallFromCalc.addin_config(; comms_dir="/c d", launch=["julia", "-e", "1"])
        @test cfg == "comms_dir=/c d\nlaunch=julia\x1f-e\x1f1\n"
        @test_throws ErrorException CallFromCalc.addin_config(; comms_dir="a\nb")
        cmd = CallFromCalc.launch_command(; startup=@__FILE__)
        @test isfile(cmd[1]) && cmd[end-1] == "-e" && occursin("serve_launched(", cmd[end]) && occursin("runtests.jl", cmd[end])
        @test any(startswith("--project="), cmd)
        @test !occursin("adhoc", cmd[end])                      # on unless turned off
        off = CallFromCalc.launch_command(; startup=@__FILE__, adhoc=false)[end]
        @test endswith(off, "; adhoc=false)") && Meta.parseall(off).head === :toplevel
        @test endswith(CallFromCalc.launch_command(; adhoc=false)[end], "serve_launched(nothing; adhoc=false)")
        @test "--threads=auto,1" in cmd
        # what register_functions keeps: the options, read back from the settings
        options(; launch=true, kw...) = CallFromCalc.installed_options("version=0.0.4\n" *
            CallFromCalc.addin_config(; comms_dir="/c", launch=launch ? CallFromCalc.launch_command(; kw...) : String[]))
        @test options() == (launch=true, startup=nothing, adhoc=true)
        @test options(adhoc=false) == (launch=true, startup=nothing, adhoc=false)
        odd = abspath(joinpath("a \"b\" \$c", "é; adhoc=false).jl"))
        @test options(startup=odd) == (launch=true, startup=odd, adhoc=true)
        @test options(startup=odd, adhoc=false) == (launch=true, startup=odd, adhoc=false)
        @test options(launch=false) == (launch=false,)
        @test CallFromCalc._process_alive(getpid())
        @test CallFromCalc._profile_args("/p") == [Sys.iswindows() ? "-env:UserInstallation=file:///" * replace(abspath("/p"), '\\' => '/') :
                                                  "-env:UserInstallation=file:///p"]
        @test endswith(CallFromCalc._file_url("/a b/é"), "/a%20b/%C3%A9")
        lo = try CallFromCalc.find_libreoffice() catch; nothing end
        if lo !== nothing      # only where LibreOffice is installed
            @test startswith(lo.platform, CallFromCalc._os_name())
            st = CallFromCalc.status(; io=devnull)
            @test st.libreoffice.program == lo.program && st.libreoffice.platform == lo.platform
        end
    end

    @testset "zip" begin
        @test crc32(codeunits("123456789")) == 0xcbf43926   # the standard check value
        z = zip_bytes(["a.txt" => Vector{UInt8}("hello"), "d/b.bin" => UInt8[0, 1, 2]])
        @test z[1:4] == [0x50, 0x4b, 0x03, 0x04]
        @test z[end-21:end-18] == [0x50, 0x4b, 0x05, 0x06]
        @test occursin("hello", String(copy(z)))
    end

    @testset "type library" begin
        rdb = rdb_bytes([addin_interface()])
        @test rdb[1:8] == UInt8['U', 'N', 'O', 'I', 'D', 'L', 0xff, 0x00]
        @test occursin("jlEval", String(copy(rdb)))
        @test occursin("jlCall", String(copy(rdb)))
    end
end

@testset verbose=VERBOSE "Server                                        " begin
    dir = mktempdir()
    CallFromCalc.comms_folder(dir)
    serve(false; port=28800)
    # The add-in's request for each worksheet function; `eval_cell` is =JLEVAL(expression).
    eval_cell(url, hdr, expr; post=HTTP.post, kw...) = post("$url/invoke", hdr, encode_call("jlEval", expr); kw...)
    try
        lines = readlines(joinpath(dir, "Port.txt"))
        port = parse(Int, lines[1])
        @test lines[2] == session_token[]
        @test lines[4] == server_token[]
        url = "http://127.0.0.1:$port"
        hdr = ["X-CallFromCalc-Token" => session_token[]]

        @testset "JLEVAL and ping" begin
            r = eval_cell(url, hdr, "1+1")
            @test decode_value(r.body) == 2.0
            @test HTTP.header(r, "X-CallFromCalc-Server") == server_token[]
            @test decode_value(eval_cell(url, hdr, "\"a\" * \"b\"").body) == "ab"
            @test eval_cell(url, hdr, "error(\"boom\")"; post=quiet_post).body[1] == UInt8('X')
            @test String(HTTP.post("$url/ping", hdr, "").body) == "CallFromCalc"
        end

        @testset "JLCALL" begin
            jlcall(args...; post=HTTP.post) = post("$url/invoke", hdr, encode_call("jlCall", args...)).body
            @test decode_value(jlcall("sum", [1.0, 2.0, 3.5])) == 6.5
            @test decode_value(jlcall("x -> 2x", 21.0)) == 42.0
            @test jlcall("nosuchfunction", 1.0; post=quiet_post)[1] == UInt8('X')
            @test quiet_post("$url/invoke", hdr, UInt8[1, 2, 3]).body[1] == UInt8('X')   # malformed request
        end

        @testset "more than 64 MiB" begin                            # HTTP.jl 2's default limit
            @test decode_value(HTTP.post("$url/invoke", hdr, encode_call("jlCall", "length", zeros(9_000_000))).body) == 9.0e6
        end

        @testset "null date" begin
            d = eval_cell(url, [hdr; "X-CallFromCalc-NullDate" => "1904-01-01"], "Dates.Date(1904,1,2)").body
            @test decode_value(d) == 1.0
            @test decode_value(eval_cell(url, hdr, "Dates.Date(1899,12,31)").body) == 1.0
        end

        @testset "number formats, if the add-in asks" begin
            body(h) = eval_cell(url, [hdr; h], "Dates.Date(1899,12,31)").body
            f = "X-CallFromCalc-Formats" => "1"
            @test body(f)[1:2] == UInt8['F', 0x01] && body(Pair{String,String}[])[1] == UInt8('D')
            @test body([f, "X-CallFromCalc-Async" => "1"])[1] == UInt8('F')
            @test decode_value(body([f, "X-CallFromCalc-NullDate" => "1899-12-31"])) == 0.0
        end

        @testset "a different version of the add-in" begin
            message(v, expr) = String(eval_cell(url, [hdr; "X-CallFromCalc-Version" => v], expr; post=quiet_post).body)
            @test occursin("extension is version 0.0.1", message("0.0.1", "error(\"boom\")"))
            @test !occursin("extension is version", message(string(pkgversion(CallFromCalc)), "error(\"boom\")"))
            @test message("0.0.1", "\"fine\"") == String(encode_value("fine"))           # only failures
        end

        # /invoke: what the add-in sends
        inv(m, args...) = decode_value(HTTP.post("$url/invoke", hdr, encode_call(m, args...)).body)

        @testset "invoke" begin
            @test inv("jlEval", "1+1") == 2.0
            @test inv("jlCall", "+", 1.0, 2.0) == 3.0
            @test inv("jlCall", "sqrt.", [4.0, 9.0]) == [2.0, 3.0]
            expose_to_calc(toyf)
            @test inv("jl", "JL.toyf", 3.0) == 9.0
            @test inv("jl", "toyf", 3.0) == inv("jl", "TOYF", 3.0) == 9.0      # without the prefix
            expose_to_calc(toyvec; name="toyf")                              # an exact name comes first
            @test inv("jl", "toyf", [1.0, 2.0]) == 3.0 && inv("jl", "JL.toyf", 3.0) == 9.0
            delete!(REGISTRY.entries, "toyf")
            @test inv("jf" * mangle("JL.toyf"), 3.0, nothing) == 9.0
            b = quiet_post("$url/invoke", hdr, encode_call("jl", "JL.nosuch")).body
            @test b[1] == UInt8('X') && occursin("`JL.nosuch` isn't exposed", String(b[6:end]))
            err = inv("jlError")
            @test startswith(err, "JL.nosuch(args_from_calc...)") && occursin("isn't exposed", err)
            @test HTTP.post("$url/invoke", hdr, encode_call("jlEval")).body[1] == UInt8('X')
            @test HTTP.post("$url/invoke", hdr, encode_call("whatever")).body[1] == UInt8('X')
        end

        # the record of the last call, for the REPL
        @testset "repeating the last call" begin
            @test inv("jlEval", "a_ = 1; a_ + 1") == 2.0
            @test last_question == "a_ = 1; a_ + 1" && last_answer == 2 && isempty(args_from_calc) && answer_again() == 2
            for (fn, question, answer) in (("sqrt.", "sqrt.(args_from_calc...)", [2.0, 3.0]), ("x -> 2x", "(x -> 2x)(args_from_calc...)", [8.0, 18.0]),
                                           ("+", "(+)(args_from_calc...)", [4.0, 9.0]), ("Base.sum", "Base.sum(args_from_calc...)", 13.0))
                @test inv("jlCall", fn, [4.0, 9.0]) == answer
                @test last_question == question && last_answer == answer && answer_again() == answer
            end
            expose_to_calc(toyf)                                             # as the function gets them
            @test inv("jl", "toyf", 3.0, 3.0) == 27.0
            @test last_question == "toyf(args_from_calc...)" && args_from_calc == [3.0, 3] && args_from_calc[2] isa Int
            @test answer_again() == 27.0
            expose_to_calc(toywhole; broadcast=[:x])                         # one argument whole
            @test inv("jl", "toywhole", [1.0 2.0], [1.0, 2.0]) == [4.0, 5.0]
            @test last_question == "toywhole.(args_from_calc...)" && answer_again() == [4.0, 5.0]
            quiet_post("$url/invoke", hdr, encode_call("jl", "toyf", "a"))   # an error: the cell's message
            @test last_answer isa String && startswith(last_answer, "MethodError") && last_question == "toyf(args_from_calc...)"
            @test_throws MethodError answer_again()
            # asynchronous calls leave the record alone
            q, a = last_question, last_answer
            HTTP.post("$url/invoke", [hdr; "X-CallFromCalc-Async" => "1"], encode_call("jlEval", "1+1"))
            @test last_question == q && last_answer == a
            @test !display_results() && display_results(true) === nothing && display_results()
            display_results(false)
            @test server_status() == (running=true, pid=0, port=port, display_results=false)
            empty!(REGISTRY)
        end

        # handles: memoised by the arguments, passed to other functions, swept
        @testset "handles" begin
            expose_to_calc(toymodel; handle=true)
            expose_to_calc(toyapply)
            toycount[] = 0
            mk = "jf" * mangle("JL.toymodel")
            h = inv(mk, 2.0)
            @test startswith(h, "jl:ToyModel#") || startswith(h, "jl:Toy_2.0#")
            @test inv(mk, 2.0) == h && toycount[] == 1              # same arguments: same handle
            @test inv("jl", "JL.toymodel", 2.0) != h                 # another call, another key
            h3 = inv(mk, 3.0)
            @test inv("jf" * mangle("JL.toyapply"), h, 5.0) == 10.0
            @test inv("jlCall", "toyapply", h3, 1.0) == 3.0
            # handles and data are separate: handle=true gives a handle even for a result that
            # has a form on a worksheet, and expanding the handle gives that form
            expose_to_calc(toytable; handle=true)
            expose_to_calc(toytable; name="JL.toytabledata")
            expose_to_calc(toydict; handle=true)
            ht = inv("jl", "JL.toytable", 2.0)
            @test ht isa String && startswith(ht, "jl:NamedTuple#")
            @test startswith(inv("jl", "JL.toydict", 2.0), "jl:Dict#")
            @test inv("jlCall", "identity", ht) == inv("jl", "JL.toytabledata", 2.0) == Any["n" "z"; 1.0 "1+1i"; 2.0 "2+1i"]
            @test inv("jlCall", "t -> sum(t.n)", ht) == 3.0                 # Julia gets the object
            h = inv(mk, 2.0)                                               # (as the registry changed)
            h3 = inv(mk, 3.0)
            toycount[] = 3
            n0 = handle_count()
            r = HTTP.post("$url/invoke", hdr, encode_call(mk, 2.0))
            @test HTTP.header(r, "X-CallFromCalc-Sweep", "") == ""
            sweep_handles()
            r = HTTP.post("$url/invoke", hdr, encode_call(mk, 2.0))
            @test HTTP.header(r, "X-CallFromCalc-Sweep") == "1"
            @test String(HTTP.post("$url/sweep-begin", hdr, "").body) != ""
            @test HTTP.header(eval_cell(url, hdr, "1"), "X-CallFromCalc-Sweep", "") == ""
            @test inv(mk, 2.0) == h                                   # "recalculation" asks for h only
            @test String(HTTP.post("$url/sweep-end", hdr, "").body) == string(n0 - 1)
            @test handle_count() == 1
            b = quiet_post("$url/invoke", hdr, encode_call("jlCall", "toyapply", h3, 1.0)).body
            @test b[1] == UInt8('X') && occursin("not found", String(b[6:end]))
            @test inv(mk, 3.0) != h3 && toycount[] == 4                # made again
            # /touch (the add-in, during a sweep, for an asynchronous handle function): marks the
            # handle the same call made, without calling the function
            h5 = inv(mk, 5.0); n5 = toycount[]
            HTTP.post("$url/sweep-begin", hdr, "")
            @test HTTP.post("$url/touch", hdr, encode_call(mk, 5.0)).status == 200
            @test HTTP.post("$url/touch", hdr, encode_call("jfnosuch", 1.0)).status == 200   # ignored
            HTTP.post("$url/sweep-end", hdr, "")
            @test toycount[] == n5 && inv(mk, 5.0) == h5 && toycount[] == n5   # kept, not remade
        end

        @testset "asynchronous requests" begin
            expose_to_calc(toyslow; async=true)
            ah = [hdr; "X-CallFromCalc-Async" => "1"; "X-CallFromCalc-NullDate" => "1904-01-01"]
            t = @async decode_value(HTTP.post("$url/invoke", ah, encode_call("jf" * mangle("JL.toyslow"), 4.0)).body)
            sleep(0.1)
            t0 = time()
            @test inv("jlEval", "1+1") == 2.0
            @test time() - t0 < 0.3 || Threads.nthreads(:default) + Threads.nthreads(:interactive) < 2
            @test fetch(t) == 8.0
            d = HTTP.post("$url/invoke", ah, encode_call("jlEval", "Dates.Date(1904,1,2)")).body
            @test decode_value(d) == 1.0                              # null date reaches the other thread
            empty!(REGISTRY)
            n, bad = concurrency_errors(port, session_token[])
            @test n > 100
            @test bad == String[]                                     # each reply is its own request's
        end

        @testset "ad hoc calls turned off" begin
            serve(false; port=28800, adhoc=false)                      # new port and tokens
            url2 = "http://127.0.0.1:$(CallFromCalc._port[])"
            hdr2 = ["X-CallFromCalc-Token" => session_token[]]
            post2(path, body) = HTTP.post("$url2$path", hdr2, body).body
            refused(b, what) = b[1] == UInt8('X') && occursin("$what is turned off", String(b[6:end]))
            expose_to_calc(toyf)
            toycount[] = 0
            @test refused(post2("/invoke", encode_call("jlEval", "toycount[] += 1")), "JLEVAL")
            @test refused(post2("/invoke", encode_call("jlCall", "x -> toycount[] += 1", 1.0)), "JLCALL")
            for path in ("/eval", "/call")                             # there is no other way in
                @test HTTP.post("$url2$path", hdr2, "toycount[] += 1"; status_exception=false).status == 404
            end
            @test toycount[] == 0                                      # nothing ran
            # exposed functions still work, by either route, and so does JLERROR
            @test decode_value(post2("/invoke", encode_call("jl", "JL.toyf", 3.0))) == 9.0
            @test decode_value(post2("/invoke", encode_call("jf" * mangle("JL.toyf"), 3.0))) == 9.0
            @test decode_value(post2("/invoke", encode_call("jlError"))) isa String
            # JL calls only exposed functions: it doesn't evaluate the name
            b = quiet_post("$url2/invoke", hdr2, encode_call("jl", "sum", 1.0)).body
            @test b[1] == UInt8('X') && occursin("isn't exposed", String(b[6:end]))
            empty!(REGISTRY)
            serve(false; port=28800)                                   # on again by default
            url = "http://127.0.0.1:$(CallFromCalc._port[])"
            hdr = ["X-CallFromCalc-Token" => session_token[]]
            @test inv("jlEval", "1+1") == 2.0
        end

        @testset "refused requests" begin
            @test eval_cell(url, ["X-CallFromCalc-Token" => "wrong"], "1"; status_exception=false).status == 409
            @test eval_cell(url, [], "1"; status_exception=false).status == 409
            @test HTTP.get("$url/invoke", hdr; status_exception=false).status == 405
            @test eval_cell(url, [hdr; "Origin" => "http://evil"], "1"; status_exception=false).status == 403
            @test HTTP.post("$url/nope", hdr, ""; status_exception=false).status == 404
        end
    finally
        stop_server()
    end
    @test !isfile(joinpath(dir, "Port.txt"))
    @test server_status().port == 0 && !server_status().running

    @testset "a new Julia starts afresh, and removes its port file when it exits" begin
        # not with what the precompile workload left in the package image
        code = """
            using CallFromCalc
            print((last_question, last_answer, length(args_from_calc), server_status(), CallFromCalc.comms_folder() == ENV["CALLFROMCALC_COMMS_DIR"]))
            serve(false; port=28900)
            print(isfile(joinpath(ENV["CALLFROMCALC_COMMS_DIR"], "Port.txt")))"""
        cmd = addenv(`$(Base.julia_cmd()) --project=$(pkgdir(CallFromCalc)) --startup-file=no -e $code`, "CALLFROMCALC_COMMS_DIR" => dir)
        @test read(pipeline(cmd; stderr=devnull), String) ==
              string(("", nothing, 0, (running=false, pid=0, port=0, display_results=false), true)) * "true"
        @test !isfile(joinpath(dir, "Port.txt"))
    end
end
