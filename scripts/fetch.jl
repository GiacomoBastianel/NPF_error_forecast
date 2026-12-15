# Download or update the input data into data/:
#   julia --project scripts/fetch.jl                 # JAO only (from the NPF_diff_Core repository)
#   julia --project scripts/fetch.jl --entsoe        # + ENTSO-E (needs ENTSOE_TOKEN)
#   julia --project scripts/fetch.jl --weather       # + Open-Meteo weather
#   julia --project scripts/fetch.jl --all --from 2023-01-01
using NPFErrorForecast, Dates

has(flag) = flag in ARGS || "--all" in ARGS
argval(flag, default) = (i = findfirst(==(flag), ARGS); i === nothing ? default : ARGS[i+1])
root = dirname(@__DIR__)
from = Date(argval("--from", "2022-06-01"))

println("JAO net positions and D2CF")
fetch_jao_raw(joinpath(root, "data", "jao"); from)
if has("--entsoe")
    println("ENTSO-E day-ahead load, wind and solar forecasts")
    fetch_entsoe(joinpath(root, "data", "entsoe"); from)
end
if has("--weather")
    println("Open-Meteo weather")
    fetch_weather(joinpath(root, "data", "weather"); from)
end
println("done")
