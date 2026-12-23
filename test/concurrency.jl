# Asynchronous functions run at the same time as other calls. Each reply must belong to its own
# request, so every request here sends a number of its own and expects it back. Plain sockets,
# kept alive as the add-in's are: HTTP.jl's client would hide mixed-up replies behind retries.
#
# `concurrency_errors(port, token)` returns how many replies there were and descriptions of the
# wrong ones, from 4 connections making asynchronous calls and one making synchronous ones.

using CallFromCalc: encode_call, decode_value
using Sockets

function _read_reply(sock)
    status = readline(sock)
    len = 0
    while (line = readline(sock)) != ""
        m = match(r"^content-length:\s*(\d+)"i, line)
        m === nothing || (len = parse(Int, m[1]))
    end
    status, read(sock, len)
end

function _exchange(port, token, tag, async, seconds)
    n, bad = 0, String[]
    sock = connect(ip"127.0.0.1", port)
    try
        t = time()
        while time() - t < seconds
            x = Float64(tag * 10^8 + n)
            body = encode_call("jlCall", "identity", x)
            write(sock, "POST /invoke HTTP/1.1\r\nHost: 127.0.0.1:$port\r\nX-CallFromCalc-Token: $token\r\n",
                  async ? "X-CallFromCalc-Async: 1\r\n" : "", "Content-Length: $(length(body))\r\n\r\n", body)
            status, reply = _read_reply(sock)
            n += 1
            got = isempty(reply) ? status : reply[1] == UInt8('X') ? String(reply[6:end]) : decode_value(reply)
            got === x || push!(bad, "$(async ? "async" : "sync") call: sent $x, got $got")
        end
    finally
        close(sock)
    end
    n, bad
end

function concurrency_errors(port, token; seconds=5)
    tasks = [Threads.@spawn(_exchange(port, token, tag, tag > 1, seconds)) for tag in 1:5]
    results = fetch.(tasks)
    sum(first, results), reduce(vcat, last.(results))
end
