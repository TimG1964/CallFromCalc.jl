# The startup file used by the demos: the functions that their formulas call by name.
using CallFromCalc, Random, Statistics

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

@calc handle=true sample(n, σ) = σ .* randn(Int(n))
@calc histogram(x, edges) = [count(v -> lo <= v < hi, x) for (lo, hi) in zip(edges, edges[2:end])]

expose_to_calc(bitstring; broadcast=true)
expose_to_calc(reverse; broadcast=true, method=which(reverse, (String,)))
expose_to_calc(shuffle; name="SHUFFLE")
