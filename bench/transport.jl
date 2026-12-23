# Round trips to CallFromCalc's server over sockets kept open, as the add-in makes them, with 1
# and with 5 connections at once. Every reply is checked. From the repository root:
#
#   julia --project=bench --threads=auto,1 bench/transport.jl [seconds]
#
# The client runs in a Julia of its own, so that the two don't share threads.

using Sockets
if get(ARGS, 1, "") == "serve"
    using CallFromCalc
    serve(false; port=parse(Int, ARGS[2]))
    println(CallFromCalc._port[], " ", CallFromCalc.session_token[]); flush(stdout)
    readline(stdin)                                   # until the client closes it
    exit()
end

using CallFromCalc, HTTP
using CallFromCalc: encode_call, encode_value
include("common.jl")

function read_reply(sock)
    startswith(readline(sock), "HTTP/1.1 200") || error("the server refused a request")
    len = 0
    while (line = readline(sock)) != ""
        m = match(r"^content-length:\s*(\d+)"i, line)
        m === nothing || (len = parse(Int, m[1]))
    end
    read(sock, len)
end

# Latencies in ms of `identity` calls with n numbers, for `seconds`, over one connection.
function client(port, token, n, tag, seconds)
    ts = Float64[]
    sock = connect(ip"127.0.0.1", port)
    Sockets.nagle(sock, false)
    x = n == 1 ? 0.0 : zeros(n)
    t_end = time() + seconds
    k = 0
    while time() < t_end || k < 5
        k += 1
        n == 1 ? (x = tag * 1e9 + k) : (x[1] = tag * 1e9 + k)
        body = encode_call("jlCall", "identity", x)
        head = "POST /invoke HTTP/1.1\r\nHost: 127.0.0.1:$port\r\nX-CallFromCalc-Token: $token\r\nContent-Length: $(length(body))\r\n\r\n"
        request = [codeunits(head); body]
        t = time_ns()
        write(sock, request)
        reply = read_reply(sock)
        push!(ts, (time_ns() - t) / 1e6)
        reply == encode_value(x) || error("a reply was not the answer to its request")
    end
    close(sock)
    ts[2:end]
end

seconds = parse(Float64, get(ARGS, 1, "4"))
machine(CallFromCalc, HTTP)
io = open(addenv(`$(Base.julia_cmd()) --project=$(Base.active_project()) --threads=auto,1 --startup-file=no $(@__FILE__) serve 29700`,
                 "CALLFROMCALC_COMMS_DIR" => mktempdir()), "r+")
port, token = split(readline(io))
port = parse(Int, port)
client(port, token, 1, 9, 1); client(port, token, 1000, 9, 1)          # compile
println("identity, round trip in ms:\n")
println("| Numbers | Connections | Calls | Median | 99th percentile | Slowest |")
println("|--:|--:|--:|--:|--:|--:|")
for n in (1, 1_000, 100_000, 1_000_000), conns in (1, 5)
    tasks = [Threads.@spawn(client(port, token, n, tag, seconds)) for tag in 1:conns]
    ts = sort!(reduce(vcat, fetch.(tasks)))
    @printf("| %d | %d | %d | %.2f | %.2f | %.0f |\n", n, conns, length(ts), median_(ts), ts[ceil(Int, 0.99 * length(ts))], ts[end])
end
close(io)
