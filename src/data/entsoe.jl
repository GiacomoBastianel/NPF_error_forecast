# ENTSO-E Transparency Platform: day-ahead total load forecast and day-ahead wind and solar
# generation forecasts per Core bidding zone.
#
# Needs a (free) security token: register on https://transparency.entsoe.eu, then ask
# transparency@entsoe.eu for "Restful API access"; the token appears in your account
# settings. Pass it as the ENTSOE_TOKEN environment variable.
#
# Note on timing: these forecasts are published on D-1, after the D2CF (D-2) was built,
# so in the models they are information that the net position forecast did not have.

const ENTSOE_API = "https://web-api.tp.entsoe.eu/api"
const ENTSOE_EIC = Dict(
    "AT" => "10YAT-APG------L", "BE" => "10YBE----------2", "CZ" => "10YCZ-CEPS-----N",
    "DE_LU" => "10Y1001A1001A82H", "FR" => "10YFR-RTE------C", "HR" => "10YHR-HEP------M",
    "HU" => "10YHU-MAVIR----U", "NL" => "10YNL----------L", "PL" => "10YPL-AREA-----S",
    "RO" => "10YRO-TEL------P", "SI" => "10YSI-ELES-----O", "SK" => "10YSK-SEPS-----K")

# variable => (documentType, processType, domain parameter, psrTypes summed (empty = all))
const ENTSOE_QUERIES = Dict(
    "entsoe_load" => ("A65", "A01", "outBiddingZone_Domain", String[]),
    "entsoe_wind" => ("A69", "A01", "in_Domain", ["B18", "B19"]),   # wind offshore + onshore
    "entsoe_solar" => ("A69", "A01", "in_Domain", ["B16"]),
)

_children(n::EzXML.Node, name) = [c for c in EzXML.eachelement(n) if EzXML.nodename(c) == name]
_child(n::EzXML.Node, name) = (c = _children(n, name); isempty(c) ? nothing : c[1])
_text(n::EzXML.Node, name) = (c = _child(n, name); c === nothing ? nothing : strip(EzXML.nodecontent(c)))

function _resolution_minutes(s::AbstractString)
    m = match(r"^PT(\d+)M$", s); m !== nothing && return parse(Int, m.captures[1])
    m = match(r"^PT(\d+)H$", s); m !== nothing && return 60parse(Int, m.captures[1])
    s == "P1D" && return 1440
    error("unsupported ENTSO-E resolution $s")
end

_entsoe_time(s) = DateTime(replace(s, "Z" => ""), length(s) > 17 ? dateformat"yyyy-mm-ddTHH:MM:SS" : dateformat"yyyy-mm-ddTHH:MM")

"""
    parse_entsoe(xml; psr=String[]) -> (hours, values)

Hourly means of all time series in an ENTSO-E market document (`GL_MarketDocument`),
summed over series whose `psrType` is in `psr` (all series when `psr` is empty). Handles
15/30/60-minute resolutions and both fixed (A01) and variable-block (A03) curve types.
An acknowledgement document ("no matching data") gives empty vectors.
"""
function parse_entsoe(xml::AbstractString; psr::AbstractVector{<:AbstractString}=String[])
    doc = EzXML.parsexml(xml)
    root = EzXML.root(doc)
    sums = Dict{DateTime,Float64}()     # hourly sum over series of hourly means
    EzXML.nodename(root) == "Acknowledgement_MarketDocument" && return DateTime[], Float64[]
    for ts in _children(root, "TimeSeries")
        if !isempty(psr)
            mp = _child(ts, "MktPSRType")
            (mp === nothing || _text(mp, "psrType") ∉ psr) && continue
        end
        curve = something(_text(ts, "curveType"), "A01")
        for per in _children(ts, "Period")
            ti = _child(per, "timeInterval")
            t0, t1 = _entsoe_time(_text(ti, "start")), _entsoe_time(_text(ti, "end"))
            res = _resolution_minutes(_text(per, "resolution"))
            n = Int(Dates.value(t1 - t0) ÷ (60_000 * res))
            v = fill(NaN, n)
            pts = sort([(parse(Int, _text(p, "position")), parse(Float64, _text(p, "quantity"))) for p in _children(per, "Point")])
            for (k, (pos, q)) in enumerate(pts)
                stop = curve == "A03" ? (k < length(pts) ? pts[k+1][1] - 1 : n) : pos   # A03: value holds until next point
                for i in pos:min(stop, n)
                    v[i] = q
                end
            end
            times = [t0 + Minute(res * (i - 1)) for i in 1:n]
            hs, ms = hourly_mean(times, v)
            for (h, m) in zip(hs, ms)
                sums[h] = get(sums, h, 0.0) + m
            end
        end
    end
    hs = sort!(collect(keys(sums)))
    return hs, [sums[h] for h in hs]
end

"""
    clean_token(t)

The token without surrounding spaces, line breaks, quotes or invisible characters that
copy-pasting or `setx` can add. Warns (without showing the token) if it still does not look
like a 36-character ENTSO-E token.
"""
function clean_token(t::AbstractString)
    c = strip(t, [' ', '\t', '\n', '\r', '"', '\'', '\ufeff', '\u200b', '\u00a0'])
    if !isempty(c) && !occursin(r"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$", c)
        bad = unique(filter(ch -> !(isxdigit(ch) || ch == '-'), collect(c)))
        @warn "The ENTSO-E token does not look like the usual 36-character token" length = length(c) unexpected_characters = isempty(bad) ? "none" : join(repr.(bad), " ")
    end
    return String(c)
