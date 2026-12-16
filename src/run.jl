# The two tasks a config can run: "ranges" (error ranges for a target period) and
# "backtest" (score models on past periods, each fitted only on data before it).

_qcols(qs) = ["q" * lpad(string(round(Int, 100q)), 2, "0") for q in qs]

"Issue time (UTC) from the config: \"latest\" = right after the last known error, or a local date."
function issue_time(x, p::Panel)
    (x === nothing || x == "latest") && return last_complete_hour(p) + Hour(1)
    return local_to_utc(DateTime(_date(x)))
end

"""
    run_ranges(cfg; root=pwd()) -> Dict of DataFrames

Error ranges for one target period, per zone and model: hourly quantiles, the average
profile by hour of day, and (for the climatology) the distribution of period statistics.
Writes CSV files and report.html to `output.dir`.
"""
function run_ranges(cfg::AbstractDict; root::AbstractString=pwd(), panel::Union{Panel,Nothing}=nothing)
    p = panel === nothing ? load_data(cfg; root) : panel
    tg, out = get(cfg, "target", Dict()), get(cfg, "output", Dict())
    qs = Float64.(get(out, "quantiles", DEFAULT_QS))
    issue = issue_time(get(tg, "issue", "latest"), p)
    kind = get(tg, "period", "month")
    st = get(tg, "start", "next")
    start = st == "next" ? next_period_start(kind, Date(to_local(issue))) : _date(st)
    days = period_days(kind, start; stop=get(tg, "stop", nothing))
    times = local_days_to_utc_hours(days)
    B, block = get(out, "bootstrap", 2000), Float64(get(out, "block_days", 7.0))
    rng = MersenneTwister(get(out, "seed", 1))
    zones, models = _zones(cfg, "target"), _models(cfg)
    hourly, profile, pstats = DataFrame[], DataFrame[], DataFrame[]
    for (name, m) in models, z in zones
        f = fit_model(m, p, z, issue; qs)
        Q = predict_quantiles(f, p, times, qs)
        zi = zindex(p, z)
        y = [(r = saferow(p, t); r == 0 ? NaN : p.actual[r, zi] - p.forecast[r, zi]) for t in times]
        tl = to_local.(times)
        h = DataFrame(model=name, zone=z, time_utc=times, time_local=tl)
        for (c, j) in zip(_qcols(qs), eachindex(qs)); h[!, c] = Q[:, j]; end
        h.actual_error = y
        push!(hourly, h)
        for (dt, sel) in (("all", trues(length(times))), ("weekday", dayofweek.(tl) .<= 5), ("weekend", dayofweek.(tl) .> 5))
            any(sel) || continue
            pr = DataFrame(model=name, zone=z, daytype=dt, hour=0:23)
            for (c, j) in zip(_qcols(qs), eachindex(qs))   # averaged across days ("Vincentised")
                pr[!, c] = [(s = sel .& (hour.(tl) .== hh); any(s) ? mean(Q[s, j]) : NaN) for hh in 0:23]
            end
            push!(profile, pr)
        end
        if supports_bootstrap(f)
            S = bootstrap_period(f, days; B, block_days=block, rng)
            known = filter(!isnan, y)
            real = length(known) >= 0.9length(y) ? period_stats(known) : fill(NaN, length(PERIOD_STATS))
            push!(pstats, DataFrame(model=name, zone=z, stat=PERIOD_STATS,
                                    p05=[quantile(S[:, k], 0.05) for k in axes(S, 2)], p25=[quantile(S[:, k], 0.25) for k in axes(S, 2)],
                                    p50=[quantile(S[:, k], 0.50) for k in axes(S, 2)], p75=[quantile(S[:, k], 0.75) for k in axes(S, 2)],
                                    p95=[quantile(S[:, k], 0.95) for k in axes(S, 2)], realised=real))
        end
        @info "ranges" model = name zone = z period = "$(first(days)) – $(last(days))"
    end
    res = Dict("hourly" => vcat(hourly...), "profile" => vcat(profile...),
               "period_stats" => isempty(pstats) ? DataFrame() : vcat(pstats...))
    dir = _outdir(out, root, "results/ranges")
    for (k, df) in res
        nrow(df) > 0 && CSV.write(joinpath(dir, "$k.csv"), df)
    end
    meta = Dict("task" => "ranges", "period" => "$kind $(first(days)) – $(last(days))", "issue_utc" => string(issue),
                "data_until_utc" => string(last_complete_hour(p)), "quantiles" => qs, "bootstrap" => B, "block_days" => block)
    write(joinpath(dir, "report.html"), report_ranges(res, meta, qs))
    @info "written to $dir"
    return res
end

function _outdir(out, root, default)
    d = get(out, "dir", default)
    return mkpath(isabspath(d) ? d : joinpath(root, d))
end

