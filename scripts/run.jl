# Run one or more configs:
#   julia --project -t auto scripts/run.jl configs/ranges_next_month.toml [more.toml ...]
using NPFErrorForecast

isempty(ARGS) && (println("usage: julia --project -t auto scripts/run.jl CONFIG.toml [...]"); exit(1))
for path in ARGS
    @info "running $path"
    run_config(abspath(path); panel=nothing)
end
