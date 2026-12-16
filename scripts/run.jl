# Run one or more configs from a terminal:
#   julia --project -t auto scripts/run.jl configs/ranges_next_month.toml [more.toml ...]
# or from the Julia REPL / VS Code:
#   using NPFErrorForecast
#   run_config("configs/ranges_next_month.toml")
using NPFErrorForecast

const USAGE = """
Give a config file to run, e.g.
  terminal:  julia --project -t auto scripts/run.jl configs/ranges_next_month.toml
  REPL:      using NPFErrorForecast; run_config("configs/ranges_next_month.toml")"""

if isempty(ARGS)
    println(USAGE)
    isinteractive() || exit(1)   # never close an interactive Julia session
else
    for path in ARGS
        @info "running $path"
        run_config(path)
    end
end