end

function entsoe_url(token, var::AbstractString, zone::AbstractString, t0::DateTime, t1::DateTime)
    doc, proc, dom, _ = ENTSOE_QUERIES[var]
    f(t) = Dates.format(t, "yyyymmddHHMM")
    return "$ENTSOE_API?securityToken=$token&documentType=$doc&processType=$proc&$dom=$(ENTSOE_EIC[zone])&periodStart=$(f(t0))&periodEnd=$(f(t1))"
end

"""
    fetch_entsoe(cache_dir; token=ENV["ENTSOE_TOKEN"], zones=ZONES, from=Date(2022,6,1), to=today()+Day(2), refresh_months=2)

Download the ENTSO-E variables in `ENTSOE_QUERIES` month by month into
`cache_dir/<variable>/<zone>/YYYY-MM.csv` (UTC hour, value). Cached months are skipped
except the last `refresh_months`.
"""
function fetch_entsoe(cache_dir::AbstractString; token::AbstractString=get(ENV, "ENTSOE_TOKEN", ""),
                      zones=ZONES, vars=collect(keys(ENTSOE_QUERIES)), from::Date=Date(2022, 6, 1),
                      to::Date=today() + Day(2), refresh_months::Integer=2, verbose::Bool=true)
    token = clean_token(token)
    isempty(token) && error("set the ENTSOE_TOKEN environment variable (see src/data/entsoe.jl)")
    months = collect(firstdayofmonth(from):Month(1):firstdayofmonth(to))
    failed = String[]
    for var in vars, z in zones
        dir = mkpath(joinpath(cache_dir, var, z))
        for (k, m) in enumerate(months)
            path = joinpath(dir, Dates.format(m, "yyyy-mm") * ".csv")
            isfile(path) && k <= length(months) - refresh_months && continue
            t0 = local_to_utc(DateTime(m)); t1 = local_to_utc(DateTime(m + Month(1)))
            label = "$var $z $(Dates.format(m, "yyyy-mm"))"
            try
                xml = _entsoe_get(entsoe_url(token, var, z, t0, t1))
                hs, vs = parse_entsoe(xml; psr=ENTSOE_QUERIES[var][4])
                CSV.write(path, DataFrame(time_utc=hs, value=vs))
                verbose && println("  entsoe $label: $(length(hs)) h")
            catch err
                err isa InterruptException && rethrow()
                push!(failed, label)
                @warn "skipped $label (run the fetch again later to retry)" reason = _redact(sprint(showerror, err))
            end
            sleep(0.2)   # stay well below the 400 requests/minute limit
        end
    end
    isempty(failed) || @warn "$(length(failed)) ENTSO-E month(s) could not be downloaded; run the fetch again to retry only those" failed
    return cache_dir
end

"Downloader that waits up to 2 minutes for a slow server to start sending (ENTSO-E can be slow)."
function patient_downloader()
    d = Downloads.Downloader()
    d.easy_hook = (easy, info) -> Downloads.Curl.setopt(easy, Downloads.Curl.CURLOPT_LOW_SPEED_TIME, 120)
    return d
end

function _entsoe_get(url; tries=4)
    for k in 1:tries
        io = IOBuffer()
        r = Downloads.request(url; output=io, throw=false, downloader=patient_downloader(), timeout=600)
        body = String(take!(io))
        status = r isa Downloads.Response ? r.status : 0
        status == 200 && return body
        # "no matching data" comes back as an acknowledgement document with status 400
        occursin("Acknowledgement_MarketDocument", body) && return body
        # retry only what can pass later: rate limiting, server errors, network failures
        if k == tries || !(status == 0 || status == 429 || status >= 500)
            reason = status == 0 ? "no answer: " * _redact(r isa Downloads.RequestError ? r.message : string(r)) : "HTTP $status"
            error("ENTSO-E request failed ($reason) for\n  $(_redact(url))\nENTSO-E says: $(_readable(body))")
        end
        sleep(10k)
    end
end

"The URL with the security token hidden, safe to show or paste."
_redact(s) = replace(s, r"securityToken=[^&\s\"]*" => "securityToken=***")

"Plain text of an XML or HTML error body (tags, styles and scripts removed), at most 600 characters."
function _readable(body::AbstractString)
    t = replace(body, r"<(style|script)[^>]*>.*?</\1>"s => " ")
    t = replace(t, r"<[^>]+>" => " ", "&nbsp;" => " ", "&amp;" => "&", "&lt;" => "<", "&gt;" => ">")
    t = strip(replace(t, r"\s+" => " "))
    return isempty(t) ? "(empty response)" : first(t, 600)
end

"Attach every cached ENTSO-E variable in `cache_dir` to the panel."
function load_entsoe!(p::Panel, cache_dir::AbstractString)
    isdir(cache_dir) || return p
    for var in readdir(cache_dir), z in readdir(joinpath(cache_dir, var))
        files = filter(f -> endswith(f, ".csv"), readdir(joinpath(cache_dir, var, z); join=true))
        isempty(files) && continue
        df = vcat((CSV.read(f, DataFrame; types=Dict(:time_utc => DateTime, :value => Float64)) for f in files)...)
        nrow(df) == 0 && continue
        attach!(p, var, df.time_utc, reshape(df.value, :, 1), [z])
    end
    return p
end
