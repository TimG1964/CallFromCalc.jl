# Records the documentation's GIFs, on Windows. See README.md in this folder.
#
#   julia --project=docs/gifs docs/gifs/record.jl demo handles ...     (or: all)

Sys.iswindows() || error("The recorder needs Windows.")
const WORK = get(ENV, "CALLFROMCALC_GIF_DIR", joinpath(tempdir(), "CallFromCalc-gifs"))
ENV["CALLFROMCALC_COMMS_DIR"] = joinpath(WORK, "comms")     # apart from the user's own

using CallFromCalc, FFMPEG_jll
using CallFromCalc: find_libreoffice, installme
for f in ("sheets.jl", "win32.jl", "demos.jl", "functions.jl")
    include(joinpath(@__DIR__, f))
end

const IMAGES = joinpath(dirname(dirname(@__DIR__)), "images")
const PROFILE = joinpath(WORK, "profile")
const PROFILE_ARG = "-env:UserInstallation=" * CallFromCalc._file_url(PROFILE)
const ORIGIN = (40, 40)
const BETWEEN = 0.05

setting(path, name, value) = "<item oor:path=\"$path\"><prop oor:name=\"$name\" oor:op=\"fuse\"><value>$value</value></prop></item>"

"A LibreOffice profile of its own, with the demos' functions registered."
function prepare_profile()
    rm(WORK; force=true, recursive=true)
    mkpath(ENV["CALLFROMCALC_COMMS_DIR"])
    run(`$(find_libreoffice().soffice) $PROFILE_ARG --headless --terminate_after_init`)
    f = joinpath(PROFILE, "user", "registrymodifications.xcu")
    common = "/org.openoffice.Office.Common"
    items = [setting("$common/Misc", "ShowTipOfTheDay", false), setting("$common/Misc", "FirstRun", false),
             setting("$common/Misc", "ShowDonation", false),
             setting("/org.openoffice.Setup/Product", "ooSetupLastVersion", "99.9"),      # no "What's new"
             setting("/org.openoffice.Office.Calc/Formula/Syntax", "SeparatorArg", ";")]  # as in the docs
    write(f, replace(read(f, String), "</oor:items>" => join(items) * "</oor:items>"))
    installme(; profile=PROFILE, startup=joinpath(@__DIR__, "functions.jl"))
end

# Moving the cell cursor with arrow keys, from where it is known to be.
mutable struct Cursor; pos::Union{Nothing,Tuple{Int,Int}}; end
function goto(h, cur::Cursor, ref)
    r, c = cellpos(ref)
    if cur.pos === nothing
        press(h, "Ctrl+Home"); sleep(0.05); cur.pos = (1, 1)
    end
    dr, dc = r - cur.pos[1], c - cur.pos[2]
    for _ in 1:abs(dr); press(h, dr > 0 ? "Down" : "Up"); sleep(0.03); end
    for _ in 1:abs(dc); press(h, dc > 0 ? "Right" : "Left"); sleep(0.03); end
    cur.pos = (r, c)
end

function play(steps, calc, julia)
    cur = Cursor(nothing)
    for (args, o) in steps
        after = get(o, :after, 0.3)
        if args[1] === :wait
            after = args[2]
        elseif args[1] === :keys
            press(calc, args[2]); cur.pos = nothing
        elseif args[1] === :julia
            activate(julia)
            type_text(julia, args[2], BETWEEN); press(julia, "Enter")
            sleep(after); after = 0; activate(calc)
        elseif args[1] in (:column, :row)
            goto(calc, cur, args[2])
            for (i, v) in enumerate(args[3])
                i == 1 || press(calc, args[1] === :column ? "Down" : "Right")
                type_text(calc, string(v), 0.02)
                sleep(0.04)
            end
            press(calc, "Enter"); cur.pos = nothing
        else
            goto(calc, cur, args[1])
            type_text(calc, args[2], get(o, :between, BETWEEN))
            sleep(0.3)
            if get(o, :array, false)
                press(calc, "Ctrl+Shift+Enter"); cur.pos = nothing
            else
                press(calc, "Enter"); cur.pos = (cur.pos[1] + 1, cur.pos[2])
            end
        end
        sleep(after)
    end
end

ffmpeg(args; kw...) = pipeline(`$(FFMPEG_jll.ffmpeg()) -hide_banner -loglevel error -y $args`; kw...)

function to_gif(video, gif)
    # Frames where nothing changes are dropped, their time kept; the last frame is held for 3 s.
    filter = "mpdecimate=hi=64:lo=64:frac=0.0001,tpad=stop_mode=clone:stop_duration=3,split[a][b];" *
             "[a]palettegen=max_colors=128:stats_mode=full[p];[b][p]paletteuse=dither=none:diff_mode=rectangle"
    run(ffmpeg(`-i $video -vf $filter -fps_mode vfr -loop 0 $gif`))
end

