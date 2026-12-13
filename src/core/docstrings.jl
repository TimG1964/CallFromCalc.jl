# Descriptions for the sheet's function wizard, from a function's docstring.
#
# Provenance: copied unchanged from CallFromExcel.jl src/expose.jl (MIT, (c) Philip Swannell),
# _docstring through _fit, except that _fit's default limit is passed by the caller
# (description_limit(host)) where the sheet's limit differs from Excel's 255.


# The raw text of f's docstring - the one for method m if there are several - or "".
function _docstring(f, m)
    binding = Base.Docs.Binding(parentmodule(f), nameof(f))
    sig = Base.tuple_type_tail(m.sig)
    found = String[]
    matching = Pair{Any,String}[]
    whole = String[]
    own = String[]
    for mod in Base.Docs.modules
        meta = Base.Docs.meta(mod)
        haskey(meta, binding) || continue
        for (docsig, ds) in meta[binding].docs
            text = join(string.(ds.text))
            if docsig === Union{}
                push!(whole, text)
            elseif sig <: docsig
                push!(matching, docsig => text)
            end
            mod === binding.mod && push!(own, text)
            push!(found, text)
        end
    end
    # Of the docstrings whose signatures take m's, the most specific: some are loose, as
    # eigvals(A, B)'s, which takes eigvals(A) too.
    isempty(matching) || return last(matching[argmax([count(o -> d <: first(o), matching) for (d, _) in matching])])
    # Else the docstring for the function as a whole, which Julia records with signature
    # Union{}; else the only one from the function's own module, rather than one a package
    # adds for its own method. So shuffle gets Random's docstring, not DataFrames' for
    # shuffle(df) - Random's being for the whole function on Julia 1.13, for shuffle(rng, v)
    # on 1.10.
    length(whole) == 1 && return only(whole)
    length(own) == 1 && return only(own)
    length(found) == 1 ? only(found) : ""
end

# Markdown to one line of plain text: links keep their text, code and bold lose their marks,
# footnote references ([^1]) go, and math (``...``) becomes plain text as _plain_math gives it.
function _plain(s::AbstractString)
    s = replace(s, r"``([^`]+)``" => m -> _plain_math(m[3:end-2]))
    s = replace(s, r"\[([^\]]*)\]\([^)]*\)" => s"\1")
    s = replace(s, r"\s*,?\s*\[\^[^\]]+\]" => "")
    s = replace(s, "`" => "", "**" => "")
    # Italics, *word* or _word_, but not u*a + v*b or a_i, where a letter or digit touches
    # the mark on the outside.
    s = replace(s, r"(?<![\w*])\*([^*\s][^*]*?)\*(?![\w*])" => s"\1")
    s = replace(s, r"(?<![\w])_([^_\s][^_]*?)_(?![\w])" => s"\1")
    strip(replace(s, r"\s+" => " "))
end

# LaTeX as plain text, for the commonest commands in docstrings' math (``...``); any other
# command loses its backslash.
const _LATEX_SYMBOLS = Dict(
    "le" => "≤", "leq" => "≤", "ge" => "≥", "geq" => "≥", "ne" => "≠", "neq" => "≠",
    "cdot" => "·", "times" => "×", "pm" => "±", "infty" => "∞", "approx" => "≈",
    "ldots" => "...", "dots" => "...", "cdots" => "...", "in" => "∈", "to" => "→",
    "sum" => "Σ", "prod" => "∏", "int" => "∫", "partial" => "∂", "sqrt" => "√",
    "alpha" => "α", "beta" => "β", "gamma" => "γ", "delta" => "δ", "epsilon" => "ε",
    "varepsilon" => "ε", "theta" => "θ", "lambda" => "λ", "mu" => "μ", "pi" => "π",
    "sigma" => "σ", "tau" => "τ", "phi" => "φ", "omega" => "ω", "Gamma" => "Γ",
    "Delta" => "Δ", "Sigma" => "Σ", "Omega" => "Ω")

function _plain_math(s::AbstractString)
    # Sub- and superscripts in braces first, so they don't nest in other commands' braces:
    # x^{k-1} -> x^(k-1); a single character needs none.
    s = replace(s, r"([_^])\{([^{}]*)\}" => s"\1(\2)")
    s = replace(s, r"\\pmod\s*\{?([^}\s]*)\}?" => s"(mod \1)")
    s = replace(s, r"\\sqrt\{([^{}]*)\}" => s"√(\1)")
    s = replace(s, r"\\frac\{([^{}]*)\}\{([^{}]*)\}" => s"(\1)/(\2)")
    s = replace(s, r"\\binom\{([^{}]*)\}\{([^{}]*)\}" => s"binomial(\1, \2)")
    s = replace(s, r"\\(?:mathrm|operatorname|text|mathbf|mathit)\{([^{}]*)\}" => s"\1")
    s = replace(s, r"\\(?:left|right|,|;|!|quad)" => "")
    s = replace(s, r"\\([A-Za-z]+)" => m -> get(_LATEX_SYMBOLS, m[2:end], m[2:end]))
    s = replace(s, r"[{}]" => "")
    strip(replace(s, r"\s+" => " "))
