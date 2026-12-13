# Byte-for-byte comparison of UnoidlWriter output with unoidl-write's output for
# experiment 003's XCTest_v1.idl and XCTest_v2.idl, plus a v3 with methods the C
# component has never seen (for the live LibreOffice test).
#
# Usage: julia test_writer.jl <ref-v1.rdb> <ref-v2.rdb> <banner> <out-dir>
using Test
include(joinpath(@__DIR__, "UnoidlWriter.jl"))
using .UnoidlWriter

ref_v1, ref_v2, lo_version, outdir = ARGS
banner = "\0** Created by LibreOffice $lo_version unoidl-write **\0"

P(n, t) = UnoParam(n, t)
const BASE = [
    UnoMethod("cTest", "double", [P("x", "double")]),
    UnoMethod("cEcho", "string", [P("x", "any")]),
    UnoMethod("cVarargs", "string", [P("fn", "string"), P("args", "[]any")]),
    UnoMethod("dynAlpha", "double", [P("x", "double")]),
    UnoMethod("dynBeta", "string", [P("s", "string"), P("x", "any")]),
]
const V2_EXTRA = [
    UnoMethod("dynGamma", "any", [P("a", "any"), P("b", "any"), P("c", "double")]),
    UnoMethod("dynDelta", "string", [P("rest", "[]any")]),
]
# v3: methods the C component was never compiled for, generated only by Julia.
const V3_EXTRA = [
    UnoMethod("dynEpsilon", "double", [P("a", "double"), P("b", "double"), P("c", "any")]),
    UnoMethod("dynZeta", "string", [P("label", "string"), P("values", "[][]any"), P("more", "[]any")]),
]
iface(methods) = [UnoInterface("org.julialang.callfromods.ctest.XCTest", methods)]

@testset "UnoidlWriter vs unoidl-write" begin
    v1 = rdb_bytes(iface(BASE); banner)
    v2 = rdb_bytes(iface(vcat(BASE, V2_EXTRA)); banner)
    r1, r2 = read(ref_v1), read(ref_v2)
    @test length(v1) == length(r1)
    @test v1 == r1
    @test v2 == r2
    if v2 != r2
        i = findfirst(k -> k > length(r2) || v2[k] != r2[k], eachindex(v2))
        @info "first difference at byte offset $(i - 1)" ours = v2[max(1, i - 8):min(end, i + 8)] theirs = r2[max(1, i - 8):min(end, i + 8)]
    end
    @test_throws ArgumentError rdb_bytes([UnoInterface("a.b.Café", BASE)])
end

write_rdb(joinpath(outdir, "julia-v2.rdb"), iface(vcat(BASE, V2_EXTRA)))
write_rdb(joinpath(outdir, "julia-v3.rdb"), iface(vcat(BASE, V2_EXTRA, V3_EXTRA)))
# Two interfaces in different modules, to exercise nested/sibling module Maps.
write_rdb(joinpath(outdir, "julia-multi.rdb"), [
    UnoInterface("org.julialang.callfromods.ctest.XCTest", BASE),
    UnoInterface("org.julialang.callfromods.ctest.XOther", V3_EXTRA),
    UnoInterface("org.julialang.other.XThird", V2_EXTRA),
])
println("wrote julia-v2.rdb, julia-v3.rdb, julia-multi.rdb to ", outdir)
