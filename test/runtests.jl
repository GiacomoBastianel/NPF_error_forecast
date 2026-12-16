using NPFErrorForecast, Test, Dates, Statistics, Random, DataFrames, CSV, CodecZlib, LinearAlgebra
const N = NPFErrorForecast

"Synthetic panel: errors with daily persistence, a winter-heavier spread and a forecast-dependent part."
function synthetic_panel(; from=DateTime(2022, 6, 1), to=DateTime(2025, 1, 1), seed=1)
    rng = MersenneTwister(seed)
    time = collect(from:Hour(1):(to - Hour(1)))
    n, nz = length(time), length(N.ZONES)
    F = 1000 .* randn(rng, n, nz)
    E = zeros(n, nz)
    for j in 1:nz
        day = 0.0
        for i in 1:n
            hour(time[i]) == 0 && (day = 0.6day + 200randn(rng))           # day-level persistence
            sd = 300 * (1.4 + 0.5cos(2π * dayofyear(time[i]) / 365))       # more spread in winter
            E[i, j] = (i > 1 ? 0.7E[i-1, j] : 0.0) + day * 0.3 + sd * randn(rng) * sqrt(1 - 0.49) + 0.1F[i, j]
        end
    end
    vars = Dict("d2cf_load" => 5000 .+ 500 .* randn(rng, n, nz), "d2cf_gen" => 5000 .+ 500 .* randn(rng, n, nz))
    return N.Panel(time, copy(N.ZONES), F .+ E, F, vars)
end

@testset "NPFErrorForecast" begin

@testset "time" begin
    @test N.utc_offset(DateTime(2025, 3, 30, 0, 59)) == 1
    @test N.utc_offset(DateTime(2025, 3, 30, 1, 0)) == 2
    @test N.utc_offset(DateTime(2025, 10, 26, 0, 59)) == 2
    @test N.utc_offset(DateTime(2025, 10, 26, 1, 0)) == 1
    @test length(N.local_days_to_utc_hours([Date(2025, 3, 30)])) == 23
    @test length(N.local_days_to_utc_hours([Date(2025, 10, 26)])) == 25
    @test N.local_days_to_utc_hours([Date(2025, 1, 1)])[1] == DateTime(2024, 12, 31, 23)
    @test N.seasonday(Date(2023, 3, 1)) == N.seasonday(Date(2024, 3, 1)) == 61
    @test N.seasondist(2, 365) == 3
end

@testset "calendar" begin
    @test N.easter(2024) == Date(2024, 3, 31) && N.easter(2025) == Date(2025, 4, 20) && N.easter(2026) == Date(2026, 4, 5)
    @test N.orthodox_easter(2024) == Date(2024, 5, 5) && N.orthodox_easter(2025) == Date(2025, 4, 20) && N.orthodox_easter(2026) == Date(2026, 4, 12)
    @test N.isholiday("DE_LU", Date(2026, 4, 3))        # Good Friday
    @test N.isholiday("FR", Date(2026, 7, 14))
    @test N.isholiday("NL", Date(2025, 4, 26))          # King's Day moved from Sunday 27 April
    @test N.isholiday("RO", Date(2026, 4, 13))          # Orthodox Easter Monday
    @test !N.isholiday("RO", Date(2026, 4, 6))          # Western Easter Monday is not a holiday in Romania
    @test N.isholiday("PL", Date(2025, 12, 24)) && !N.isholiday("PL", Date(2024, 12, 24))
end

@testset "stats" begin
    @test N.wquantile([1.0, 2, 3, 4], ones(4), [0.125, 0.5, 0.875]) ≈ [1.0, 2.5, 4.0]
    @test N.wquantile([1.0, 2.0], [3.0, 1.0], [0.5])[1] < 1.5     # heavier weight pulls the median
    @test N.pinball(1.0, 0.0, 0.9) ≈ 0.9 && N.pinball(-1.0, 0.0, 0.9) ≈ 0.1
    y = randn(MersenneTwister(2), 20000)
    qs = [0.05, 0.5, 0.95]
    Q = repeat([quantile(y, 0.05) 0.0 quantile(y, 0.95)], length(y))
    s = N.hourly_scores(y, Q, qs)
    @test s["cov90"] ≈ 0.9 atol = 0.01
    @test N.pit(2.0, [1.0, 2.0, 3.0, 4.0]) ≈ 0.375
end

