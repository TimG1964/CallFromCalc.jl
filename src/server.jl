# The local HTTP server that the Calc add-in talks to.
#
# Provenance: adapted from CallFromExcel.jl's src/comms.jl (MIT, (c) Philip Swannell):
# start_server, _reject_request, warm_up and the port-file scheme (friendly_error and
# tokens_equal moved to core/util.jl). Differences, deliberate:
#   * Header names are X-CallFromCalc-Token / X-CallFromCalc-Server.
#   * One port file per user (<comms folder>/Port.txt), not one per host process: in Phase 1
#     the user starts the server from the REPL, and Julia does not know LibreOffice's PID.
#   * Endpoints /invoke (what the add-in uses), /eval, /call (for debugging) and /ping; requests and replies use the binary codec in codec.jl.
#
# Port file, one item per line: port, session token, package version, server token.
# The add-in sends the session token with every request (so only someone who can read the
# user's temp folder can call Julia) and checks the server token in every reply (so a
# different program that later takes over the port is not believed).

const _server = Ref{Any}(nothing)
const _port = Ref(0)
const session_token = Ref("")
const server_token = Ref("")
const _show_results = Ref(false)
const _adhoc = Ref(true)          # may JLEVAL and JLCALL (and /eval and /call) run code? See serve.
const _atexit_registered = Ref(false)
const commsfolder = Ref("")

"""
    comms_folder()::String

The folder holding the port file: `ENV["CALLFROMCALC_COMMS_DIR"]` if set, else
`@CallFromCalc` in the temp folder on Windows and macOS, and `~/.cache/CallFromCalc` on Linux
(which a Flatpak LibreOffice can see, unlike /tmp). `CallFromCalc.install()` writes it into the add-in's
settings; without them, the add-in uses the same rule.
"""
function comms_folder()
    isempty(commsfolder[]) || return commsfolder[]
    d = get(ENV, "CALLFROMCALC_COMMS_DIR", "")
    isempty(d) || return d
    Sys.islinux() ? joinpath(homedir(), ".cache", "CallFromCalc") : joinpath(tempdir(), "@CallFromCalc")
end
comms_folder(folder::AbstractString) = (commsfolder[] = String(folder))

portfile() = joinpath(comms_folder(), "Port.txt")

last_question = ""
last_answer = nothing
args_from_calc = Any[]
const _last_error = Ref("No error in this Julia session yet.")

function encode_result(x)
    try
        encode_value(x)
    catch e
        encode_failure("Result could not be encoded for Calc: " * friendly_error(e))
    end
end

function _show_question(q)
    _show_results[] || return
    printstyled("question> ", color=:green)
    println(q)
end

function _show_answer(a)
    _show_results[] || return
    printstyled("answer> ", color=:green)
    try
        display(a)
    catch
    end
    println()
end

"""
    _answer(question, compute)

Run `compute()`, recording `question` (as the REPL could repeat it) and the answer in
`last_question` and `last_answer`, and return the encoded reply. An error is printed in full
in the REPL, kept for `=JLERROR()`, and returned as a one-line failure.
"""
function _answer(question::AbstractString, compute)
    global last_question = String(question)
    _show_question(question)
    global last_answer = try
        compute()
    catch e
        bt = catch_backtrace()
        _last_error[] = string(question, "\n\n", SheetBridgeCore.full_error(e, bt))
        printstyled("Error in: ", color=:red)
        println(question, "  (arguments in CallFromCalc.args_from_calc)")
        return encode_failure(friendly_error(e; backtrace=bt))
    end
    _show_answer(last_answer)
    Base.invokelatest(encode_result, last_answer)
end

# The reply when `serve(adhoc=false)` has turned ad hoc calls off, or nothing if they are on.
_adhoc_refusal(what) = _adhoc[] ? nothing :
    encode_failure("$what is turned off in this Julia session (adhoc=false). Only functions exposed with @calc or expose_to_calc can be called.")

_eval(expression::AbstractString) = Main.eval(Meta.parseall(expression))

# JLCALL: the function named (or the expression given) by fn_name; a trailing "." broadcasts,
# as in CallFromExcel. invokelatest: evaluating fn_name can itself define a method ("x -> 2x").
function _call(fn_name::AbstractString, args)
    broadcasting = endswith(fn_name, ".")
    f = Main.eval(Meta.parse(broadcasting ? chop(fn_name) : fn_name))
    broadcasting ? Base.invokelatest(broadcast, f, args...) : Base.invokelatest(f, args...)
end

"`/eval`: evaluate `expression` in `Main`."
srv_eval_inner(expression::String)::Vector{UInt8} =
    @something _adhoc_refusal("/eval") _answer(expression, () -> _eval(expression))

