# JAO data: actual day-ahead net positions (netPos) and the D-2 congestion forecast (D2CF).
#
# The raw monthly files are the ones the NPF_diff_Core dashboard repository downloads from
# JAO every day (data/raw/{netpos,d2cf}/YYYY-MM.csv.gz), so this project does not need to
# call JAO itself: `fetch_jao_raw` copies them from GitHub.

const JAO_NAME = Dict(z => (z == "DE_LU" ? "DE" : z) for z in ZONES)
const JAO_REPO = "GiacomoBastianel/NPF_diff_Core"

"""
    fetch_jao_raw(dir; repo, branch="main", from=Date(2022,6,1), refresh_months=3)

Download the raw monthly JAO files kept by the dashboard repository into `dir/netpos` and
`dir/d2cf`. Months already present are skipped, except the last `refresh_months`, which
are downloaded again to pick up late data.
"""
function fetch_jao_raw(dir::AbstractString; repo::AbstractString=JAO_REPO, branch::AbstractString="main",
                       from::Date=Date(2022, 6, 1), refresh_months::Integer=3, verbose::Bool=true)
    months = collect(firstdayofmonth(from):Month(1):firstdayofmonth(today()))
    for ds in ("netpos", "d2cf")
        mkpath(joinpath(dir, ds))
        for (k, m) in enumerate(months)
            name = Dates.format(m, "yyyy-mm") * ".csv.gz"
            path = joinpath(dir, ds, name)
            isfile(path) && k <= length(months) - refresh_months && continue
            url = "https://raw.githubusercontent.com/$repo/$branch/data/raw/$ds/$name"
            io = IOBuffer()
            resp = Downloads.request(url; output=io, throw=false)
            if resp isa Downloads.Response && resp.status == 200
                write(path, take!(io)); verbose && println("  jao $ds $name")
            elseif resp isa Downloads.Response && resp.status == 404
                verbose && println("  jao $ds $name: not published (yet)")
            else
                error("downloading $url failed: $(resp isa Downloads.Response ? resp.status : resp)")
            end
        end
    end
    return dir
end

function _read_month_files(dir::AbstractString)
    files = sort(filter(f -> endswith(f, ".csv.gz"), readdir(dir; join=true)))
    isempty(files) && error("no raw JAO files in $dir; run scripts/fetch.jl first")
    dfs = [CSV.read(transcode(GzipDecompressor, read(f)), DataFrame; types=Dict(:dateTimeUtc => String)) for f in files]
    df = vcat(dfs...; cols=:union)
    df.t = parse_utc.(df.dateTimeUtc)
    df = df[.!nonunique(df[:, [:t]]; keep=:last), :]   # newer files win on the same MTU
    sort!(df, :t)
    return df
end

_num(v) = v === missing ? NaN : v isa Real ? Float64(v) : (x = tryparse(Float64, string(v)); x === nothing ? NaN : x)
_col(df, name) = hasproperty(df, name) ? _num.(df[!, name]) : fill(NaN, nrow(df))

"""
    actual_core_netpos(df) -> Dict(zone => values)

Core-only actual net position per zone, as on the dashboard: `hub_<zone>` plus the external
HVDC virtual hubs that belong to it (`hub_DE_DK1_VH`, `hub_NL_NO2_NorNed`, ...). The
ALEGrO hubs (ALBE/ALDE) are already inside hub_BE / hub_DE and are not added.
"""
function actual_core_netpos(df::DataFrame)
    out = Dict{String,Vector{Float64}}()
    for z in ZONES
        jz = JAO_NAME[z]
        v = _col(df, "hub_$jz")
        for c in names(df)
            m = match(r"^hub_([A-Z]{2})_(.+)$", c)
            if m !== nothing && m.captures[1] == jz
                x = _col(df, c); v = v .+ ifelse.(isnan.(x), 0.0, x)
            end
        end
        out[z] = v
    end
    return out
end

"""
    read_jao(dir) -> Panel

Hourly panel from the raw JAO files in `dir/netpos` and `dir/d2cf`: actual Core net
position (15-minute values averaged per hour), D2CF forecast net position, and the D2CF
vertical load (`"d2cf_load"`) and generation (`"d2cf_gen"`) forecasts.
"""
function read_jao(dir::AbstractString)
    np, cf = _read_month_files(joinpath(dir, "netpos")), _read_month_files(joinpath(dir, "d2cf"))
    act = actual_core_netpos(np)
    t0 = min(floor(np.t[1], Hour), floor(cf.t[1], Hour))
    t1 = max(floor(np.t[end], Hour), floor(cf.t[end], Hour))
    time = collect(t0:Hour(1):t1)
    nz, n = length(ZONES), length(time)
    A, F, L, G = (fill(NaN, n, nz) for _ in 1:4)
    row(t) = Int(Dates.value(t - t0) ÷ 3_600_000) + 1
    fillcol!(M, j, ts, vs) = ((hs, ms) = hourly_mean(ts, vs); for (h, m) in zip(hs, ms); M[row(h), j] = m; end)
    for (j, z) in enumerate(ZONES)
        jz = JAO_NAME[z]
        fillcol!(A, j, np.t, act[z])
        fillcol!(F, j, cf.t, _col(cf, "coreNetPosition_$jz"))
        fillcol!(L, j, cf.t, _col(cf, "verticalLoad_$jz"))
        fillcol!(G, j, cf.t, _col(cf, "generation_$jz"))
    end
    return Panel(time, copy(ZONES), A, F, Dict("d2cf_load" => L, "d2cf_gen" => G))
end