@testset "quantile regression (ADMM)" begin
    rng = MersenneTwister(1)
    n = 20000; x = rand(rng, n); y = 1 .+ 2x .+ (0.5 .+ x) .* randn(rng, n)
    X = hcat(ones(n), x)
    for τ in (0.1, 0.5, 0.9)
        z = quantile(randn(MersenneTwister(3), 10^6), τ)
        β = N.qr_admm(X, y, τ; λ=0.0, tol=1e-5)
        @test β ≈ [1 + 0.5z, 2 + z] atol = 0.06
    end
end

@testset "JAO files" begin
    dir = mktempdir()
    mkpath(joinpath(dir, "netpos")); mkpath(joinpath(dir, "d2cf"))
    t = [DateTime(2025, 1, 1) + Minute(15k) for k in 0:7]
    np = DataFrame(dateTimeUtc=[Dates.format(x, "yyyy-mm-ddTHH:MM:SS") * "Z" for x in t])
    for z in N.ZONES
        np[!, "hub_" * N.JAO_NAME[z]] = fill(100.0, 8)
    end
    np.hub_DE = Float64.(1:8)                   # hourly means 2.5 and 6.5
    np.hub_DE_DK1_VH = fill(10.0, 8)            # external HVDC hub: added to DE
    np.hub_ALDE = fill(1000.0, 8)               # ALEGrO: already in hub_DE, not added
    cf = DataFrame(dateTimeUtc=["2025-01-01T00:00:00Z", "2025-01-01T01:00:00Z"])
    for z in N.ZONES
        jz = N.JAO_NAME[z]
        cf[!, "coreNetPosition_$jz"] = [1.0, 2.0]; cf[!, "verticalLoad_$jz"] = [10.0, 20.0]; cf[!, "generation_$jz"] = [30.0, 40.0]
    end
    for (ds, df) in (("netpos", np), ("d2cf", cf))
        io = IOBuffer(); CSV.write(io, df)
        write(joinpath(dir, ds, "2025-01.csv.gz"), transcode(GzipCompressor, take!(io)))
    end
    p = N.read_jao(dir)
    de = N.zindex(p, "DE_LU")
    @test p.time == [DateTime(2025, 1, 1), DateTime(2025, 1, 1, 1)]
    @test p.actual[:, de] ≈ [12.5, 16.5]
    @test p.forecast[:, de] ≈ [1.0, 2.0]
    @test p.vars["d2cf_load"][:, de] ≈ [10.0, 20.0]
    @test p.actual[:, N.zindex(p, "FR")] ≈ [100.0, 100.0]
end

@testset "ENTSO-E parsing" begin
    xml = """<?xml version="1.0" encoding="UTF-8"?>
<GL_MarketDocument xmlns="urn:iec62325.351:tc57wg16:451-6:generationloaddocument:3:0">
 <TimeSeries><curveType>A01</curveType><MktPSRType><psrType>B19</psrType></MktPSRType>
  <Period><timeInterval><start>2025-01-01T00:00Z</start><end>2025-01-01T02:00Z</end></timeInterval><resolution>PT15M</resolution>
   <Point><position>1</position><quantity>10</quantity></Point><Point><position>2</position><quantity>20</quantity></Point>
   <Point><position>3</position><quantity>30</quantity></Point><Point><position>4</position><quantity>40</quantity></Point>
   <Point><position>5</position><quantity>100</quantity></Point><Point><position>6</position><quantity>100</quantity></Point>
   <Point><position>7</position><quantity>100</quantity></Point><Point><position>8</position><quantity>100</quantity></Point>
  </Period></TimeSeries>
 <TimeSeries><curveType>A03</curveType><MktPSRType><psrType>B18</psrType></MktPSRType>
  <Period><timeInterval><start>2025-01-01T00:00Z</start><end>2025-01-01T04:00Z</end></timeInterval><resolution>PT60M</resolution>
   <Point><position>1</position><quantity>5</quantity></Point><Point><position>3</position><quantity>7</quantity></Point>
  </Period></TimeSeries>
 <TimeSeries><MktPSRType><psrType>B16</psrType></MktPSRType>
  <Period><timeInterval><start>2025-01-01T00:00Z</start><end>2025-01-01T01:00Z</end></timeInterval><resolution>PT60M</resolution>
   <Point><position>1</position><quantity>999</quantity></Point></Period></TimeSeries>
</GL_MarketDocument>"""
    h, v = N.parse_entsoe(xml; psr=["B18", "B19"])
    @test h == [DateTime(2025, 1, 1) + Hour(k) for k in 0:3]
    @test v ≈ [25 + 5, 100 + 5, 7, 7]               # A03: position 1 holds for hours 1-2, position 3 for 3-4
    h2, v2 = N.parse_entsoe(xml; psr=["B16"])
    @test v2 == [999.0]
    ack = """<Acknowledgement_MarketDocument xmlns="urn:x"><Reason><code>999</code><text>No matching data found</text></Reason></Acknowledgement_MarketDocument>"""
    @test isempty(N.parse_entsoe(ack)[1])
    @test occursin("documentType=A65", N.entsoe_url("T", "entsoe_load", "DE_LU", DateTime(2025, 1, 1), DateTime(2025, 2, 1)))
    html = "<!DOCTYPE html><html><head><style>*{box-sizing:border-box}</style></head><body><h1>Bad Request</h1><p>Invalid parameter&nbsp;value</p></body></html>"
    @test N._readable(html) == "Bad Request Invalid parameter value"
    tok = "0a1b2c3d-4e5f-6789-abcd-ef0123456789"
    @test N.clean_token(" \"" * tok * "\"\r\n") == tok
    @test N.clean_token("\ufeff" * tok * " ") == tok
    @test (@test_logs (:warn,) N.clean_token(tok * "x")) == tok * "x"
    @test N._redact("https://x/api?securityToken=abc-123&documentType=A65") == "https://x/api?securityToken=***&documentType=A65"
    @test !occursin("abc-123", N._redact("RequestError(\"https://x/api?securityToken=abc-123&a=1\", 28, \"slow\")"))
