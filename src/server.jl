# The local HTTP server that the Calc add-in talks to.
#
# Provenance: adapted from CallFromExcel.jl's src/comms.jl (MIT, (c) Philip Swannell):
# start_server, _reject_request, warm_up and the port-file scheme (friendly_error and
# tokens_equal moved to core/util.jl). Differences, deliberate:
#   * Header names are X-CallFromCalc-Token / X-CallFromCalc-Server.
#   * One port file per user (<comms folder>/Port.txt), not one per host process: in Phase 1
#     the user starts the server from the REPL, and Julia does not know LibreOffice's PID.
#   * One endpoint for every worksheet function, /invoke (and /touch, /sweep-* and /ping);
#     requests and replies use the binary codec in codec.jl.
#   * Asynchronous calls run at the same time as others, so a call keeps its arguments and its
#     answer in local variables; last_question, last_answer and args_from_calc are only a record
#     for debugging, made by synchronous calls and never read back by the server.
#
# Port file, one item per line: port, session token, package version, server token.
# The add-in sends the session token with every request (so only someone who can read the
# user's temp folder can call Julia) and checks the server token in every reply (so a
# different program that later takes over the port is not believed).

const _server = Ref{Any}(nothing)
const _port = Ref(0)
const session_token = Ref("")
const server_token = Ref("")
const _display_results = Ref(false)
const _adhoc = Ref(true)          # may JLEVAL and JLCALL run code? See serve.
const _atexit_registered = Ref(false)
const commsfolder = Ref("")

"""
    comms_folder()::String

The folder holding the port file: `ENV["CALLFROMCALC_COMMS_DIR"]` if set, else
`@CallFromCalc` in the temp folder on Windows and macOS, and `~/.cache/CallFromCalc` on Linux
(which a Flatpak LibreOffice can see, unlike /tmp). `CallFromCalc.installme()` writes it into the add-in's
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

"""
    last_question

The last call from Calc, as an expression that repeats it: the text given to `JLEVAL`, or
`f(args_from_calc...)`. [`answer_again`](@ref) evaluates it. Asynchronous calls are not recorded.
"""
last_question = ""

"""
    last_answer

What the last call from Calc returned, before conversion for the worksheet; if it failed, the
error message sent to the cell. Asynchronous calls are not recorded.
"""
last_answer = nothing

"""
    args_from_calc

The arguments of the last call from Calc, as the function received them: handles replaced by
their objects, and values converted to the argument types of a function exposed with
[`@calc`](@ref) or [`expose_to_calc`](@ref). Asynchronous calls are not recorded.
"""
args_from_calc = Any[]

const _NO_ERROR = "No error in this Julia session yet."
const _last_error = Ref(_NO_ERROR)

# The precompile workload runs a server, and what it leaves in the variables above is saved in
# the package image. __init__ calls this, so that each Julia starts afresh.
function _reset_server_state!()
    _server[] = nothing
    _port[] = 0
    session_token[] = server_token[] = ""
    _display_results[] = false
    _adhoc[] = true
    _atexit_registered[] = false
    commsfolder[] = ""
    _sweep_requested[] = false
    _last_error[] = _NO_ERROR
    _record_call("", Any[])
    global last_answer = nothing
end

function _record_call(question::String, args)
    global last_question = question
    global args_from_calc = args
    nothing
end

"""
    display_results(switch::Bool)
    display_results()

Turn on or off the echoing of each call from Calc and its result in the REPL, or say whether it
is on. `serve()` turns it on.
"""
display_results(switch::Bool) = (_display_results[] = switch; nothing)
display_results() = _display_results[]

"""
    answer_again()

Evaluate [`last_question`](@ref) again, in `Main`, for debugging a call from Calc without
repeating it there. You can put `@enter` or other debugging tools in front of it. `Main` needs
`using CallFromCalc`, for [`args_from_calc`](@ref).
"""
answer_again() = Main.eval(Meta.parseall(last_question))

function encode_result(x)
    try
        encode_value(x)
    catch e
        encode_failure("Result could not be encoded for Calc: " * friendly_error(e))
    end
end

function _show_question(q)
    _display_results[] || return
    printstyled("question> ", color=:green)
    println(q)
end

function _show_answer(a)
    _display_results[] || return
    printstyled("answer> ", color=:green)
    try
        display(a)
    catch e
        printstyled("(could not display result of type $(typeof(a)): $(sprint(showerror, e)))\n", color=:red)
    end
    println()
end

"""
    _answer(prepare, question, args; async)

Answer a call and return the encoded reply. `prepare()` returns the question (as the REPL could
repeat it), the arguments it refers to as `args_from_calc`, and a function that computes the
answer. `question` and `args` describe the call if `prepare` itself fails.

