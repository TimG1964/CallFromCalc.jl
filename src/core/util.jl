# Small host-independent helpers.
# Provenance: friendly_error and tokens_equal adapted from CallFromExcel.jl src/comms.jl
# (https://github.com/PGS62/CallFromExcel.jl, MIT, (c) Philip Swannell).

"""
    friendly_error(e; io=stdout, backtrace=catch_backtrace())::String

Prints the full error and its stack trace to `io` (the REPL), and returns a one-line summary for
the cell: the error's first two lines, at most 500 characters, then "Julia REPL has more details
and stacktrace". Call it in a `catch` block.
"""
function friendly_error(e; io::IO=stdout, backtrace=catch_backtrace())
    print(io, "\n")
    showerror(io, e, backtrace)
    print(io, "\n\n")
    lines = split(sprint(showerror, e), '\n')
    desc = join(filter(!isempty, strip.(first(lines, 2))), ' ')
    length(desc) > 500 && (desc = first(desc, 500) * "...")
    "$desc Julia REPL has more details and stacktrace"
end

"""
    full_error(e, backtrace)::String

The error message and stack trace as the REPL shows them, for `=JLLASTERROR()`.
"""
full_error(e, backtrace) = sprint((io, x) -> showerror(io, x, backtrace), e; context=:limit => true)

"Constant-time comparison of two tokens, so that response timing reveals nothing about them."
function tokens_equal(a::AbstractString, b::AbstractString)
    x, y = codeunits(a), codeunits(b)
    (isempty(y) || length(x) != length(y)) && return false
    diff = 0x00
    for i in eachindex(x, y)
        diff |= xor(x[i], y[i])
    end
    diff == 0x00
end
