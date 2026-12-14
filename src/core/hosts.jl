# What a host package (CallFromCalc, perhaps one day CallFromExcel) tells the core about its
# spreadsheet. Each host defines a subtype of SheetHost and methods of these functions.

"""
    SheetHost

A spreadsheet application. Hosts define methods for:

- `sheet_types(h)`: the Julia types arguments arrive as (used to choose which method of a
  function a sheet can call).
- `default_sheet_name(h, julia_name)`: the sheet name of a function exposed without `name=`.
- `check_sheet_name(h, name, is_default, existing_names)`: throw an `ArgumentError` if `name` can't
  be a worksheet function name.
- `description_limit(h)`: the longest description the sheet can show (characters).
- `coerce_value(h, T, x)`: `x`, as received from the sheet, converted for an argument declared
  as `T`, or `x` unchanged (see coerce.jl for the generic rules, which run first).
"""
abstract type SheetHost end

sheet_types(::SheetHost) = (Float64, String, Nothing, Vector{Float64}, Matrix{Float64},
                            Vector{String}, Matrix{String}, Vector{Any}, Matrix{Any})
default_sheet_name(::SheetHost, julia_name::AbstractString) = "jl." * julia_name
check_sheet_name(::SheetHost, name, is_default, existing) = nothing
description_limit(::SheetHost) = 253
coerce_value(::SheetHost, @nospecialize(T), x) = x
