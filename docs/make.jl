# Builds the documentation site. From the repository root (with Julia 1.11 or later):
#
#     julia --project=docs -e "using Pkg; Pkg.instantiate()"    (once)
#     julia --project=docs docs/make.jl
#
# then open docs/build/index.html. Or, for a preview that refreshes as pages are edited,
# with LiveServer.jl in your default environment:
#
#     julia --project=docs -e "using LiveServer; servedocs()"
#
# The images live in images/ at the repository root, where the README uses them, and are
# copied into docs/src/assets/images/ (not committed) for each build. docs/gifs/ holds the
# scripts that record them.
#
# The site's structure and much of its text are adapted from CallFromExcel.jl's documentation
# (https://github.com/PGS62/CallFromExcel.jl, MIT, (c) Philip Swannell); see LICENSE.

using Documenter
using CallFromCalc

const ROOT = dirname(@__DIR__)
const IMAGES = joinpath(@__DIR__, "src", "assets", "images")
mkpath(IMAGES)
for f in readdir(joinpath(ROOT, "images"))
    cp(joinpath(ROOT, "images", f), joinpath(IMAGES, f); force=true)
end

makedocs(;
    sitename = "CallFromCalc.jl",
    authors = "Tim Gebbels",
    modules = [CallFromCalc],
    format = Documenter.HTML(;
        prettyurls = get(ENV, "CI", "false") == "true",
        canonical = "https://timg1964.github.io/CallFromCalc.jl/stable/",
        edit_link = "main",
        size_threshold = 400_000,
    ),
    pages = [
        "Home" => "index.md",
        "Installation" => "installation.md",
        "Worksheet functions" => "functions.md",
        "Object handles" => "handles.md",
        "Your own worksheet functions" => "own_functions.md",
        "Marshalling" => "marshalling.md",
        "Attaching to a running Julia session" => "attaching.md",
        "Debugging" => "debugging.md",
        "Performance" => "performance.md",
        "How CallFromCalc works" => "how_it_works.md",
        "Differences from CallFromExcel" => "differences.md",
        "Julia API" => "api.md",
    ],
    # The worksheet functions are documented in these pages; only the Julia API page uses
    # docstrings, so don't require every docstring in the package to appear.
    checkdocs = :none,
    # Examples need Calc, so they aren't run.
    doctest = false,
)

# Publishes to the gh-pages branch, served by GitHub Pages at
# https://timg1964.github.io/CallFromCalc.jl/ - only when run by GitHub Actions
# (.github/workflows/Documentation.yml); run locally, it does nothing. Pushes to main update
# /dev; release tags update /stable.
deploydocs(;
    repo = "github.com/TimG1964/CallFromCalc.jl.git",
    devbranch = "main",
    push_preview = false,
)
