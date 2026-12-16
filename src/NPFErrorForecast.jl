module NPFErrorForecast

using Dates, Statistics, Random, LinearAlgebra, Printf, TOML, Downloads
using CSV, DataFrames, CodecZlib, JSON, EzXML
import EvoTrees

include("timeutils.jl")
include("calendar.jl")
include("data/panel.jl")
include("data/jao.jl")
include("data/entsoe.jl")
include("data/openmeteo.jl")
include("stats.jl")
include("features.jl")
include("models/climatology.jl")
include("models/conditional.jl")
include("config.jl")
include("run.jl")
include("report.jl")

"""
    run_config(path) -> results

Run the task in a TOML config file (`task = "ranges"` or `"backtest"`); relative paths in
the config are resolved from the project root.
"""
function run_config(path::AbstractString; root::AbstractString=pkgdir(@__MODULE__), panel=nothing)
    # a relative path is looked up from the current folder, then from the project folder
    if !isfile(path) && !isabspath(path) && isfile(joinpath(root, path))
        path = joinpath(root, path)
    end
    isfile(path) || error("config file not found: $path (current folder: $(pwd()))")
    cfg = TOML.parsefile(path)
    task = get(cfg, "task", "ranges")
    task == "ranges" && return run_ranges(cfg; root, panel)
    task == "backtest" && return run_backtest(cfg; root, panel)
    error("unknown task \"$task\" (ranges or backtest)")
end

export ZONES, Panel, read_jao, fetch_jao_raw, fetch_entsoe, load_entsoe!, fetch_weather, load_weather!, load_data,
       Climatology, QuantileLinear, QuantileGBM, fit_model, predict_quantiles, bootstrap_period, hourly_scores,
       run_ranges, run_backtest, run_config, period_days

end
