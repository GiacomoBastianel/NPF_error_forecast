# NPF error forecast

Error ranges for the Core net position forecast (NPF), in Julia: how far the realised
day-ahead net position of each Core bidding zone is likely to be from its D-2 forecast
(D2CF), for a year, a quarter, a month, a week or any dates, plus a backtesting setup
to test which models give reliable ranges.

**Error = actual − forecast** (MW), exactly as on the
[NPF_diff_Core dashboard](https://giacomobastianel.github.io/NPF_diff_Core/): the actual
Core net position (JAO netPos, including the zone's external HVDC hubs, hourly mean) minus
the D2CF forecast net position. > 0: the zone exported more (or imported less) than forecast.

## Quick start

```bash
# Julia 1.10 or newer (https://julialang.org/install)
git clone https://github.com/GiacomoBastianel/<this repo> && cd <this repo>
julia --project -e 'using Pkg; Pkg.instantiate()'

julia --project scripts/fetch.jl                       # JAO data (copied from the NPF_diff_Core repo)
julia --project -t auto scripts/run.jl configs/ranges_next_month.toml
# -> results/next_month/report.html (+ CSV files)

julia --project -t auto scripts/run.jl configs/backtest_horizon.toml
julia --project -e 'using Pkg; Pkg.test()'             # unit + end-to-end tests
```

Optional inputs for the hour-by-hour models:

```bash
export ENTSOE_TOKEN=...                                # free, see "Data" below
julia --project scripts/fetch.jl --entsoe --weather
```

## Two kinds of model

| | History-based (`climatology`) | Hour-by-hour (`quantile_linear`, `quantile_gbm`) |
|---|---|---|
| Question | What range of errors should I expect in January 2027, next week, next year? | Given what is known when the D2CF is made, what is the range for this hour? |
| Horizon | Any, including months or years ahead | Hours already in the data (backtests, and the next days once D2CF and forecasts are published) |
| Inputs | Past errors only | Calendar, D2CF (net positions, vertical load, generation), recent errors, ENTSO-E day-ahead forecasts, weather |
| Outputs | Hourly quantiles **and** ranges for period statistics (mean error, MAE, RMSE, P1/P99, largest error) | Hourly quantiles |

**History-based model.** The range for a target hour is the distribution of past errors
at the same local hour, in a season window around the same date (or the same calendar
month, or all of history). Options: limit the history (`history_years`,
`history_start`, e.g. only since 15-minute MTUs), weight recent years more
(`halflife_years`), and scale the range by how volatile the last N days were relative to
what history expects for them (`scale_recent_days`), fading with lead time.
Period statistics are simulated by drawing whole historical days in blocks of consecutive
days (default 7), by default all from one past year per simulation, so that the strong
persistence of the errors is kept. Treating hours as independent would make the range of
a monthly mean error about 4 times too narrow.

**Hour-by-hour models.** Linear quantile regression (one model per quantile, own ADMM
solver) and gradient-boosted quantile trees (EvoTrees.jl, one model for all quantiles).
Features are chosen per model by group: `calendar`, `d2cf`, `d2cf_all` (all zones'
forecast net positions), `lags` (errors known at forecast time: day D-2 and the 7 days
before, `known_lag_days = 2`), `entsoe`, `weather`.

## Configs

Each run is a TOML file; see `configs/`:

| Config | What it does |
|---|---|
| `ranges_next_month.toml` | Ranges for next month, season window ±30 days, recency weighting, recent-volatility scaling |
| `ranges_year.toml` | Ranges for 2027 from the last 3 years, same-month matching |
| `ranges_week_custom_history.toml` | A given week, two settings side by side (history since 15-min MTUs vs all) |
| `backtest_horizon.toml` | Monthly backtest 2024–2026 of five history-based settings |
| `backtest_hourly.toml` | Monthly backtest 2025–2026 of the hour-by-hour models vs the history baseline |

Main keys:

```toml
task = "ranges"                 # or "backtest"

[target]                        # ranges only
zones = "all"                   # or ["DE_LU", "FR"]
period = "month"                # year | quarter | month | week | day | custom (+ stop = "...")
start = "next"                  # or "2027-01-01"
issue = "latest"                # information cut-off: "latest" or a date (useful to replay the past)

[backtest]                      # backtest only
period = "month"
from = "2024-01-01"
to = "2026-11-30"
lead_days = 0                   # forecast issued this many days before each period
refit_every = 1                 # hour-by-hour models: refit every N periods
reference = "all_history"       # model the skill is measured against

[[models]]                      # one or more; [model] also works for a single one
name = "season_recent"
type = "climatology"            # climatology | quantile_linear | quantile_gbm
season = "window"               # window | month | none
window_days = 30
halflife_years = 1.5            # "inf" = no recency weighting
history_years = 3               # or history_start = "2025-10-01"
scale_recent_days = 60          # 0 = off
scale_decay_days = 30
bootstrap = "by_year"           # by_year | pooled

[output]
dir = "results/..."
quantiles = [0.01, 0.05, 0.25, 0.5, 0.75, 0.95, 0.99]
bootstrap = 2000                # simulations of the period
block_days = 7
```

All options of each model are documented in its docstring (`?Climatology`,
`?QuantileLinear`, `?QuantileGBM` in the Julia REPL after `using NPFErrorForecast`).

## Outputs

`ranges`: `hourly.csv` (quantiles per target hour, realised error where known),
`profile.csv` (by hour of day, all days / weekdays / weekends), `period_stats.csv`
(5–95% ranges of each period statistic), `report.html`.

`backtest`: `backtest_periods.csv` (scores per model, zone and period), `backtest_summary.csv`
(per model and zone, plus "ALL"), `report.html`. Scores:

- **pinball loss** (MW): mean quantile loss of the hourly ranges; lower is better; rewards
  ranges that are both narrow and right. **skill** = 1 − pinball / pinball of the reference.
- **coverage**: share of hours inside the 50/90/98% ranges (ideal 0.50/0.90/0.98).
- **interval score 90**: width of the 90% range plus penalties for misses.
- **period … in 90%**: share of periods whose realised bias/MAE/P1/P99 fell inside the
  90% range; and PIT histograms (flat = calibrated).

Every forecast in a backtest is made only from data before its issue time.

## First results (data to 15 Dec 2026)

Monthly backtest Jan 2024 – Nov 2026, all 12 zones, 420 zone-months (`backtest_horizon.toml`):

- **Hourly ranges are well calibrated** with every setting: 51% / 91% / 98% of hours fall
  inside the 50/90/98% ranges using all history.
- **Season matching and recency weighting do not beat using all history** on average
  (skill −1% to 0%). The seasonal pattern (e.g. France worse in winter) is real, but small
  compared with the noise in a 2–4 year history. Scaling by recent volatility helps France
  (+1%), whose error level changed most.
- **Period statistics:** the month's mean error falls inside its 90% range in 93–94% of
  zone-months, P1 and P99 in 85%, but MAE only in 76–78%. About 22% of months were
  calmer than every simulation: error levels have fallen over the years (France: MAE
  1,800 MW in 2023, 1,060 MW in 2025) and history-only models cannot foresee that. Treat
  the MAE ranges as too narrow on the low side. Longer blocks (`block_days`) help;
  pooling days across years (`bootstrap = "pooled"`) with 3-day blocks gave only 70%.

Hour-by-hour backtest Jan 2025 – Nov 2026, six zones (`backtest_hourly.toml`):

| Model | Skill vs history | Pinball (MW) | Coverage 50/90/98% |
|---|---|---|---|
| History-based (season window, recency) | reference | 230.2 | 51 / 90 / 98% |
| Linear quantile regression (calendar, D2CF, lags) | +1.7% | 226.3 | 51 / 90 / 98% |
| Boosted trees (same features) | +1.7% | 226.3 | 49 / 89 / 97% |
| Boosted trees + all zones' D2CF net positions | +2.2% | 225.2 | 49 / 89 / 97% |

The information available at D-2 explains little of the error: about 2% better than
history overall, up to 6–7% for France (where recent error levels carry the most
information), about 1% elsewhere. The ranges stay calibrated. The D-1 inputs (ENTSO-E,
weather) are the next thing to test; they arrive after the D2CF, so they are where any
real gain should come from. Tree settings were tuned on 2024 months only, before this
backtest period.

## Data

- **JAO** (netPos and D2CF, including D2CF vertical load and generation): not downloaded
  from JAO here; `fetch.jl` copies the raw monthly files that the NPF_diff_Core repository
  updates twice a day (`data/raw/{netpos,d2cf}`), so both projects use identical data.
  To use a local clone instead, set `[data] jao_dir = "/path/to/NPF_diff_Core/data/raw"`.
- **ENTSO-E Transparency Platform**: day-ahead total load forecast (A65) and day-ahead
  wind and solar forecast (A69) per zone. Needs a free token: register on
  transparency.entsoe.eu, then email transparency@entsoe.eu asking for "Restful API access";
  the token appears in your account settings. These are published on D-1, after the D2CF,
  so they are information the NPF did not have.
- **Open-Meteo** (free, no key): 100 m wind speed, irradiance and temperature averaged over
  a few points per zone (`config/weather_points.toml`). History comes from the Historical
  Forecast API (archived model forecasts, not reanalysis), but these are short-range
  forecasts, a bit better than what was known at D-2.

The ENTSO-E and Open-Meteo downloads could not be run from the environment this was
built in; their parsers are unit-tested on sample responses. Please tell me if the first
real download fails.

Holidays (`src/calendar.jl`) are national public holidays only.

## Layout

```
src/
  timeutils.jl, calendar.jl      CET/CEST handling, holidays
  data/  panel.jl jao.jl entsoe.jl openmeteo.jl
  stats.jl                       weighted quantiles, pinball loss, coverage, PIT
  features.jl                    feature groups for the hour-by-hour models
  models/ climatology.jl conditional.jl
  config.jl, run.jl, report.jl   configs, ranges/backtest runners, HTML reports
scripts/ fetch.jl run.jl
configs/  example runs
test/     runtests.jl (74 tests: parsers, DST, holidays, solver, calibration on synthetic data, no look-ahead, end-to-end runs)
```

## Ideas for next steps

- Recalibrate the period MAE ranges on past backtest results (conformal-style), so they
  are not too narrow when error levels shift.
- Add ENTSO-E and weather features and compare `gbm_fundamentals` in `backtest_hourly.toml`.
- Forecast-update features: the change between the D2CF inputs and the D-1 forecasts
  (load, wind, solar) is the most likely driver of the error.
- A scheduled GitHub Action publishing next month's ranges to the dashboard.