"`/call`: call a function by name (`S name`, `u32 n`, n values)."
function srv_call_inner(body::AbstractVector{UInt8})::Vector{UInt8}
    refusal = _adhoc_refusal("/call")
    refusal === nothing || return refusal
    fn, args = try
        decode_call(body)
    catch e
        return encode_failure(friendly_error(e))
    end
    global args_from_calc = args
    _answer("$fn(args_from_calc...)", () -> _call(fn, args))
end

_resolve(args) = Any[resolve_handles(HANDLES, a) for a in args]

# A function exposed with handle=true returns its result's handle, remembered by the call (the
# request body, which holds the function and its arguments, and the null date) so that
# recalculating with the same arguments returns the same handle. The arguments are looked up
# first even then: that marks handles they refer to as in use (see sweep_begin!).
function _call_named(name::AbstractString, args, body::AbstractVector{UInt8})
    e = exposed_entry(REGISTRY, name)
    xs = _resolve(args)
    e.handle || return call_exposed(REGISTRY, name, xs)
    key = (lowercase(e.name), REGISTRY.version, _nulldate[], sha256(body))
    h = memo_handle(HANDLES, key)
    h === nothing || return h
    store_handle!(HANDLES, call_exposed(REGISTRY, name, xs); key)
end

# During a sweep the add-in sends `/touch` for each call of an asynchronous handle function
# that Calc recalculates, before it starts (or reuses) the computation. The answer may come
# from the add-in's cache, or Julia may see the request only after the sweep has ended, so
# without this the handle the cell shows could be freed. Marks the handle the same call made
# (by its memo key, as _call_named) and the handles in its arguments; computes nothing.
function _touch_named(name::AbstractString, args, body::AbstractVector{UInt8})
    e = exposed_entry(REGISTRY, name)
    e.handle || return nothing
    try _resolve(args) catch end   # a freed argument handle: the real call will say so
    memo_handle(HANDLES, (lowercase(e.name), REGISTRY.version, _nulldate[], sha256(body)))
    nothing
end

function srv_touch_inner(body::AbstractVector{UInt8})
    try
        method, args = decode_call(body)
        name = sheet_name_of(method)
        name === nothing || _touch_named(name, args, body)
    catch
    end
    encode_value(nothing)
end

"""
`/invoke`: what the add-in sends for every worksheet function: the UNO method's name and the
visible arguments (a trailing varargs sequence flattened). The method decides what to do, so
the native add-in never needs to know what a function means.
"""
function srv_invoke_inner(body::AbstractVector{UInt8})::Vector{UInt8}
    method, args = try
        decode_call(body)
    catch e
        return encode_failure(friendly_error(e))
    end
    if method in ("jlEval", "jlCall")
        refusal = _adhoc_refusal(uppercase(method))
        refusal === nothing || return refusal
    end
    global args_from_calc = args[2:end]
    if method == "jlEval"
        expr = _string_arg(args, "JLEVAL", "an expression")
        expr isa String || return expr
        global args_from_calc = Any[]
        return _answer(expr, () -> _eval(expr))
    elseif method == "jlCall"
        fn = _string_arg(args, "JLCALL", "a function name")
        fn isa String || return fn
        return _answer("$fn(args_from_calc...)", () -> _call(fn, _resolve(args_from_calc)))
    elseif method == "jl"
        name = _string_arg(args, "JL", "the name of an exposed function")
        name isa String || return name
        return _answer("JL(\"$name\"; args_from_calc...)", () -> _call_named(name, args_from_calc, body))
    elseif method == "jlError"
        return encode_value(_last_error[])
    end
    name = sheet_name_of(method)
    name === nothing && return encode_failure("This version of CallFromCalc doesn't know the worksheet function $method. Are the add-in and the Julia package the same version?")
    global args_from_calc = args
    _answer("$name(args_from_calc...)", () -> _call_named(name, args, body))
end

function _string_arg(args, fn, what)
    (!isempty(args) && args[1] isa String && !isempty(args[1])) && return args[1]
    encode_failure("$fn needs $what, as text, as its first argument.")
end

# "yyyy-mm-dd" from the add-in; anything else means Calc's default, 1899-12-30.
const _DEFAULT_NULLDATE = Date(1899, 12, 30)
_parse_nulldate(s::AbstractString) =
    (isempty(s) || s == "1899-12-30") ? _DEFAULT_NULLDATE : something(tryparse(Date, s), _DEFAULT_NULLDATE)


function _reject_request(req, port::Integer)
    req.method == "POST" || return HTTP.Response(405, "CallFromCalc accepts only POST requests")
    HTTP.hasheader(req, "Origin") &&
        return HTTP.Response(403, "CallFromCalc does not accept requests from web pages")
    HTTP.header(req, "Host") in ("127.0.0.1", "127.0.0.1:$port", "localhost", "localhost:$port") ||
        return HTTP.Response(403, "CallFromCalc accepts only requests addressed to 127.0.0.1")
    tokens_equal(HTTP.header(req, "X-CallFromCalc-Token"), session_token[]) ||
        return HTTP.Response(409, "Request refused: wrong or missing session token")
    nothing
