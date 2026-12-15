# Conditional models: quantiles of the error of each hour given explanatory variables
# known at forecast time (see features.jl). They need those variables for the target
# hours, so they cover hours inside the panel (backtests, and the coming days once D2CF
# and day-ahead forecasts are published), not months ahead.

"""
    QuantileLinear(; features=["calendar","d2cf","lags"], lambda=1e-4, history_years=Inf, known_lag_days=2, max_iter=3000, tol=5e-4)

Linear quantile regression, one model per quantile, fitted with ADMM on standardised
features with a small ridge penalty `lambda`.
"""
Base.@kwdef struct QuantileLinear <: ErrorModel
    features::Vector{String} = ["calendar", "d2cf", "lags"]
    lambda::Float64 = 1e-4
    history_years::Float64 = Inf
    known_lag_days::Int = 2
    max_iter::Int = 3000
    tol::Float64 = 5e-4
end

"""
    QuantileGBM(; features=["calendar","d2cf","lags"], nrounds=300, max_depth=3, eta=0.05,
                  rowsample=0.5, colsample=0.8, min_weight=2000.0, lambda=1.0, history_years=Inf, known_lag_days=2)

Gradient-boosted trees (EvoTrees.jl) with a multi-quantile loss: one model gives all
quantiles. Captures non-linear effects and interactions between the features. The
defaults are strongly regularised (shallow trees, large leaves, row subsampling): errors
are strongly autocorrelated, so deeper trees overfit and give ranges that are too narrow
(tuned on 2024 months, before the example backtest period).
"""
Base.@kwdef struct QuantileGBM <: ErrorModel
    features::Vector{String} = ["calendar", "d2cf", "lags"]
    nrounds::Int = 300
    max_depth::Int = 3
    eta::Float64 = 0.05
    rowsample::Float64 = 0.5
    colsample::Float64 = 0.8
    min_weight::Float64 = 2000.0
    lambda::Float64 = 1.0
    history_years::Float64 = Inf
    known_lag_days::Int = 2
    seed::Int = 1
end

struct FittedConditional{M,T}
    m::M
    zone::String
    issue::DateTime
    names::Vector{String}
    mu::Vector{Float64}       # feature means (used to fill missing values at prediction)
    sd::Vector{Float64}
    ysd::Float64
    qs::Vector{Float64}
    model::T
end

"Training rows: before `issue`, inside the history window, with a known error and complete features."
function _training(m, p::Panel, zone, issue)
    zi = zindex(p, zone)
    rows = [r for r in eachindex(p.time) if p.time[r] < issue &&
            (!isfinite(m.history_years) || Dates.value(issue - p.time[r]) <= m.history_years * YEAR_MS) &&
            !isnan(p.actual[r, zi]) && !isnan(p.forecast[r, zi])]
    X, names = features(p, zone, rows; groups=m.features, known_lag_days=m.known_lag_days)
    keep = vec(all(!isnan, X; dims=2))
    y = p.actual[rows[keep], zi] .- p.forecast[rows[keep], zi]
    length(y) >= 500 || error("only $(length(y)) complete training hours for $zone before $issue; check the feature data")
    return X[keep, :], y, names
end

function _standardize(X)
    mu = vec(mean(X; dims=1)); sd = vec(std(X; dims=1))
    sd[sd .< 1e-9] .= 1.0
    return mu, sd
end