end

# The docstring's lines, and the index of the first after its signature (indented or fenced
# code) and the blank lines after that.
function _after_signature(doc::AbstractString)
    lines = split(doc, '\n')
    i = 1
    skip_blank() = while i <= length(lines) && isempty(strip(lines[i])); i += 1; end
    skip_blank()
    if i <= length(lines) && startswith(lines[i], "```")
        i += 1
        while i <= length(lines) && !startswith(lines[i], "```"); i += 1; end
        i += 1
    else
        while i <= length(lines) && (startswith(lines[i], "    ") || startswith(lines[i], "\t")); i += 1; end
    end
    skip_blank()
    lines, i
end

# The docstring's first paragraph after its signature, for registration.
function _doc_description(doc::AbstractString)
    lines, i = _after_signature(doc)
    para = String[]
    while i <= length(lines) && !isempty(strip(lines[i])) && !startswith(lines[i], "#")
        push!(para, lines[i]); i += 1
    end
    _plain(join(para, " "))
end

# A Markdown heading, which ends the description ("# Arguments", "# Examples"...).
const _HEADING = r"^#+\s"

# The docstring's whole description, for IntelliSense: everything after its signature up to
# the first heading, as _plain_paragraphs gives it. Left out, as a tooltip can't show them
# well: fenced code blocks, admonitions (!!! note, !!! compat "Julia 1.4"...) and footnote
# definitions ([^1]: ...), each with its indented lines, and a sentence left saying only
# "see" once footnote references are gone ("For more information, see [^1], [^2].").
function _doc_full_description(doc::AbstractString)
    lines, i = _after_signature(doc)
    kept = String[]
    infence = false
    inblock = false        # in an admonition or footnote definition
    while i <= length(lines) && !(!infence && occursin(_HEADING, lines[i]))
        l = lines[i]
        i += 1
        if startswith(lstrip(l), "```")
            infence = !infence
            continue
        end
        infence && continue
        if startswith(l, "!!!") || occursin(r"^\[\^[^\]]+\]:", l)
            inblock = true
            continue
        end
        if inblock
            (isempty(strip(l)) || startswith(l, " ") || startswith(l, "\t")) && continue
            inblock = false
        end
        push!(kept, l)
    end
    text = _plain_paragraphs(join(kept, '\n'))
    paragraphs = filter(p -> !occursin(r"^(For more information, )?[Ss]ee( also)?:?\.?$", p), split(text, "\n\n"))
    join(paragraphs, "\n\n")
end

# A list item's first line: "- ", "* ", "+ ", "1. " or "1) ".
const _LIST_ITEM = r"^\s*([-*+]|[0-9]+[.)])\s"

# Markdown to plain text keeping its layout: paragraphs (separated by blank lines) stay
# separate, and each list item starts a line; other line breaks are spaces, as in Markdown.
# Each line is as _plain gives it.
function _plain_paragraphs(s::AbstractString)
    paragraphs = String[]
    for para in split(strip(s), r"\n[ \t]*\n")
        out = String[]
        for l in split(para, '\n')
            isempty(strip(l)) && continue
            if isempty(out) || occursin(_LIST_ITEM, l)
                push!(out, l)
            else
                out[end] *= " " * l
            end
        end
        isempty(out) || push!(paragraphs, join(_plain.(out), '\n'))
    end
    join(paragraphs, "\n\n")
end

# The docstring's "# Arguments" list: argument name => description, as Markdown, with its
# line breaks (an item continued on further lines, perhaps after a blank line), for _plain
# or _plain_paragraphs.
function _doc_arguments(doc::AbstractString)
    result = Dict{String,String}()
    lines = split(doc, '\n')
    start = findfirst(l -> occursin(r"^#+\s*Arguments\s*$", l), lines)
    start === nothing && return result
    item = r"^\s*[-*+]\s+`([^`:=]+)[^`]*`\s*[:\-]?\s*(.*)$"
    current = nothing
    for l in lines[start+1:end]
        if (c = match(item, l)) !== nothing
            current = String(strip(c[1]))
            result[current] = c[2]
        elseif current !== nothing && isempty(strip(l))
            result[current] *= "\n"                    # perhaps a paragraph break within the item
        elseif current !== nothing && (startswith(l, " ") || startswith(l, "\t"))
            result[current] *= "\n" * strip(l)         # an item continued on the next line
        elseif startswith(l, "#") || !isempty(strip(l))
            break                                      # the list has ended
        end
    end
    Dict(k => String(strip(v)) for (k, v) in result)
end

# Excel-DNA's limit for descriptions is 255 characters; 253 as for the add-in's own (see
# the test "Function and argument descriptions fit Excel's limit").
_fit(s::AbstractString, limit::Int=253) = length(s) <= limit ? String(s) : first(s, limit - 3) * "..."
