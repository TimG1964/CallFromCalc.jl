# TEST FIXTURE for Phase 5: the startup file that Julia started by the add-in includes.
using CallFromODS

"Twice x."
@calc twice(x::Float64) = 2x