function fit_model(m::QuantileLinear, p::Panel, zone::AbstractString, issue::DateTime; qs)
    X, y, names = _training(m, p, zone, issue)
    mu, sd = _standardize(X)
    Z = hcat(ones(size(X, 1)), (X .- mu') ./ sd')
    ysd = std(y)
    B = zeros(size(Z, 2), length(qs))
    β = zeros(size(Z, 2))
    for (j, τ) in enumerate(qs)
        β = qr_admm(Z, y ./ ysd, τ; λ=m.lambda, maxit=m.max_iter, tol=m.tol, β0=β)
        B[:, j] = β
    end
    return FittedConditional(m, String(zone), issue, names, mu, sd, ysd, collect(Float64, qs), B)
end

function fit_model(m::QuantileGBM, p::Panel, zone::AbstractString, issue::DateTime; qs)
    X, y, names = _training(m, p, zone, issue)
    mu, sd = _standardize(X)
    ysd = std(y)
    params = EvoTrees.EvoTreeRegressor(loss=:multiquantile, alphas=collect(Float64, qs), nrounds=m.nrounds,
                                       max_depth=m.max_depth, eta=m.eta, rowsample=m.rowsample, colsample=m.colsample,
                                       min_weight=m.min_weight, L2=m.lambda, seed=m.seed)
    model = EvoTrees.fit(params; x_train=X, y_train=y ./ ysd, verbosity=0)
    return FittedConditional(m, String(zone), issue, names, mu, sd, ysd, collect(Float64, qs), model)
end

function predict_quantiles(f::FittedConditional, p::Panel, times::AbstractVector{DateTime}, qs)
    collect(Float64, qs) == f.qs || error("model was fitted for quantiles $(f.qs)")
    rows = [saferow(p, t) for t in times]
    any(==(0), rows) && error("conditional models need the target hours inside the data (features); got hours beyond $(p.time[end])")
    X, _ = features(p, f.zone, rows; groups=f.m.features, known_lag_days=f.m.known_lag_days)
    for j in axes(X, 2), i in axes(X, 1)
        isnan(X[i, j]) && (X[i, j] = f.mu[j])   # missing input: use its training mean
    end
    Q = _predict(f, X) .* f.ysd
    return sortrows!(Q)
end

_predict(f::FittedConditional{QuantileLinear}, X) = hcat(ones(size(X, 1)), (X .- f.mu') ./ f.sd') * f.model
_predict(f::FittedConditional{QuantileGBM}, X) = (P = f.model(X); P isa AbstractVector ? reshape(P, :, 1) : P)

"""
    qr_admm(X, y, τ; λ, maxit, tol, β0) -> β

Linear quantile regression by ADMM: minimise Σ ρ_τ(y - Xβ) + n λ/2 |β₋₁|² (no penalty on
the intercept, column 1), with adaptive penalty parameter (residual balancing).
"""
function qr_admm(X::AbstractMatrix, y::AbstractVector, τ::Real; λ::Real=1e-4, maxit::Integer=3000, tol::Real=1e-4,
                 β0=nothing, σ::Real=1.0)
    n, k = size(X)
    XtX = X' * X
    D = Diagonal(vcat(0.0, fill(n * λ, k - 1)))
    fac = cholesky(Symmetric(σ * XtX + D + 1e-9I))
    β = β0 === nothing ? zeros(k) : copy(β0)
    Xβ = X * β
    r = y .- Xβ
    u = zeros(n)
    w, rold, g = similar(y), similar(y), zeros(k)   # work buffers (no allocation in the loop)
    prox(v, s) = v > τ / s ? v - τ / s : v < (τ - 1) / s ? v - (τ - 1) / s : zero(v)
    for it in 1:maxit
        @. w = y - r - u
        mul!(g, X', w)
        β = fac \ (σ .* g)
        mul!(Xβ, X, β)
        copyto!(rold, r)
        @. r = prox(y - Xβ - u, σ)
        @. u += Xβ + r - y
        @. w = Xβ + r - y
        pres = norm(w) / sqrt(n)
        @. w = r - rold
        mul!(g, X', w)
        dres = σ * norm(g) / sqrt(n)
        pres < tol && dres < tol && break
        if it % 10 == 0 && (pres > 10dres || dres > 10pres)   # rebalance the penalty parameter
            s = pres > 10dres ? 2.0 : 0.5
            σ *= s; u ./= s
            fac = cholesky(Symmetric(σ * XtX + D + 1e-9I))
        end
    end
    return β
end
