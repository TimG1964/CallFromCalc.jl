# End-to-end test: dates, times and Booleans from Julia show as such in LibreOffice 27.2 or later.
#
#   julia --project=. test/e2e_formats.jl <fresh LibreOffice profile folder>
#
# A headless LibreOffice puts results of each type into cells, arrays, a table and an
# asynchronous function's cell, and reports the text that each cell shows. Dates, times and
# Booleans must look as Calc's own DATE, TIME and TRUE do. Then it does it again with
# CALLFROMCALC_NO_FORMATS set, and the results must be plain numbers, as they are in LibreOffice
# before 27.2, where both runs check that. Not part of Pkg.test: it needs LibreOffice and
# installs into the profile it is given.

using CallFromCalc, Test
using CallFromCalc: find_libreoffice, installme, uninstall

profile = abspath(ARGS[1])
work = mktempdir()
ENV["CALLFROMCALC_COMMS_DIR"] = mkpath(joinpath(work, "comms"))   # where installme() tells the add-in to look

startup = joinpath(work, "functions.jl")
write(startup, """
using CallFromCalc, Dates
"A date, after half a second."
@calc async=true slowdate() = (sleep(0.5); Date(2026, 12, 27))
""")
include(startup)
installme(; profile, startup)

include(joinpath(@__DIR__, "e2e_common.jl"))
for off in ("", "1")
    r = withenv("CALLFROMCALC_NO_FORMATS" => off) do
        run_macro(find_libreoffice(), profile, joinpath(@__DIR__, "e2e_formats.bas"))
    end
    formats = get(r, "supported", "") == "1" && off == ""
    shows(key) = get(r, key, "(none)")
    @testset "number formats $(formats ? "on" : "off")" begin
        date, yes, no = formats ? (shows("calc_date"), shows("calc_true"), shows("calc_false")) : ("46383", "1", "0")
        @test haskey(r, "async_date")                       # the macro got to its end
        @test shows("date") == shows("dates_1") == shows("dates_2") == shows("async_date") == date
        @test shows("true") == shows("bools_1") == yes && shows("bools_2") == no
        @test shows("table") == "[d][n][b][s][$date][1.5][$yes][x][][2.5][$no][y]"
        @test shows("days") == "3" && shows("number") == "1.5" && shows("text") == "2026-12-27"
        @test shows("user_format") == "46383.00"
        if formats
            @test date != "46383" && yes != "1"             # Calc's own are formatted
            @test shows("time") == shows("calc_time")
            @test startswith(shows("datetime"), first(date, 5)) && occursin(":00", shows("datetime"))
            @test shows("duration") == "36:00:00"
            @test shows("day_after") == date
        else
            @test shows("datetime") == "46383.25" && shows("duration") == "1.5" && shows("day_after") == "46383"
        end
    end
end
uninstall(; profile)
