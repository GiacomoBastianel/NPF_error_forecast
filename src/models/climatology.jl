# History-based ("climatological") error ranges, for any horizon.
#
# The range for a target hour is the weighted distribution of past errors that match it:
# the same local hour of day, a season window around the same date (or the same calendar
# month), within a chosen history, optionally weighting recent years more. Optionally the
# whole range is scaled by how volatile the errors have been recently compared with what
# history says for those weeks; that adjustment fades out with lead time.
#
# For statistics of a whole period (its mean error, MAE, P1/P99 ...) the model resamples
# whole historical days matched to the season, in blocks of consecutive days, which keeps
# the strong hour-to-hour and day-to-day dependence of the errors.

abstract type ErrorModel end

"""
    Climatology(; season=:window, window_days=30, by_hour=true, history_years=Inf,
                  history_start=nothing, halflife_years=Inf, scale_recent_days=0,
                  scale_decay_days=60, min_pool=50)

- `season`: `:window` (± `window_days` around the target date in every year), `:month`
  (same calendar month) or `:none` (all of history).
- `by_hour`: match the local hour of day.
- `history_years` / `history_start`: limit the history used (counted back from the issue time).
- `halflife_years`: recency weighting; an error `halflife_years` older weighs half as much.
- `scale_recent_days`: if > 0, scale the ranges by (MAE of the last N days) / (MAE history
  expects for those days), bounded to [0.5, 2]; the effect decays as exp(-lead / scale_decay_days).
- `min_pool`: if a matched pool has fewer values, all seasons are used for that hour.
- `bootstrap`: how period statistics are simulated. `:by_year` (default) draws one past year
  per simulation (weighted by `halflife_years`) and takes that year's days around the same
  dates, so each simulated period keeps the error level of a single year; `:pooled` draws
  every block from all years. Year-to-year changes in the error level make `:pooled` too
  narrow for period MAE and percentiles (see the backtests).
"""
Base.@kwdef struct Climatology <: ErrorModel
    season::Symbol = :window
    window_days::Int = 30
    by_hour::Bool = true
    history_years::Float64 = Inf
    history_start::Union{Date,Nothing} = nothing
    halflife_years::Float64 = Inf
    scale_recent_days::Int = 0
    scale_decay_days::Float64 = 60.0
    scale_bounds::Tuple{Float64,Float64} = (0.5, 2.0)
    min_pool::Int = 50
    bootstrap::Symbol = :by_year
end

struct FittedClimatology
    m::Climatology
    zone::String
    issue::DateTime
    # hour-level pools, one per local hour (or one in total if !by_hour)
    hsd::Vector{Vector{Int}}
    hmon::Vector{Vector{Int}}
    hval::Vector{Vector{Float64}}
    hw::Vector{Vector{Float64}}
    # complete-enough historical days, for the bootstrap
    days::Vector{Date}
    derr::Vector{Vector{Float64}}
    dw::Vector{Float64}
    ratio::Float64
    cache::Dict{Tuple{Int,Int},Tuple{Vector{Float64},Vector{Float64}}}
end

const YEAR_MS = 365.25 * 86_400_000

function _in_history(m::Climatology, t::DateTime, issue::DateTime)
    t < issue || return false
    isfinite(m.history_years) && Dates.value(issue - t) > m.history_years * YEAR_MS && return false
    m.history_start !== nothing && Date(to_local(t)) < m.history_start && return false
    return true
end
_weight(m::Climatology, t::DateTime, issue::DateTime) =
    isfinite(m.halflife_years) ? 0.5^(Dates.value(issue - t) / YEAR_MS / m.halflife_years) : 1.0

function fit_model(m::Climatology, p::Panel, zone::AbstractString, issue::DateTime; qs=Float64[])
    f = _fit_clim(m, p, zone, issue)
    m.scale_recent_days > 0 || return f
    # recent volatility relative to what history (before the recent window) expects
    cut = issue - Day(m.scale_recent_days)
    base = _fit_clim(m, p, zone, cut)
    zi = zindex(p, zone)
    num, den = 0.0, 0.0
    for r in eachindex(p.time)
        (cut <= p.time[r] < issue) || continue
        e = p.actual[r, zi] - p.forecast[r, zi]
        isnan(e) && continue
        v, w = _pool(base, p.lhour[r], p.ldate[r])
        isempty(v) && continue
        num += abs(e); den += sum(abs.(v) .* w) / sum(w)
    end
    ratio = den > 0 ? clamp(num / den, m.scale_bounds...) : 1.0
    return FittedClimatology(m, f.zone, issue, f.hsd, f.hmon, f.hval, f.hw, f.days, f.derr, f.dw, ratio, f.cache)
end

function _fit_clim(m::Climatology, p::Panel, zone::AbstractString, issue::DateTime)
    zi = zindex(p, zone)
    nh = m.by_hour ? 24 : 1
    hsd, hmon, hval, hw = [Int[] for _ in 1:nh], [Int[] for _ in 1:nh], [Float64[] for _ in 1:nh], [Float64[] for _ in 1:nh]
    days, derr, dw = Date[], Vector{Float64}[], Float64[]
    for (d, rows) in enumerate(p.dayrows)
        _in_history(m, p.time[first(rows)], issue) || continue
        de = Float64[]
        for r in rows
            p.time[r] < issue || continue
            e = p.actual[r, zi] - p.forecast[r, zi]
            isnan(e) && continue
            k = m.by_hour ? p.lhour[r] + 1 : 1
            push!(hsd[k], seasonday(p.ldate[r])); push!(hmon[k], month(p.ldate[r]))
            push!(hval[k], e); push!(hw[k], _weight(m, p.time[r], issue))
            push!(de, e)
        end
        if length(de) >= 20
            push!(days, p.days[d]); push!(derr, de); push!(dw, _weight(m, p.time[first(rows)], issue))
        end
    end
    isempty(days) && error("no history for $zone before $issue")
    return FittedClimatology(m, String(zone), issue, hsd, hmon, hval, hw, days, derr, dw, 1.0, Dict())