end

# X-CallFromCalc-Sweep asks the add-in to start a handle sweep (see sweep_handles).
function _response(body::Vector{UInt8}; status=200)
    headers = ["Content-Type" => "application/octet-stream", "Content-Length" => string(length(body)),
               "X-CallFromCalc-Server" => server_token[]]
    _want_sweep() && push!(headers, "X-CallFromCalc-Sweep" => "1")
    HTTP.Response(status, headers, body)
end
_text_response(s::String; status=200) = HTTP.Response(status,
    ["Content-Type" => "text/plain; charset=utf-8", "Content-Length" => string(ncodeunits(s)),
     "X-CallFromCalc-Server" => server_token[]], s)

# The request body as bytes: a Vector{UInt8} in HTTP.jl 1, an HTTP.BytesBody (whose bytes are
# in its `data` field) in HTTP.jl 2. String(body) works for any body, at the cost of a copy.
_body_bytes(b::AbstractVector{UInt8}) = b
_body_bytes(b) = (d = hasproperty(b, :data) ? getproperty(b, :data) : nothing;
                  d isa AbstractVector{UInt8} ? d : Vector{UInt8}(String(b)))

function _handle(req, port)
    rejection = _reject_request(req, port)
    rejection === nothing || return rejection
    req.target == "/ping" && return _text_response("CallFromCalc")
    try
        nulldate = _parse_nulldate(HTTP.header(req, "X-CallFromCalc-NullDate", ""))
        # invokelatest: a kept-alive connection is served by one long-running task, whose world
        # age would otherwise hide functions defined by earlier requests.
        if req.target == "/invoke"
            body = _body_bytes(req.body)
            run() = with_nulldate(() -> Base.invokelatest(srv_invoke_inner, body), nulldate)
            # An asynchronous function (the add-in's worker threads) runs on the default thread
            # pool, so this interactive-pool handler, and the calls Calc makes meanwhile, are
            # not held up by it.
            async = HTTP.header(req, "X-CallFromCalc-Async", "") == "1"
            return _response(async ? fetch(Threads.@spawn :default run()) : run())
        end
        if req.target == "/touch"
            body = _body_bytes(req.body)
            return _response(with_nulldate(() -> Base.invokelatest(srv_touch_inner, body), nulldate))
        end
        req.target == "/call" && return _response(with_nulldate(() -> Base.invokelatest(srv_call_inner, _body_bytes(req.body)), nulldate))
        req.target == "/eval" && return _response(with_nulldate(() -> Base.invokelatest(srv_eval_inner, String(req.body)), nulldate))
        if req.target == "/sweep-begin"
            _sweep_requested[] = false
            return _text_response(string(sweep_begin!(HANDLES)))
        elseif req.target == "/sweep-end"
            freed = sweep_end!(HANDLES)
            _show_results[] && @info "CallFromCalc freed $freed handles; $(handle_count()) remain."
            return _text_response(string(freed))
        elseif req.target == "/sweep-abort"
            sweep_abort!(HANDLES)
            _show_results[] && @info "CallFromCalc abandoned a sweep: asynchronous calls were still queued."
            return _text_response("0")
        end
        _text_response("Unknown CallFromCalc endpoint $(req.target)"; status=404)
    catch e
        _text_response(sprint(showerror, e); status=500)
    end
end

# The first request compiles the handler; do that before the port file says we are ready.
function warm_up(port::Integer)
    try
        sock = Sockets.connect(ip"127.0.0.1", port)
        try
            write(sock, "POST /ping HTTP/1.1\r\nHost: 127.0.0.1\r\nX-CallFromCalc-Token: $(session_token[])\r\n" *
                        "Content-Length: 0\r\nConnection: close\r\n\r\n")
            readline(sock)
        finally
            close(sock)
        end
    catch
    end
    nothing
end

