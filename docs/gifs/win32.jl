# The few Windows calls the recorder needs: finding and placing windows, and typing.

const HWND = Ptr{Cvoid}
set_dpi_aware() = ccall((:SetProcessDpiAwarenessContext, "user32"), stdcall, Cint, (Ptr{Cvoid},), Ptr{Cvoid}(-4 % UInt))

system_dpi() = Int(ccall((:GetDpiForSystem, "user32"), stdcall, UInt32, ()))

function window_title(h::HWND)
    buf = zeros(UInt16, 512)
    n = ccall((:GetWindowTextW, "user32"), stdcall, Cint, (HWND, Ptr{UInt16}, Cint), h, buf, 512)
    transcode(String, buf[1:n])
end
function window_pid(h::HWND)
    pid = Ref{UInt32}(0)
    ccall((:GetWindowThreadProcessId, "user32"), stdcall, UInt32, (HWND, Ptr{UInt32}), h, pid)
    Int(pid[])
end
foreground() = ccall((:GetForegroundWindow, "user32"), stdcall, HWND, ())

"The visible top-level window whose title contains `text`, or C_NULL."
function find_window(text)
    h = C_NULL
    while true
        h = ccall((:FindWindowExW, "user32"), stdcall, HWND, (HWND, HWND, Ptr{Cvoid}, Ptr{Cvoid}), C_NULL, h, C_NULL, C_NULL)
        h == C_NULL && return h
        ccall((:IsWindowVisible, "user32"), stdcall, Cint, (HWND,), h) != 0 && occursin(text, window_title(h)) && return h
    end
end
function wait_window(text; timeout=90)
    t = time()
    while time() - t < timeout
        h = find_window(text)
        h == C_NULL || return h
        sleep(0.25)
    end
    error("No window titled \"$text\" appeared.")
end

# Through the shell, because a console whose input and output are redirected gets no window.
"Starts `cmd` in a console window of its own."
function start_console(cmd::Cmd)
    r = ccall((:ShellExecuteW, "shell32"), stdcall, Int, (HWND, Cwstring, Cwstring, Cwstring, Ptr{Cvoid}, Cint),
              C_NULL, "open", "conhost.exe", Base.escape_microsoft_c_args(cmd...), C_NULL, 1)
    r > 32 || error("Couldn't start $(cmd[1]).")
end

# Windows 10 and 11 windows have invisible borders, so place the visible frame.
function place(h::HWND, x, y, w, ht)
    ccall((:ShowWindow, "user32"), stdcall, Cint, (HWND, Cint), h, 9)
    sleep(0.3)
    for _ in 1:2
        r, f = zeros(Int32, 4), zeros(Int32, 4)
        ccall((:GetWindowRect, "user32"), stdcall, Cint, (HWND, Ptr{Int32}), h, r)
        ccall((:DwmGetWindowAttribute, "dwmapi"), stdcall, Cint, (HWND, UInt32, Ptr{Int32}, UInt32), h, 9, f, 16)
        l, t, rr, b = f[1] - r[1], f[2] - r[2], r[3] - f[3], r[4] - f[4]
        ccall((:SetWindowPos, "user32"), stdcall, Cint, (HWND, HWND, Cint, Cint, Cint, Cint, UInt32),
              h, C_NULL, x - l, y - t, w + l + rr, ht + t + b, 0x0040)
        sleep(0.2)
    end
end

"Brings `h` to the front, or throws."
function activate(h::HWND)
    for _ in 1:20
        foreground() == h && return
        fg = ccall((:GetWindowThreadProcessId, "user32"), stdcall, UInt32, (HWND, Ptr{UInt32}), foreground(), C_NULL)
        me = ccall((:GetCurrentThreadId, "kernel32"), stdcall, UInt32, ())
        ccall((:AttachThreadInput, "user32"), stdcall, Cint, (UInt32, UInt32, Cint), me, fg, 1)
        ccall((:BringWindowToTop, "user32"), stdcall, Cint, (HWND,), h)
        ccall((:SetForegroundWindow, "user32"), stdcall, Cint, (HWND,), h)
        ccall((:AttachThreadInput, "user32"), stdcall, Cint, (UInt32, UInt32, Cint), me, fg, 0)
        sleep(0.1)
    end
    error("Couldn't bring \"$(window_title(h))\" to the front.")
end

# An INPUT structure (40 bytes) for one key event.
function key_input(vk, scan, flags)
    b = zeros(UInt8, 40)
    b[1] = 1
    b[9:10] = reinterpret(UInt8, [UInt16(vk)]); b[11:12] = reinterpret(UInt8, [UInt16(scan)])
    b[13:16] = reinterpret(UInt8, [UInt32(flags)])
    b
end

"Sends key events, but only if `h`, or another window of its program, is in front."
function send(h::HWND, events)
    f = foreground()
    (f == h || window_pid(f) == window_pid(h)) || error("Stopped: \"$(window_title(f))\" is in front, not the window being recorded.")
    data = reduce(vcat, events)
    n = ccall((:SendInput, "user32"), stdcall, UInt32, (UInt32, Ptr{UInt8}, Cint), length(events), data, 40)
    n == length(events) || error("Windows refused the keystrokes.")
end

const KEYS = Dict("Enter"=>0x0d, "Ctrl"=>0x11, "Shift"=>0x10, "Home"=>0x24, "Left"=>0x25, "Up"=>0x26,
                  "Right"=>0x27, "Down"=>0x28, "Escape"=>0x1b, "F2"=>0x71, "F5"=>0x74, "F9"=>0x78)
const EXTENDED = (0x24, 0x25, 0x26, 0x27, 0x28)

"Presses a combination such as \"Ctrl+Shift+Enter\"."
function press(h::HWND, combo)
    vks = [KEYS[k] for k in split(combo, '+')]
    scan(v) = ccall((:MapVirtualKeyW, "user32"), stdcall, UInt32, (UInt32, UInt32), v, 0)
    ext(v) = v in EXTENDED ? 1 : 0
    send(h, vcat([key_input(v, scan(v), ext(v)) for v in vks], [key_input(v, scan(v), ext(v) | 2) for v in reverse(vks)]))
end

"Types text, whatever the keyboard layout, with `between` seconds after each character."
function type_text(h::HWND, text, between)
    for c in text
        for u in transcode(UInt16, string(c))
            send(h, [key_input(0, u, 4), key_input(0, u, 6)])
        end
        sleep(between)
    end
end