end

_matches(m::Climatology, sd, mon, sd0, mon0) =
    m.season === :window ? seasondist(sd, sd0) <= m.window_days : m.season === :month ? mon == mon0 : true

"Matched values and weights for a local hour and date."
function _pool(f::FittedClimatology, lh::Integer, d::Date)
    m = f.m
    k = m.by_hour ? lh + 1 : 1
    sd0, mon0 = seasonday(d), month(d)
    key = (k, m.season === :window ? sd0 : m.season === :month ? mon0 : 0)
    get!(f.cache, key) do
        idx = [i for i in eachindex(f.hval[k]) if _matches(m, f.hsd[k][i], f.hmon[k][i], sd0, mon0)]
        length(idx) < m.min_pool && (idx = collect(eachindex(f.hval[k])))
        (f.hval[k][idx], f.hw[k][idx])
    end
end

"Scale factor for a target time: recent-volatility ratio, fading with lead time."
_scale(f::FittedClimatology, t::DateTime) =
    1 + (f.ratio - 1) * exp(-max(0, Dates.value(t - f.issue)) / 86_400_000 / f.m.scale_decay_days)

"""
    predict_quantiles(fitted, p, times, qs) -> Matrix

Quantiles (columns `qs`) of the error for each UTC hour in `times`; for the climatology the
times may lie in the future, beyond the panel.
"""
function predict_quantiles(f::FittedClimatology, p::Union{Panel,Nothing}, times::AbstractVector{DateTime}, qs)
    Q = Matrix{Float64}(undef, length(times), length(qs))
    for (i, t) in enumerate(times)
        tl = to_local(t)
        v, w = _pool(f, hour(tl), Date(tl))
        Q[i, :] .= wquantile(v, w, qs) .* _scale(f, t)
    end
    return Q
end

supports_bootstrap(::FittedClimatology) = true
supports_bootstrap(_) = false

const PERIOD_STATS = ["bias", "mae", "rmse", "p01", "p05", "p95", "p99", "maxabs"]

"Statistics of the hourly errors of one period, in the order of PERIOD_STATS."
function period_stats(e::AbstractVector{Float64})
    s = sort(e)
    q(x) = _interp(s, ((1:length(s)) .- 0.5) ./ length(s), x)
    return [mean(e), mean(abs, e), sqrt(mean(abs2, e)), q(0.01), q(0.05), q(0.95), q(0.99), maximum(abs, e)]
end

"""
    bootstrap_period(fitted, days; B=1000, block_days=3.0, rng) -> Matrix (B × PERIOD_STATS)

Simulate `B` versions of the target local `days` by drawing historical days from the
matched season (weighted by recency), continuing with the following historical day with
probability 1 - 1/block_days (blocks of `block_days` days on average), then compute the
period statistics of each simulation.
"""
function bootstrap_period(f::FittedClimatology, days::AbstractVector{Date}; B::Integer=1000, block_days::Real=7.0,
                          rng::AbstractRNG=Random.default_rng())
    m = f.m
    sds, mons = seasonday.(f.days), month.(f.days)
    pools = Dict{Int,Tuple{Vector{Int},Vector{Float64}}}()
    function pool(d)
        key = m.season === :window ? seasonday(d) : m.season === :month ? month(d) : 0
        get!(pools, key) do
            idx = [i for i in eachindex(f.days) if _matches(m, sds[i], mons[i], seasonday(d), month(d))]
            length(idx) < 10 && (idx = collect(eachindex(f.days)))
            (idx, cumsum(f.dw[idx]))
        end
    end
    scales = [_scale(f, local_to_utc(DateTime(d)) + Hour(12)) for d in days]
    # by-year mode: candidate years back (k = 1, 2, ...) with data around the period, weighted by recency
    halfw = m.season === :window ? m.window_days : m.season === :month ? 0 : 182
    function yearpool(d, k)
        a = d - Year(k)
        lo, hi = m.season === :month ? (firstdayofmonth(a), lastdayofmonth(a)) : (a - Day(halfw), a + Day(halfw))
        i0, i1 = searchsortedfirst(f.days, lo), searchsortedlast(f.days, hi)
        return i0:i1
    end
    ks = m.bootstrap === :by_year ? [k for k in 1:10 if length(yearpool(days[1], k)) >= 5] : Int[]
    kw = cumsum([isfinite(m.halflife_years) ? 0.5^(k / m.halflife_years) : 1.0 for k in ks])
    out = Matrix{Float64}(undef, B, length(PERIOD_STATS))
    buf = Float64[]
    pcont = 1 - 1 / block_days
    for b in 1:B
        empty!(buf)
        cur = 0
        yk = isempty(ks) ? 0 : ks[min(searchsortedfirst(kw, rand(rng) * kw[end]), length(ks))]
        for (k, d) in enumerate(days)
            if cur > 0 && cur < length(f.days) && f.days[cur+1] == f.days[cur] + Day(1) && rand(rng) < pcont
                cur += 1
            elseif yk > 0 && !isempty(yearpool(d, yk))
                r = yearpool(d, yk)
                cur = r[rand(rng, 1:length(r))]
            else
                idx, cw = pool(d)
                cur = idx[min(searchsortedfirst(cw, rand(rng) * cw[end]), length(idx))]
            end
            append!(buf, f.derr[cur] .* scales[k])
        end
        out[b, :] .= period_stats(buf)
    end
    return out
end