"""
    serve(; port=2800, show_results=false, adhoc=true)

Start the server that the CallFromCalc Calc add-in calls, on the first free port from `port`,
and write the port file. Calling it again restarts the server with new tokens.
`show_results=true` echoes each expression and its result in the REPL.

`adhoc=false` turns off `JLEVAL` and `JLCALL`, which can run any Julia code, so that Calc can
call only the functions exposed with `@calc` or `expose_to_calc`. Each call of `serve` sets this
afresh: `serve()` turns them on again. For a Julia that Calc starts, use
`CallFromCalc.install(adhoc=false)` (see [`install`](@ref)).
"""
function serve(; port::Integer=2800, show_results::Bool=false, adhoc::Bool=true)
    stop()
    _show_results[] = show_results
    _adhoc[] = adhoc
    session_token[] = bytes2hex(rand(RandomDevice(), UInt8, 16))
    server_token[] = bytes2hex(rand(RandomDevice(), UInt8, 16))
    p = port
    while true
        try
            bound = p
            _server[] = HTTP.serve!(req -> _handle(req, bound), "127.0.0.1", p; verbose=false)
            break
        catch
            p += 1
            p > port + 100 && rethrow()
        end
    end
    _port[] = p
    warm_up(p)
    # The port file holds the session token: only this user may read it.
    mkpath(comms_folder(); mode=0o700)
    tmp = portfile() * ".tmp"
    write(tmp, string(p, "\n", session_token[], "\n", pkgversion(@__MODULE__), "\n", server_token[], "\n"))
    Sys.iswindows() || chmod(tmp, 0o600)
    mv(tmp, portfile(); force=true)   # the add-in never sees a half-written file
    if !_atexit_registered[]
        _atexit_registered[] = true
        atexit(() -> _remove_portfile())
    end
    @info "CallFromCalc server listening on 127.0.0.1:$p$(adhoc ? "" : ", with JLEVAL and JLCALL turned off")" portfile()
    nothing
end

"""
    serve_launched(startup=nothing; adhoc=true)

What Julia started by the add-in runs (see `install`): include `startup` into `Main`, serve
(with `adhoc`, as [`serve`](@ref)), and exit when LibreOffice (ENV["CALLFROMCALC_HOST_PID"])
exits. An error in `startup` is reported (in julia.log in the comms folder) and serving goes
ahead, so that cells show what is missing.
"""
function serve_launched(startup=nothing; adhoc::Bool=true)
    if startup !== nothing
        try
            Base.include(Main, startup)
        catch e
            @error "CallFromCalc: error in the startup file $startup" exception = (e, catch_backtrace())
        end
    end
    serve(; adhoc)
    pid = tryparse(Int, get(ENV, "CALLFROMCALC_HOST_PID", ""))
    # Say when Julia starts serving and when it exits, whatever the reason (a signal such as
    # SIGTERM also runs atexit hooks), so julia.log shows how a launched Julia ended.
    _log_line("CallFromCalc: Julia $(getpid()) serving LibreOffice process $(something(pid, "?"))")
    atexit(code -> _log_line("CallFromCalc: Julia $(getpid()) exiting with code $code"))
    pid === nothing || errormonitor(@async _watch_host(pid))
    wait(Condition())   # serve until the watchdog exits
end

# A timestamped line on stderr (julia.log for a launched Julia), written at once.
function _log_line(msg)
    try
        println(stderr, Dates.format(Dates.now(), "yyyy-mm-dd HH:MM:SS"), " ", msg)
        flush(stderr)
    catch
    end
    nothing
end

function _watch_host(pid::Integer)
    while _process_alive(pid)
        sleep(2)
    end
    @info "LibreOffice (process $pid) has exited: stopping."
    flush(stderr)
    stop()
    exit(0)
end

function _process_alive(pid::Integer)
    if Sys.iswindows()
        h = ccall((:OpenProcess, "kernel32"), stdcall, Ptr{Cvoid}, (UInt32, Int32, UInt32), 0x00100000, 0, pid)   # SYNCHRONIZE
        h == C_NULL && return false
        r = ccall((:WaitForSingleObject, "kernel32"), stdcall, UInt32, (Ptr{Cvoid}, UInt32), h, 0)
        ccall((:CloseHandle, "kernel32"), stdcall, Int32, (Ptr{Cvoid},), h)
        return r != 0   # WAIT_OBJECT_0: it has exited
    end
    ccall(:kill, Cint, (Cint, Cint), pid, 0) == 0 || return Libc.errno() == Libc.EPERM
    # kill(pid, 0) also succeeds for a process that has exited but not been reaped (a zombie).
    if Sys.islinux()
        stat = try read("/proc/$pid/stat", String) catch; return true end
        i = findlast(')', stat)   # the command name, in parentheses, may contain anything
        i === nothing || i + 2 > ncodeunits(stat) || return stat[i+2] != 'Z'
    end
    true
end

function _remove_portfile()
    try
        f = portfile()
        isfile(f) || return
        lines = readlines(f)
        length(lines) >= 2 && lines[2] == session_token[] && rm(f)
    catch
    end
    nothing
end

"""
    CallFromCalc.stop()

Stop the server, if running, and delete the port file.
"""
function stop()
    _server[] === nothing && return nothing
    try
        close(_server[])
    catch
    end
    _server[] = nothing
    _remove_portfile()
    _port[] = 0
    nothing
end
