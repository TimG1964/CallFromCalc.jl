# TEST FIXTURE: the kind of file a user would `include` to expose functions to Calc.
# With ENV["CFO_EXTRA"] = "1" it also exposes JL.GONE, to test a function that was registered
# with LibreOffice but isn't exposed in the running Julia session.
using CallFromODS, Dates

"""
    birthday(people, days=365)

The probability that, in a group of people, at least two share a birthday.

# Arguments
- `people`: the number of people in the group.
- `days`: the number of days in the year.
"""
@calc broadcast=true function birthday(people::Int, days::Int=365)
    1 - prod((days - k) / days for k in 0:people-1)
end

"""
    weekday(d)

The day of the week of a date, in English.

# Arguments
- `d`: a date.
"""
@calc weekday(d::Date) = Dates.dayname(d)

"Sample standard deviation."
@calc name="JL.σ" sd(v::Vector{Float64}) = sqrt(sum(abs2, v .- sum(v) / length(v)) / (length(v) - 1))

@calc colsum(m::Matrix{Float64}) = sum(m; dims=1)
@calc nextday(d::Date) = d + Day(1)
@calc countmissing(v::AbstractVector{Union{Missing,Float64}}) = count(ismissing, v)
@calc fails(x) = error("deliberate failure with x = $x")
expose_to_calc(uppercase; name="JL.UPPER", method=which(uppercase, (String,)))

get(ENV, "CFO_EXTRA", "") == "1" && @eval @calc gone(x) = x
