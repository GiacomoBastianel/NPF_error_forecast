# The hourly panel: one row per UTC hour, one column per zone, for each variable.

"""
    Panel

Hourly data on a contiguous UTC grid.

- `actual`, `forecast`: Core net positions (MW); `error = actual - forecast`. `NaN` = missing.
- `vars`: other hourly variables per zone (same shape), e.g. `"d2cf_load"`, `"d2cf_gen"`,
  `"entsoe_load"`, `"entsoe_wind"`, `"entsoe_solar"`, `"wx_wind100"`, `"wx_ghi"`, `"wx_temp"`.

Local (CET/CEST) date and hour of every row are precomputed, as are the row ranges of
every local day.
"""
struct Panel
    time::Vector{DateTime}
    zones::Vector{String}
    actual::Matrix{Float64}
    forecast::Matrix{Float64}
    vars::Dict{String,Matrix{Float64}}
    ldate::Vector{Date}
    lhour::Vector{Int}
    days::Vector{Date}
    dayrows::Vector{UnitRange{Int}}
end

function Panel(time::Vector{DateTime}, zones::Vector{String}, actual::Matrix{Float64},
               forecast::Matrix{Float64}, vars::Dict{String,Matrix{Float64}}=Dict{String,Matrix{Float64}}())
    n = length(time)
    @assert all(diff(time) .== Hour(1)) "panel time must be a contiguous hourly grid"
    @assert size(actual) == size(forecast) == (n, length(zones))
    tl = to_local.(time)
    ldate, lhour = Date.(tl), hour.(tl)
    days, dayrows = Date[], UnitRange{Int}[]
    i = 1
    while i <= n
        j = i
        while j < n && ldate[j+1] == ldate[i]
            j += 1
        end
        push!(days, ldate[i]); push!(dayrows, i:j)
        i = j + 1
    end
    return Panel(time, zones, actual, forecast, vars, ldate, lhour, days, dayrows)
end

errors(p::Panel) = p.actual .- p.forecast
zindex(p::Panel, z::AbstractString) = (i = findfirst(==(z), p.zones); i === nothing ? error("zone $z not in panel") : i)
rowof(p::Panel, t::DateTime) = Int(Dates.value(t - p.time[1]) ÷ 3_600_000) + 1
"Row of `t`, or 0 when `t` is outside the panel."
saferow(p::Panel, t::DateTime) = (r = rowof(p, t); 1 <= r <= length(p.time) ? r : 0)

"Last UTC hour at which both actual and forecast are known for all zones (or any zone with `all=false`)."
function last_complete_hour(p::Panel; all::Bool=false)
    ok = .!isnan.(p.actual) .& .!isnan.(p.forecast)
    rows = all ? vec(Base.all(ok; dims=2)) : vec(any(ok; dims=2))
    i = findlast(rows)
    return i === nothing ? p.time[1] : p.time[i]
end

"""
    attach!(p, name, times, values, zones)

Add an hourly variable to the panel, aligned on UTC hours. `values` has one column per
entry of `zones`; zones not given stay `NaN`.
"""
function attach!(p::Panel, name::AbstractString, times::AbstractVector{DateTime}, values::AbstractMatrix, zones::AbstractVector)
    M = get!(() -> fill(NaN, length(p.time), length(p.zones)), p.vars, String(name))
    for (j, z) in enumerate(zones)
        zi = findfirst(==(String(z)), p.zones)
        zi === nothing && continue
        for (k, t) in enumerate(times)
            r = saferow(p, t)
            r > 0 && (M[r, zi] = Float64(values[k, j]))
        end
    end
    return p
end

"Mean per UTC hour of sub-hourly (e.g. 15-minute) values; returns sorted hours and means."
function hourly_mean(times::AbstractVector{DateTime}, values::AbstractVector{<:Real})
    acc = Dict{DateTime,Tuple{Float64,Int}}()
    for (t, v) in zip(times, values)
        isnan(v) && continue
        h = floor(t, Hour)
        s, n = get(acc, h, (0.0, 0))
        acc[h] = (s + v, n + 1)
    end
    hs = sort!(collect(keys(acc)))
    return hs, [acc[h][1] / acc[h][2] for h in hs]
end