end

@testset "Open-Meteo parsing" begin
    one = """{"hourly":{"time":["2025-01-01T00:00","2025-01-01T01:00"],"wind_speed_100m":[5.0,7.0],"shortwave_radiation":[0,10],"temperature_2m":[1.0,null]}}"""
    t, v = N.parse_openmeteo(one)
    @test t == [DateTime(2025, 1, 1), DateTime(2025, 1, 1, 1)]
    @test v["wx_wind100"] == [5.0, 7.0] && isnan(v["wx_temp"][2])
    two = "[" * one * "," * replace(one, "[5.0,7.0]" => "[7.0,9.0]") * "]"
    @test N.parse_openmeteo(two)[2]["wx_wind100"] == [6.0, 8.0]
    @test length(N.default_weather_points()) == 12
end

p = synthetic_panel()
qs = N.DEFAULT_QS

@testset "features (no look-ahead)" begin
    zi = N.zindex(p, "DE_LU")
    d = findfirst(==(Date(2024, 6, 10)), p.days)
    rows = collect(p.dayrows[d])
    X1, names = N.features(p, "DE_LU", rows; groups=["calendar", "d2cf", "lags"], known_lag_days=2)
    @test size(X1, 2) == length(names) && !any(isnan, X1)
    p2 = deepcopy(p)
    for dd in (d, d - 1), r in p2.dayrows[dd]      # change the target day and the day before
        p2.actual[r, zi] += 5000
    end
    X2, _ = N.features(p2, "DE_LU", rows; groups=["lags"], known_lag_days=2)
    X1l, _ = N.features(p, "DE_LU", rows; groups=["lags"], known_lag_days=2)
    @test X1l == X2                                 # lag features only use day D-2 and before
    @test_throws ErrorException N.features(p, "DE_LU", rows; groups=["entsoe"])
end

@testset "climatology calibration (synthetic)" begin
    m = N.Climatology(season=:window, window_days=30)
    cov = Float64[]
    for s in (Date(2024, 1, 1), Date(2024, 4, 1), Date(2024, 7, 1), Date(2024, 10, 1))
        days = N.period_days("month", s)
        times = N.local_days_to_utc_hours(days)
        f = N.fit_model(m, p, "FR", N.local_to_utc(DateTime(s)); qs)
        zi = N.zindex(p, "FR")
        y = [p.actual[N.rowof(p, t), zi] - p.forecast[N.rowof(p, t), zi] for t in times]
        push!(cov, N.hourly_scores(y, N.predict_quantiles(f, p, times, qs), qs)["cov90"])
        S = N.bootstrap_period(f, days; B=200)
        @test size(S) == (200, length(N.PERIOD_STATS))
        @test all(S[:, 2] .> 0)                       # MAE positive
    end
    @test mean(cov) ≈ 0.9 atol = 0.04
    # recent-volatility scaling: errors doubled in the last 60 days -> ratio near 2, fading with lead time
    p3 = deepcopy(p); zi = N.zindex(p3, "FR")
    issue = DateTime(2024, 10, 1)
    for r in eachindex(p3.time)
        issue - Day(60) <= p3.time[r] < issue && (p3.actual[r, zi] = p3.forecast[r, zi] + 2(p3.actual[r, zi] - p3.forecast[r, zi]))
    end
    f3 = N.fit_model(N.Climatology(scale_recent_days=60, scale_decay_days=30), p3, "FR", issue; qs)
    @test 1.6 < f3.ratio <= 2.0
    @test N._scale(f3, issue) ≈ f3.ratio
    @test N._scale(f3, issue + Day(300)) ≈ 1.0 atol = 1e-3
