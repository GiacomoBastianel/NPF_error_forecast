# Run configuration (TOML) -> data, models, periods.

const DEFAULT_QS = [0.01, 0.05, 0.25, 0.5, 0.75, 0.95, 0.99]

_date(x) = x isa Date ? x : x isa DateTime ? Date(x) : Date(String(x))
_inf(x) = x isa AbstractString && lowercase(x) in ("inf", "all") ? Inf : Float64(x)

"""
    build_model(d::Dict) -> ErrorModel

Model from a config table; `type` is "climatology", "quantile_linear" or "quantile_gbm",
the other keys are the model's keyword arguments (see their docstrings).
"""
function build_model(d::AbstractDict)
    t = get(d, "type", "climatology")
    kw = Dict{Symbol,Any}()
    for (k, v) in d
        k in ("type", "name") && continue
        s = Symbol(k)
        kw[s] = s in (:season, :bootstrap) ? Symbol(v) : s === :history_start ? _date(v) :
                s in (:history_years, :halflife_years) ? _inf(v) :
                s === :scale_bounds ? Tuple(Float64.(v)) : s === :features ? String.(v) : v
    end
    T = t == "climatology" ? Climatology : t == "quantile_linear" ? QuantileLinear : t == "quantile_gbm" ? QuantileGBM :
        error("unknown model type \"$t\" (climatology, quantile_linear, quantile_gbm)")
    try
        return T(; kw...)
    catch err
        err isa MethodError && error("invalid option for model type \"$t\": $(join(keys(kw), ", ")); see ?$(nameof(T))")
        rethrow()
    end
end

"""
    load_data(cfg) -> Panel

JAO data from `data.jao_dir` (default data/jao), plus ENTSO-E (`data.entsoe_dir`) and
weather (`data.weather_dir`) caches when present.
"""
function load_data(cfg::AbstractDict; root::AbstractString=pwd())
    d = get(cfg, "data", Dict())
    path(k, default) = (x = get(d, k, default); isabspath(x) ? x : joinpath(root, x))
    p = read_jao(path("jao_dir", "data/jao"))
    load_entsoe!(p, path("entsoe_dir", "data/entsoe"))
    load_weather!(p, path("weather_dir", "data/weather"))
    return p
end

"""
    period_days(kind, start; stop=nothing) -> Vector{Date}

Local days of a target period: "year", "quarter", "month", "week" (7 days from `start`),
"day" or "custom" (`start` to `stop`). For year/quarter/month, `start` is moved to the
beginning of its period.
"""
function period_days(kind::AbstractString, start::Date; stop=nothing)
    kind == "year" && return collect(firstdayofyear(start):Day(1):lastdayofyear(start))
    kind == "quarter" && return collect(firstdayofquarter(start):Day(1):lastdayofquarter(start))
    kind == "month" && return collect(firstdayofmonth(start):Day(1):lastdayofmonth(start))
    kind == "week" && return collect(start:Day(1):start+Day(6))
    kind == "day" && return [start]
    kind == "custom" && return collect(start:Day(1):_date(stop))
    error("unknown period \"$kind\" (year, quarter, month, week, day, custom)")
end

"Start of the next period of `kind` after local date `d` (weeks start on Monday)."
function next_period_start(kind::AbstractString, d::Date)
    kind == "year" && return firstdayofyear(d) + Year(1)
    kind == "quarter" && return firstdayofquarter(d) + Month(3)
    kind == "month" && return firstdayofmonth(d) + Month(1)
    kind == "week" && return firstdayofweek(d) + Day(7)
    return d + Day(1)
end

"Consecutive periods of `kind` whose start lies in [from, to]."
function period_starts(kind::AbstractString, from::Date, to::Date)
    s = kind == "year" ? firstdayofyear(from) : kind == "quarter" ? firstdayofquarter(from) :
        kind == "month" ? firstdayofmonth(from) : kind == "week" ? firstdayofweek(from) : from
    s < from && (s = next_period_start(kind, s))
    out = Date[]
    while s <= to
        push!(out, s); s = next_period_start(kind, s)
    end
    return out
end

_models(cfg) = [(String(get(d, "name", get(d, "type", "model$i"))), build_model(d)) for (i, d) in enumerate(get(cfg, "models", [get(cfg, "model", Dict())]))]
_zones(cfg, sect) = (z = get(get(cfg, sect, Dict()), "zones", "all"); z == "all" ? copy(ZONES) : String.(z))