"The visible window of the prepared document, placed for recording."
function open_windows(name, d::Demo)
    cells = Dict{String,Any}(k => note(v) for (k, v) in d.notes)
    # A far cell whose formula has Calc start Julia before the recording does.
    d.julia == 0 && (cells["A300"] = "=JLEVAL(\"0\")")
    styles = merge(Dict(k => "note" for (k, _) in d.notes), Dict("A1" => "title"))
    ods = write_sheet(joinpath(WORK, "$name.ods"), cells; widths=d.widths, names=d.names, styles)
    julia = C_NULL
    if d.julia > 0
        title = "Julia - CallFromCalc demo"
        # Without serve's message, which shows a path with the user's name in it.
        code = "Base.CoreLogging.disable_logging(Base.CoreLogging.Info); ccall((:SetConsoleTitleW, \"kernel32\"), stdcall, Cint, (Cwstring,), \"$title\")"
        start_console(`$(joinpath(Sys.BINDIR, "julia.exe")) --project=$(@__DIR__) --startup-file=no --banner=no -i -e $code`)
        julia = wait_window(title)
        place(julia, ORIGIN..., d.julia, d.size[2])
    end
    find_window("$name.ods") == C_NULL || error("A window showing $name.ods is already open: close it first.")
    before = libreoffice_pids()
    run(`$(find_libreoffice().soffice) $PROFILE_ARG --norestore --nologo --calc $ods`; wait=false)
    calc = wait_window("$name.ods")
    window_pid(calc) in before && error("The document opened in a LibreOffice that was already running.")
    sleep(3)
    place(calc, ORIGIN[1] + d.julia, ORIGIN[2], d.size[1] - d.julia, d.size[2])
    if d.julia == 0
        t = time()
        while !isfile(CallFromCalc.portfile()) && time() - t < 120; sleep(0.5); end
        isfile(CallFromCalc.portfile()) || error("Calc didn't start Julia: see julia.log in $(ENV["CALLFROMCALC_COMMS_DIR"]).")
        sleep(3)
    end
    calc, julia
end

"Processes of any LibreOffice running now: the recorder must never close one it didn't start."
libreoffice_pids() = [parse(Int, m[1]) for m in eachmatch(r"soffice\.bin\s+([0-9]+)", read(`tasklist /FI "IMAGENAME eq soffice.bin" /NH`, String))]

closewindow(h) = h == C_NULL || ccall((:PostMessageW, "user32"), stdcall, Cint, (HWND, UInt32, UInt, Int), h, 0x0010, 0, 0)

# The screenshot of Calc's help while typing =JL.BIRTHDAY(. Calc shows the argument's help after the
# bracket, and hides it once the argument is typed.
function screenshot()
    DEMOS["birthday"] = Demo((1206, 560), 0, Dict(), Dict(), [], [])
    record("birthday"; out=joinpath(IMAGES, "birthday.png"))
end

# The sizes in demos.jl are for a display scaled to 150%: the same content on this one.
function scaled(d::Demo)
    s(n) = 2round(Int, n * system_dpi() / 144 / 2)
    Demo(s.(d.size), s(d.julia), d.widths, d.names, d.notes, d.steps)
end

function record(name; steps=DEMOS[name].steps, out=joinpath(IMAGES, "$name.gif"))
    d = scaled(DEMOS[name])
    calc, julia = open_windows(name, d)
    pid = window_pid(calc)
    video = joinpath(WORK, "$name.mkv")
    try
        activate(calc)
        press(calc, "Escape"); press(calc, "Ctrl+Home"); sleep(0.5)
        ff = open(ffmpeg(`-f gdigrab -framerate 12 -draw_mouse 0 -offset_x $(ORIGIN[1]) -offset_y $(ORIGIN[2]) -video_size $(d.size[1])x$(d.size[2]) -i desktop -c:v ffv1 $video`), "w")
        sleep(1.5)
        try
            if name == "birthday"
                goto(calc, Cursor(nothing), "B4")
                type_text(calc, "=JL.BIRTHDAY(", BETWEEN); sleep(2)
            else
                play(steps, calc, julia)
            end
        finally
            write(ff, "q"); close(ff.in); wait(ff)
        end
    finally
        # These are the recorder's own processes: the LibreOffice with the temporary profile,
        # whose document isn't worth saving, and its Julia window.
        run(ignorestatus(pipeline(`taskkill /F /PID $pid`; stdout=devnull, stderr=devnull)))
        closewindow(julia)
        sleep(4)                                   # for Julia to see that LibreOffice has gone
        rm(joinpath(PROFILE, ".lock"); force=true)
        rm(CallFromCalc.portfile(); force=true)
    end
    if endswith(out, ".png")
        run(ffmpeg(`-sseof -0.5 -i $video -frames:v 1 -update 1 $out`))
    else
        to_gif(video, out)
    end
    println(name, ": ", round(filesize(out) / 1e6; digits=1), " MB")
end

if abspath(PROGRAM_FILE) == @__FILE__
    set_dpi_aware()
    isdir(PROFILE) || prepare_profile()
    names = ARGS == ["all"] ? [sort(collect(keys(DEMOS))); "birthday"] : ARGS
    foreach(n -> n == "birthday" ? screenshot() : record(n), names)
end