end

@testset "conditional models" begin
    issue = DateTime(2024, 9, 1)
    times = N.local_days_to_utc_hours(N.period_days("month", Date(2024, 9, 1)))
    zi = N.zindex(p, "NL")
    y = [p.actual[N.rowof(p, t), zi] - p.forecast[N.rowof(p, t), zi] for t in times]
    base = N.hourly_scores(y, N.predict_quantiles(N.fit_model(N.Climatology(), p, "NL", issue; qs), p, times, qs), qs)
    for m in (N.QuantileLinear(features=["calendar", "d2cf"]), N.QuantileGBM(features=["calendar", "d2cf"], nrounds=100))
        f = N.fit_model(m, p, "NL", issue; qs)
        Q = N.predict_quantiles(f, p, times, qs)
        @test all(issorted, eachrow(Q))
        s = N.hourly_scores(y, Q, qs)
        @test s["pinball"] < base["pinball"]           # the synthetic error depends on the forecast: they must find it
        @test 0.8 < s["cov90"] < 0.97
    end
    f = N.fit_model(N.QuantileLinear(features=["calendar"]), p, "NL", issue; qs)
    @test_throws ErrorException N.predict_quantiles(f, p, [p.time[end] + Hour(5)], qs)
end

@testset "config and runs" begin
    @test N.build_model(Dict("type" => "climatology", "season" => "month", "halflife_years" => "inf")) isa N.Climatology
    @test_throws ErrorException N.build_model(Dict("type" => "climatology", "seasn" => "month"))
    @test_throws ErrorException N.build_model(Dict("type" => "nope"))
    @test length(N.period_days("year", Date(2024, 5, 5))) == 366
    @test N.period_starts("week", Date(2024, 1, 3), Date(2024, 1, 31)) == [Date(2024, 1, 8), Date(2024, 1, 15), Date(2024, 1, 22), Date(2024, 1, 29)]
    @test N.next_period_start("month", Date(2024, 12, 15)) == Date(2025, 1, 1)
    out = mktempdir()
    cfg = Dict("target" => Dict("zones" => ["DE_LU", "FR"], "period" => "week", "start" => "next", "issue" => "2024-12-01"),
               "models" => [Dict("name" => "clim", "type" => "climatology"), Dict("name" => "qr", "type" => "quantile_linear", "features" => ["calendar"])],
               "output" => Dict("dir" => joinpath(out, "r"), "bootstrap" => 100))
    r = N.run_ranges(cfg; panel=p)
    @test nrow(r["hourly"]) == 2 * 2 * 7 * 24
    @test Set(r["period_stats"].model) == Set(["clim"])
    @test isfile(joinpath(out, "r", "report.html")) && isfile(joinpath(out, "r", "period_stats.csv"))
    @test all(.!isnan.(r["hourly"].actual_error))        # the week is in the past: realised errors filled in
    cfg = Dict("backtest" => Dict("zones" => ["AT"], "period" => "month", "from" => "2024-09-01", "to" => "2024-11-30", "reference" => "clim"),
               "models" => [Dict("name" => "clim", "type" => "climatology"), Dict("name" => "clim_month", "type" => "climatology", "season" => "month")],
               "output" => Dict("dir" => joinpath(out, "b"), "bootstrap" => 100))
    b = N.run_backtest(cfg; panel=p)
    @test nrow(b["periods"]) == 2 * 3
    s = b["summary"]
    @test only(s[(s.model .== "clim") .& (s.zone .== "ALL"), :skill]) == 0
    @test isfile(joinpath(out, "b", "report.html"))
end

end