"""
    run_backtest(cfg; root=pwd()) -> Dict of DataFrames

Rolling-origin backtest: for every period between `backtest.from` and `backtest.to`, every
zone and model, fit on data before the issue time (period start minus `lead_days`),
forecast the period and score it against what happened.
"""
function run_backtest(cfg::AbstractDict; root::AbstractString=pwd(), panel::Union{Panel,Nothing}=nothing)
    p = panel === nothing ? load_data(cfg; root) : panel
    bt, out = get(cfg, "backtest", Dict()), get(cfg, "output", Dict())
    qs = Float64.(get(out, "quantiles", DEFAULT_QS))
    kind = get(bt, "period", "month")
    lead = Int(get(bt, "lead_days", 0))
    refit = Int(get(bt, "refit_every", 1))
    B, block = get(out, "bootstrap", 500), Float64(get(out, "block_days", 7.0))
    data_end = Date(to_local(last_complete_hour(p)))
    starts = filter(s -> last(period_days(kind, s)) < data_end, period_starts(kind, _date(bt["from"]), _date(get(bt, "to", data_end))))
    isempty(starts) && error("no complete $kind between $(bt["from"]) and $(get(bt, "to", data_end))")
    zones, models = _zones(cfg, "backtest"), _models(cfg)
    rows = Vector{Dict{String,Any}}()
    lk = ReentrantLock()
    jobs = [(name, m, z) for (name, m) in models for z in zones]
    Threads.@threads for (name, m, z) in jobs
        rng = MersenneTwister(hash((name, z, get(out, "seed", 1))))
        zi = zindex(p, z)
        f = nothing
        for (k, s) in enumerate(starts)
            days = period_days(kind, s)
            issue = local_to_utc(DateTime(s - Day(lead)))
            if f === nothing || m isa Climatology || (k - 1) % refit == 0
                f = fit_model(m, p, z, issue; qs)
            end
            times = filter(t -> saferow(p, t) > 0, local_days_to_utc_hours(days))
            y = [p.actual[saferow(p, t), zi] - p.forecast[saferow(p, t), zi] for t in times]
            Q = predict_quantiles(f, p, times, qs)
            sc = hourly_scores(y, Q, qs)
            row = Dict{String,Any}("model" => name, "zone" => z, "period_start" => s, (k => v for (k, v) in sc)...)
            known = filter(!isnan, y)
            if supports_bootstrap(f) && length(known) >= 0.9length(y)
                S = bootstrap_period(f, days; B, block_days=block, rng)
                real = period_stats(known)
                for (j, st) in enumerate(PERIOD_STATS)
                    lo, hi = quantile(S[:, j], 0.05), quantile(S[:, j], 0.95)
                    row["real_$st"], row["pit_$st"] = real[j], pit(real[j], S[:, j])
                    row["lo90_$st"], row["hi90_$st"], row["in90_$st"] = lo, hi, Float64(lo <= real[j] <= hi)
                end
            end
            lock(lk) do
                push!(rows, row)
            end
        end
        @info "backtest" model = name zone = z periods = length(starts)
    end
    per = _rows_to_df(rows)
    sort!(per, [:model, :zone, :period_start])
    summ = backtest_summary(per, String(get(bt, "reference", first(models)[1])))
    res = Dict("periods" => per, "summary" => summ)
    dir = _outdir(out, root, "results/backtest")
    CSV.write(joinpath(dir, "backtest_periods.csv"), per)
    CSV.write(joinpath(dir, "backtest_summary.csv"), summ)
    meta = Dict("task" => "backtest", "period" => kind, "from" => string(first(starts)), "to" => string(last(starts)),
                "lead_days" => lead, "quantiles" => qs, "reference" => get(bt, "reference", first(models)[1]),
                "data_until_utc" => string(last_complete_hour(p)), "models" => [Dict("name" => n, "spec" => _spec(d)) for ((n, _), d) in zip(models, get(cfg, "models", [get(cfg, "model", Dict())]))])
    write(joinpath(dir, "report.html"), report_backtest(res, meta))
    @info "written to $dir"
    return res
end

_spec(d) = join(("$k = $(v isa AbstractString ? "\"$v\"" : v)" for (k, v) in sort(collect(d); by=first) if k != "name"), ", ")

function _rows_to_df(rows)
    present = Set(vcat(collect.(keys.(rows))...))
    first_cols = ["model", "zone", "period_start", "n", "pinball", "cov50", "cov90", "cov98", "is90"]
    stat_cols = ["$(k)_$st" for st in PERIOD_STATS for k in ("real", "lo90", "hi90", "in90", "pit")]
    cols = [c for c in vcat(first_cols, stat_cols) if c in present]
    append!(cols, sort([c for c in present if c ∉ cols]))
    return DataFrame([c => [get(r, c, missing) for r in rows] for c in cols])
end

"""
    backtest_summary(periods, reference) -> DataFrame

Per model and zone (and zone "ALL"): hour-weighted pinball loss, skill against the
`reference` model (1 - pinball / reference pinball; > 0 is better), interval coverage,
and for period statistics the share of periods inside the 90% range.
"""
function backtest_summary(per::DataFrame, reference::AbstractString)
    out = DataFrame()
    wmean(v, w) = (ok = .!ismissing.(v) .& .!ismissing.(w); s = sum(w[ok]); s > 0 ? sum(v[ok] .* w[ok]) / s : missing)
    for g in groupby(per, [:model, :zone])
        push!(out, _summ_row(g, first(g.model), first(g.zone), wmean); cols=:union)
    end
    for g in groupby(per, :model)
        push!(out, _summ_row(g, first(g.model), "ALL", wmean); cols=:union)
    end
    ref = Dict((r.zone => r.pinball) for r in eachrow(out) if r.model == reference)
    out.skill = [haskey(ref, r.zone) && !ismissing(r.pinball) ? 1 - r.pinball / ref[r.zone] : missing for r in eachrow(out)]
    return select(out, :model, :zone, :skill, :)
end

function _summ_row(g, model, zone, wmean)
    d = Dict{Symbol,Any}(:model => model, :zone => zone, :periods => nrow(g), :hours => sum(skipmissing(g.n)))
    for c in ("pinball", "cov50", "cov90", "cov98", "is90")
        c in names(g) && (d[Symbol(c)] = wmean(g[!, c], g.n))
    end
    for st in ("bias", "mae", "p01", "p99")
        c = "in90_$st"
        if c in names(g)
            v = collect(skipmissing(g[!, c])); d[Symbol("period_" * st * "_in90")] = isempty(v) ? missing : mean(v)
        end
    end
    return d
end
