# TEST FIXTURE for Phase 4: functions returning handles, and asynchronous functions.
using CallFromODS

const made = Ref(0)        # how many models were built
const slowcalls = Ref(0)   # how many times slowdouble ran

struct Model
    scale::Float64
end
CallFromODS.SheetBridgeCore.handle_label(::Model) = "Model"

"""
    makemodel(scale)

A model, kept in Julia.

# Arguments
- `scale`: what the model multiplies by.
"""
@calc handle=true function makemodel(scale::Float64)
    made[] += 1
    Model(scale)
end

"Apply a model to a number."
@calc apply(m::Model, x::Float64) = m.scale * x

"Doubles x, slowly (3 seconds)."
@calc async=true function slowdouble(x::Float64)
    slowcalls[] += 1
    sleep(3)
    2x
end

"Fails, slowly."
@calc async=true slowfail(x::Float64) = (sleep(1); error("slow failure with x = $x"))

"1..n as a column, slowly."
@calc async=true slowvec(n::Int) = (sleep(1); collect(1.0:n))

"A model, slowly: async and handle together."
@calc async=true handle=true slowmodel(scale::Float64) = (sleep(1); Model(scale))

handle_sweep_threshold(5)
