"""
    CallFromCalc

Call Julia from LibreOffice Calc worksheet functions.

`serve()` starts a local HTTP server, and the CallFromCalc Calc add-in's `=JLEVAL("1+1")`,
`=JLCALL("f"; A1:B10; ...)` and `@calc` functions call it.

Provenance: parts are adapted from CallFromExcel.jl (https://github.com/PGS62/CallFromExcel.jl,
MIT licence, (c) Philip Swannell); see LICENSE. Each such file says what in its header:
`server.jl`, `codec.jl`, `expose.jl`, `core/` (`registry.jl`, `docstrings.jl`, `handles.jl`,
`util.jl`) and `native/callfromcalc.c`.
"""
module CallFromCalc

using HTTP
using Random: RandomDevice, randstring
using Sockets
using Dates
using SHA: sha256
import Artifacts, Pkg
import DataAPI, Tables
using PrecompileTools: @setup_workload, @compile_workload
import Logging

export serve, CalcError, ERR_NA, ERR_NUM, ERR_VALUE, ERR_DIV0,
       @calc, expose_to_calc, register_functions,
       handle_count, handle_list, sweep_handles, handle_sweep_threshold

# Part of the API, but not exported, as other packages may use such general names: call them as
# CallFromCalc.install() and so on. (`public` needs Julia 1.11, and 1.10 can't parse it.)
VERSION >= v"1.11" && eval(Meta.parse("public install, uninstall, status, stop"))

# Host-independent parts, kept apart so that they can become a package shared with
# CallFromExcel.jl: see core/SheetBridgeCore.jl.
include("core/SheetBridgeCore.jl")
using .SheetBridgeCore: friendly_error, tokens_equal

include("codec.jl")
include("expose.jl")
include("server.jl")
include("UnoidlWriter.jl")
include("libreoffice.jl")
include("extension.jl")
include("precompile.jl")

# HANDLES is made while the package is precompiled, so its session tag would be the same in
# every Julia: a handle left in a cell from an earlier Julia would then name a different
# object here, instead of being reported as gone. Give each Julia its own.
function __init__()
    SheetBridgeCore.handle_clear!(HANDLES)
    HANDLES.session = randstring(RandomDevice(), 4)
end

end
