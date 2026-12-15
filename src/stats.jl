# Weighted quantiles and forecast scores.

"""
    wquantile(v, w, qs)

Weighted quantiles of `v` (weights `w`) at probabilities `qs`. Each value sits at the
middle of its weight in the cumulative distribution and quantiles are interpolated
linearly between values (with equal weights this is the Hazen definition).
"""
function wquantile(v::AbstractVector{<:Real}, w::AbstractVector{<:Real}, qs)
    isempty(v) && return fill(NaN, length(qs))
    perm = sortperm(v)
    vs, ws = v[perm], w[perm]
    W = sum(ws)
    c = (cumsum(ws) .- ws ./ 2) ./ W
    return [_interp(vs, c, q) for q in qs]
end

function _interp(vs, c, q)
    q <= c[1] && return Float64(vs[1])
    q >= c[end] && return Float64(vs[end])
    k = searchsortedlast(c, q)
    t = (q - c[k]) / (c[k+1] - c[k])
    return (1 - t) * vs[k] + t * vs[k+1]
end

pinball(y, q, τ) = y >= q ? τ * (y - q) : (1 - τ) * (q - y)

"Make the quantiles in each row non-decreasing (avoids crossing quantiles)."
sortrows!(Q::AbstractMatrix) = (for i in axes(Q, 1); sort!(view(Q, i, :)); end; Q)

const INTERVALS = [(0.25, 0.75), (0.05, 0.95), (0.01, 0.99)]
intervalname(lo, hi) = "cov$(round(Int, 100(hi - lo)))"

"""
    hourly_scores(y, Q, qs)

Scores of hourly quantile forecasts `Q` (rows = hours, columns = `qs`) against outcomes
`y` (NaN = unknown, skipped):

- `pinball`: mean pinball (quantile) loss over hours and quantiles, in MW (lower is better);
  twice this approximates the CRPS.
- `cov50`, `cov90`, `cov98`: share of hours inside the central 50/90/98% intervals,
  when both ends are among `qs` (ideal: 0.50 / 0.90 / 0.98).
- `is90`: interval score of the 90% interval (width plus penalties for misses), in MW.
"""
function hourly_scores(y::AbstractVector, Q::AbstractMatrix, qs::AbstractVector)
    ok = findall(!isnan, y)
    res = Dict{String,Float64}("n" => length(ok))
    isempty(ok) && return res
    pl = 0.0
    for i in ok, (j, τ) in enumerate(qs)
        pl += pinball(y[i], Q[i, j], τ)
    end
    res["pinball"] = pl / (length(ok) * length(qs))
    for (lo, hi) in INTERVALS
        a, b = findfirst(≈(lo), qs), findfirst(≈(hi), qs)
        (a === nothing || b === nothing) && continue
        res[intervalname(lo, hi)] = count(i -> Q[i, a] <= y[i] <= Q[i, b], ok) / length(ok)
        if (lo, hi) == (0.05, 0.95)
            α = 0.1
            res["is90"] = mean(Q[i, b] - Q[i, a] + 2 / α * max(Q[i, a] - y[i], 0) + 2 / α * max(y[i] - Q[i, b], 0) for i in ok)
        end
    end
    return res
end

"Rank of `x` among `draws` as a probability (PIT); uniform on [0,1] for a calibrated forecast."
pit(x::Real, draws::AbstractVector) = (count(<(x), draws) + 0.5count(==(x), draws)) / length(draws)
