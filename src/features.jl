# Explanatory variables for the conditional (hour-by-hour) models.
#
# Feature groups (choose them per model in the config):
#   "calendar"  hour of day, weekday, season (Fourier terms), own and Core-wide holidays
#   "d2cf"      the zone's D2CF forecast net position, vertical load and generation
#   "d2cf_all"  the D2CF forecast net positions of all other Core zones
#   "lags"      errors already known when the forecast is made: same hour and daily mean of
#               day D-L, and the mean and MAE of the 7 days up to D-L (L = known_lag_days)
#   "entsoe"    ENTSO-E day-ahead load, wind and solar forecasts of the zone
#   "weather"   zone-average wind speed at 100 m, irradiance and temperature

const FEATURE_GROUPS = ["calendar", "d2cf", "d2cf_all", "lags", "entsoe", "weather"]
const GROUP_VARS = Dict("d2cf" => ["d2cf_load", "d2cf_gen"], "entsoe" => ["entsoe_load", "entsoe_wind", "entsoe_solar"],
                        "weather" => ["wx_wind100", "wx_ghi", "wx_temp"])

"Panel day index of every row."
function rowday(p::Panel)
    rd = Vector{Int}(undef, length(p.time))
    for (d, r) in enumerate(p.dayrows)
        rd[r] .= d
    end
    return rd
end

"Daily mean error and MAE of zone column `zi` (NaN for days with fewer than 12 known hours)."
function daily_error_stats(p::Panel, zi::Integer)
    e = p.actual[:, zi] .- p.forecast[:, zi]
    dm, dmae = fill(NaN, length(p.days)), fill(NaN, length(p.days))
    for (d, r) in enumerate(p.dayrows)
        v = filter(!isnan, e[r])
        length(v) >= 12 || continue
        dm[d], dmae[d] = mean(v), mean(abs, v)
    end
    return dm, dmae
end

_nanmean(v) = (x = filter(!isnan, v); isempty(x) ? NaN : mean(x))

"""
    features(p, zone, rows; groups, known_lag_days=2) -> (X, names)

Feature matrix for panel `rows` of `zone`. Missing inputs are `NaN`.
"""
function features(p::Panel, zone::AbstractString, rows::AbstractVector{<:Integer};
                  groups::AbstractVector{<:AbstractString}, known_lag_days::Integer=2)
    zi = zindex(p, zone)
    cols, names = Vector{Vector{Float64}}(), String[]
    add!(name, v) = (push!(cols, Float64.(v)); push!(names, name))
    dates = p.ldate[rows]
    for g in groups
        if g == "calendar"
            h = p.lhour[rows]
            add!("hour_sin", sin.(2π .* h ./ 24)); add!("hour_cos", cos.(2π .* h ./ 24))
            add!("hour_sin2", sin.(4π .* h ./ 24)); add!("hour_cos2", cos.(4π .* h ./ 24))
            dow = dayofweek.(dates)
            for k in 2:7
                add!("dow$k", dow .== k)
            end
            sd = seasonday.(dates)
            add!("season_sin", sin.(2π .* sd ./ 366)); add!("season_cos", cos.(2π .* sd ./ 366))
            add!("holiday", isholiday.(Ref(zone), dates))
            share = Dict(d => mean(isholiday(z, d) for z in ZONES) for d in unique(dates))
            add!("core_holiday_share", [share[d] for d in dates])
        elseif g == "d2cf"
            add!("np_forecast", p.forecast[rows, zi])
            for v in GROUP_VARS["d2cf"]
                add!(v, _var(p, v)[rows, zi])
            end
        elseif g == "d2cf_all"
            for (j, z) in enumerate(p.zones)
                z == zone || add!("np_forecast_$z", p.forecast[rows, j])
            end
        elseif g == "lags"
            L = known_lag_days
            rd = rowday(p)
            e = p.actual[:, zi] .- p.forecast[:, zi]
            dm, dmae = daily_error_stats(p, zi)
            same, dlag, m7, mae7 = (fill(NaN, length(rows)) for _ in 1:4)
            for (k, r) in enumerate(rows)
                d = rd[r] - L
                d >= 1 || continue
                rr = p.dayrows[d]
                i = findfirst(x -> p.lhour[x] == p.lhour[r], rr)
                i === nothing || (same[k] = e[rr[i]])
                dlag[k] = dm[d]
                lo = max(1, d - 6)
                m7[k], mae7[k] = _nanmean(dm[lo:d]), _nanmean(dmae[lo:d])
            end
            add!("err_samehour_lag", same); add!("err_daymean_lag", dlag); add!("err_mean7_lag", m7); add!("err_mae7_lag", mae7)
        elseif haskey(GROUP_VARS, g)
            for v in GROUP_VARS[g]
                add!(v, _var(p, v)[rows, zi])
            end
        else
            error("unknown feature group \"$g\"; choose from $(join(FEATURE_GROUPS, ", "))")
        end
    end
    return reduce(hcat, cols), names
end

function _var(p::Panel, v::AbstractString)
    haskey(p.vars, v) || error("variable \"$v\" is not loaded; fetch it first (scripts/fetch.jl) or remove its feature group")
    return p.vars[v]
end
