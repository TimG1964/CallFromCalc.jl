# A precompile workload, so that Julia started by the add-in answers sooner: it runs a real
# server on a spare port and sends it the requests the add-in sends (over a plain socket, as the
# add-in does), so the request path is compiled into the package image.

function _raw_request(port::Integer, path::AbstractString, body::AbstractVector{UInt8}; headers="")
    sock = Sockets.connect(ip"127.0.0.1", port)
    try
        write(sock, "POST $path HTTP/1.1\r\nHost: 127.0.0.1:$port\r\nX-CallFromCalc-Token: $(session_token[])\r\n" *
                    headers * "Content-Length: $(length(body))\r\nConnection: close\r\n\r\n")
        write(sock, body)
        read(sock)
    finally
        close(sock)
    end
end

@setup_workload begin
    _precompile_double(x::Float64) = 2x
    _precompile_dates(x::Float64) = (d=[Date(2026)], t=[DateTime(2026)], b=[x > 0])
    @compile_workload begin
        Logging.with_logger(Logging.NullLogger()) do
            old = commsfolder[]
            commsfolder[] = mktempdir()
            try
                expose_to_calc(_precompile_double; name="JL.precompile_double", broadcast=true)
                expose_to_calc(_precompile_dates; name="JL.precompile_dates")
                serve(false; port=rand(30000:40000))
                p = _port[]
                nd = "X-CallFromCalc-NullDate: 1899-12-30\r\n"
                _raw_request(p, "/invoke", encode_call("jfJL_1precompile_0double", 21.0); headers=nd)
                _raw_request(p, "/invoke", encode_call("jl", "JL.precompile_double", [1.0, 2.0]); headers=nd)
                _raw_request(p, "/invoke", encode_call("jlCall", "sum", [1.0 2.0; 3.0 4.0]); headers=nd)
                _raw_request(p, "/invoke", encode_call("jlEval", "1+1"); headers=nd * "X-CallFromCalc-Async: 1\r\n")
                _raw_request(p, "/invoke", encode_call("jlCall", "string", "a", 1.0, nothing, true); headers=nd)
                _raw_request(p, "/invoke", encode_call("jlEval", "(a=[1, 2], b=[\"x\", 1-2im])"); headers=nd)
                _raw_request(p, "/invoke", encode_call("jl", "JL.precompile_dates", 1.0);
                             headers=nd * "X-CallFromCalc-Formats: 1\r\n")
                functions_table()
                rdb_bytes([addin_interface()])
            catch
            finally
                stop_server()
                empty!(REGISTRY)
                commsfolder[] = old
            end
        end
    end
end