An error is printed in full in the REPL, kept for `=JLERROR()`, and returned as a one-line
failure. Unless `async`, the call is recorded in `last_question`, `args_from_calc` and
`last_answer`; nothing is read back from them, as another call may have replaced them.
"""
function _answer(prepare, question::String, args; async::Bool)
    prepared = false
    answer = try
        question, args, compute = prepare()
        prepared = true
        async || _record_call(question, args)
        _show_question(question)
        compute()
    catch e
        bt = catch_backtrace()
        async || prepared || _record_call(question, args)
        _last_error[] = string(question, "\n\n", SheetBridgeCore.full_error(e, bt))
        printstyled("Error in: ", color=:red)
        println(question, async ? "  (an asynchronous call)" : "  (answer_again() repeats it)")
        message = friendly_error(e; backtrace=bt)
        async || (global last_answer = message)
        return encode_failure(message)
    end
    async || (global last_answer = answer)
    _show_answer(answer)
    Base.invokelatest(encode_result, answer)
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

# The Julia expression that repeats a JLCALL. An expression such as "x -> 2x" needs brackets.
function _call_question(fn_name::AbstractString)
    dot = endswith(fn_name, ".") ? "." : ""
    fn = isempty(dot) ? fn_name : chop(fn_name)
    occursin(r"^[\p{L}_][\p{L}\p{N}_!.]*$", fn) || (fn = "($fn)")
    "$fn$dot(args_from_calc...)"
end

_resolve(args) = Any[resolve_handles(HANDLES, a) for a in args]

_answer_call(fn::String, args; async) = _answer(_call_question(fn), args; async) do
    xs = _resolve(args)
    _call_question(fn), xs, () -> _call(fn, xs)
end

# A function exposed with handle=true returns its result's handle, remembered by the call (the
# request body, which holds the function and its arguments, and the null date) so that
# recalculating with the same arguments returns the same handle. The arguments are looked up
# first even then: that marks handles they refer to as in use (see sweep_begin!).
_answer_named(name::AbstractString, args, body::AbstractVector{UInt8}; async) =
    _answer("$name(args_from_calc...)", args; async) do
        e, version = entry_and_version(REGISTRY, name)
        xs, broadcasting = prepare_call(REGISTRY, e, _resolve(args))
        function compute()
            e.handle || return call_prepared(e, xs, broadcasting)
            key = _memo_key(e, version, body)
            h = memo_handle(HANDLES, key)
            h === nothing || return h
            store_handle!(HANDLES, call_prepared(e, xs, broadcasting); key)
        end
        string(repl_name(e.f), broadcasting ? "." : "", "(args_from_calc...)"), xs, compute
    end

_memo_key(e::Exposed, version::Int, body) = (lowercase(e.name), version, _nulldate[], sha256(body))

# During a sweep the add-in sends `/touch` for each call of an asynchronous handle function
# that Calc recalculates, before it starts (or reuses) the computation. The answer may come
# from the add-in's cache, or Julia may see the request only after the sweep has ended, so
# without this the handle the cell shows could be freed. Marks the handle the same call made
# (by its memo key, as _answer_named) and the handles in its arguments; computes nothing.
function _touch_named(name::AbstractString, args, body::AbstractVector{UInt8})
    e, version = entry_and_version(REGISTRY, name)
    e.handle || return nothing
    try _resolve(args) catch end   # a freed argument handle: the real call will say so
    memo_handle(HANDLES, _memo_key(e, version, body))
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
function srv_invoke_inner(body::AbstractVector{UInt8}, async::Bool=false)::Vector{UInt8}
    method, args = try
        decode_call(body)
    catch e
        return encode_failure(friendly_error(e))
    end
    if method in ("jlEval", "jlCall")
        refusal = _adhoc_refusal(uppercase(method))
        refusal === nothing || return refusal
    end
    if method == "jlEval"
        expr = _string_arg(args, "JLEVAL", "an expression")
        expr isa String || return expr
        return _answer(() -> (expr, Any[], () -> _eval(expr)), expr, Any[]; async)
    elseif method == "jlCall"
        fn = _string_arg(args, "JLCALL", "a function name")
        fn isa String || return fn
        return _answer_call(fn, args[2:end]; async)
    elseif method == "jl"
        name = _string_arg(args, "JL", "the name of an exposed function")
        name isa String || return name
        return _answer_named(jl_name(name), args[2:end], body; async)
    elseif method == "jlError"
        return encode_value(_last_error[])
    end
    name = sheet_name_of(method)
    name === nothing && return encode_failure("This version of CallFromCalc doesn't know the worksheet function $method. Are the add-in and the Julia package the same version?")
    _answer_named(name, args, body; async)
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

# The add-in says which package version it was installed from. If this one differs, a failure may
# be due to that, so the message says so; calls that work are left alone.
function _add_version_note(reply::Vector{UInt8}, addin::AbstractString)
    (isempty(addin) || reply[1] != T_FAIL || addin == string(pkgversion(@__MODULE__))) && return reply
    encode_failure(string(String(reply[6:end]), " (The LibreOffice extension is version ", addin,
        " but the Julia package is ", pkgversion(@__MODULE__), ": close LibreOffice and run CallFromCalc.installme().)"))
end

function _handle(req, port)
    rejection = _reject_request(req, port)
    rejection === nothing || return rejection
    req.target == "/ping" && return _text_response("CallFromCalc")
    try
        nulldate = _parse_nulldate(HTTP.header(req, "X-CallFromCalc-NullDate", ""))
        formats = HTTP.header(req, "X-CallFromCalc-Formats", "") == "1"   # LibreOffice 27.2 or later
        # invokelatest: a kept-alive connection is served by one long-running task, whose world
        # age would otherwise hide functions defined by earlier requests.
        if req.target == "/invoke"
            body = _body_bytes(req.body)
            # An asynchronous function (the add-in's worker threads) runs on the default thread
            # pool, so this interactive-pool handler, and the calls Calc makes meanwhile, are
            # not held up by it.
            async = HTTP.header(req, "X-CallFromCalc-Async", "") == "1"
            run() = with_formats(formats) do
                with_nulldate(() -> Base.invokelatest(srv_invoke_inner, body, async), nulldate)
            end
            reply = async ? fetch(Threads.@spawn :default run()) : run()
            return _response(_add_version_note(reply, HTTP.header(req, "X-CallFromCalc-Version", "")))
        end
        if req.target == "/touch"
            body = _body_bytes(req.body)
            return _response(with_nulldate(() -> Base.invokelatest(srv_touch_inner, body), nulldate))
        end
        if req.target == "/sweep-begin"
            _sweep_requested[] = false
            return _text_response(string(sweep_begin!(HANDLES)))
        elseif req.target == "/sweep-end"
            freed = sweep_end!(HANDLES)
            _display_results[] && @info "CallFromCalc freed $freed handles; $(handle_count()) remain."
            return _text_response(string(freed))
        elseif req.target == "/sweep-abort"
            sweep_abort!(HANDLES)
            _display_results[] && @info "CallFromCalc abandoned a sweep: the add-in could not recalculate every document."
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
    serve(show_results=true; port=2800, adhoc=true)

Start the server that the CallFromCalc Calc add-in calls, on the first free port from `port`,
and write the port file. Calling it again restarts the server with new tokens.
`show_results` is passed to [`display_results`](@ref): each call from Calc and its result are
echoed in the REPL unless you use `serve(false)`.

`adhoc=false` turns off `JLEVAL` and `JLCALL`, which can run any Julia code, so that Calc can
call only the functions exposed with `@calc` or `expose_to_calc`. Each call of `serve` sets this
afresh: `serve()` turns them on again. For a Julia that Calc starts, use
`CallFromCalc.installme(adhoc=false)` (see [`installme`](@ref)).
"""
function serve(show_results::Bool=true; port::Integer=2800, adhoc::Bool=true)
    stop_server()
    display_results(show_results)
    _adhoc[] = adhoc
    session_token[] = bytes2hex(rand(RandomDevice(), UInt8, 16))
    server_token[] = bytes2hex(rand(RandomDevice(), UInt8, 16))
    # HTTP.jl 2 closes the connection on a request of more than 64 MiB (8 million numbers) unless
    # told otherwise. HTTP.jl 1 has no limit, nor this option.
    options = pkgversion(HTTP) >= v"2" ? (; max_body_bytes=0) : (;)
    p = port
    while true
        try
            bound = p
            _server[] = HTTP.serve!(req -> _handle(req, bound), "127.0.0.1", p; verbose=false, options...)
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

