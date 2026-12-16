# Weather from Open-Meteo (free, no key): 100 m wind speed, global horizontal irradiance and
# 2 m temperature, averaged over a few points per zone (config/weather_points.toml).
#
# History comes from the Historical Forecast API, which stores past weather-model
# forecasts (not reanalysis), so the inputs resemble what was known at the time. They are
# short-range forecasts stitched together, i.e. slightly better than what was available
# at D-2. Recent and future days come from the regular forecast API (up to 16 days).

const OPENMETEO_HIST = "https://historical-forecast-api.open-meteo.com/v1/forecast"
const OPENMETEO_FC = "https://api.open-meteo.com/v1/forecast"
const OPENMETEO_VARS = Dict("wx_wind100" => "wind_speed_100m", "wx_ghi" => "shortwave_radiation", "wx_temp" => "temperature_2m")

default_weather_points() = load_weather_points(joinpath(pkgdir(@__MODULE__), "config", "weather_points.toml"))

function load_weather_points(path::AbstractString)
    t = TOML.parsefile(path)
    return Dict(z => [(Float64(p[1]), Float64(p[2])) for p in pts] for (z, pts) in t)
end

function openmeteo_url(base, pts, d0::Date, d1::Date)
    lat = join((@sprintf("%.2f", p[1]) for p in pts), ","); lon = join((@sprintf("%.2f", p[2]) for p in pts), ",")
    return "$base?latitude=$lat&longitude=$lon&start_date=$d0&end_date=$d1&hourly=$(join(values(OPENMETEO_VARS) |> collect |> sort, ","))&timezone=GMT&wind_speed_unit=ms"
end

"""
    parse_openmeteo(json) -> (hours, Dict(variable => zone average))

Parse an Open-Meteo response for one or several locations (a list of location objects)
and average each variable over the locations, hour by hour (ignoring missing values).
"""
function parse_openmeteo(body::AbstractString)
    j = JSON.parse(body)
    locs = j isa AbstractVector ? j : [j]
    times = [DateTime(s) for s in locs[1]["hourly"]["time"]]
    out = Dict{String,Vector{Float64}}()
    for (var, api) in OPENMETEO_VARS
        acc, cnt = zeros(length(times)), zeros(Int, length(times))
        for l in locs
            v = l["hourly"][api]
            for k in eachindex(times)
                x = v[k]
                x === nothing && continue
                acc[k] += Float64(x); cnt[k] += 1
            end
        end
        out[var] = [c == 0 ? NaN : a / c for (a, c) in zip(acc, cnt)]
    end
    return times, out
end

"""
    fetch_weather(cache_dir; points=default_weather_points(), zones=ZONES, from=Date(2022,6,1), to=today()+Day(7), refresh_months=2)

Download zone-average weather month by month into `cache_dir/<zone>/YYYY-MM.csv`. Months
that end more than 5 days ago come from the Historical Forecast API; the rest from the
forecast API.
"""
function fetch_weather(cache_dir::AbstractString; points=default_weather_points(), zones=ZONES,
                       from::Date=Date(2022, 6, 1), to::Date=today() + Day(7), refresh_months::Integer=2, verbose::Bool=true)
    months = collect(firstdayofmonth(from):Month(1):firstdayofmonth(to))
    failed = String[]
    for z in zones
        dir = mkpath(joinpath(cache_dir, z))
        for (k, m) in enumerate(months)
            path = joinpath(dir, Dates.format(m, "yyyy-mm") * ".csv")
            isfile(path) && k <= length(months) - refresh_months && continue
            d0, d1 = m, min(lastdayofmonth(m), to)
            parts = DataFrame[]
            hist_end = min(d1, today() - Day(5))
            try
                d0 <= hist_end && push!(parts, _weather_part(OPENMETEO_HIST, points[z], d0, hist_end))
                d1 > hist_end && push!(parts, _weather_part(OPENMETEO_FC, points[z], max(d0, hist_end + Day(1)), min(d1, today() + Day(15))))
                df = vcat(parts...)
                CSV.write(path, df)
                verbose && println("  weather $z $(Dates.format(m, "yyyy-mm")): $(nrow(df)) h")
            catch err
                err isa InterruptException && rethrow()
                push!(failed, "$z $(Dates.format(m, "yyyy-mm"))")
                @warn "skipped weather $z $(Dates.format(m, "yyyy-mm")) (run the fetch again later to retry)" reason = sprint(showerror, err)
            end
        end
    end
    isempty(failed) || @warn "$(length(failed)) weather month(s) could not be downloaded; run the fetch again to retry only those" failed
    return cache_dir
end

function _weather_part(base, pts, d0, d1)
    url = openmeteo_url(base, pts, d0, d1)
    for k in 1:4
        io = IOBuffer()
        r = Downloads.request(url; output=io, throw=false, downloader=patient_downloader(), timeout=600)
        body = String(take!(io))
        if r isa Downloads.Response && r.status == 200
            t, v = parse_openmeteo(body)
            return DataFrame(:time_utc => t, (Symbol(name) => v[name] for name in sort(collect(keys(v))))...)
        end
        k == 4 && error("Open-Meteo request failed ($(r isa Downloads.Response ? r.status : r)): $(first(body, 300))")
        sleep(15k)
    end
end

"Attach the cached weather variables in `cache_dir` to the panel."
function load_weather!(p::Panel, cache_dir::AbstractString)
    isdir(cache_dir) || return p
    for z in readdir(cache_dir)
        files = filter(f -> endswith(f, ".csv"), readdir(joinpath(cache_dir, z); join=true))
        isempty(files) && continue
        df = vcat((CSV.read(f, DataFrame) for f in files)...; cols=:union)
        nrow(df) == 0 && continue
        t = DateTime.(df.time_utc)
        for var in keys(OPENMETEO_VARS)
            hasproperty(df, var) && attach!(p, var, t, reshape(_num.(df[!, var]), :, 1), [z])
        end
    end
    return p
end
