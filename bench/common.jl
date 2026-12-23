# Shared by the benchmark scripts.
using Printf

median_(v) = (s = sort(v); n = length(s); isodd(n) ? s[(n+1)÷2] : (s[n÷2] + s[n÷2+1]) / 2)

"Times of `runs` calls of `f`, in ms, after one that isn't counted, with a garbage collection before each."
function times_ms(f; runs=7)
    f()
    map(1:runs) do _
        GC.gc()
        t = time_ns()
        f()
        (time_ns() - t) / 1e6
    end
end

"What a result depends on, for the top of each report."
function machine(packages...)
    cpu = strip(first(Sys.cpu_info()).model)
    println("$cpu, $(Sys.CPU_THREADS) threads, $(round(Int, Sys.total_memory() / 2^30)) GB; $(Sys.KERNEL); ",
            "Julia $VERSION, --threads=$(Threads.nthreads(:default)),$(Threads.nthreads(:interactive))")
    println(join(("$(nameof(p)) $(pkgversion(p))" for p in packages), ", "))
end