What Julia started by the add-in runs (see `installme`): include `startup` into `Main`, serve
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
    serve(false; adhoc)
    pid = _host_pid()
    # Say when Julia starts serving and when it exits, whatever the reason (a signal such as
    # SIGTERM also runs atexit hooks), so julia.log shows how a launched Julia ended.
    _log_line("CallFromCalc: Julia $(getpid()) serving LibreOffice process $(pid == 0 ? "?" : pid)")
    atexit(code -> _log_line("CallFromCalc: Julia $(getpid()) exiting with code $code"))
    pid == 0 || errormonitor(@async _watch_host(pid))
    wait(Condition())   # serve until the watchdog exits
end

# The process id of the LibreOffice that started this Julia, or 0 if you started it yourself.
_host_pid() = something(tryparse(Int, get(ENV, "CALLFROMCALC_HOST_PID", "")), 0)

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
    stop_server()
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
    server_status()

A `NamedTuple` `(running, pid, port, display_results)` describing this Julia session's server.
`pid` is the process id of the LibreOffice that started this Julia, or 0 if you started Julia
yourself; `port` is 0 if the server isn't running. See also [`CallFromCalc.status`](@ref), which reports
on the LibreOffice extension too.
"""
server_status() = (running=_server[] !== nothing, pid=_host_pid(), port=_port[], display_results=display_results())

"""
    stop_server()

Stop the server that [`serve`](@ref) started, if running, and delete the port file. Julia itself
keeps running.
"""
function stop_server()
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
