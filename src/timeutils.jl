# Time handling. All data is stored on an hourly UTC grid; "local" means Central European
# time (CET/CEST, the Core market time), computed with the EU summer-time rule so no
# time-zone package is needed.

"The 12 Core bidding zones, named as on the NPF_diff_Core dashboard."
const ZONES = ["AT", "BE", "CZ", "DE_LU", "FR", "HR", "HU", "NL", "PL", "RO", "SI", "SK"]

lastsunday(y::Integer, m::Integer) = (d = lastdayofmonth(Date(y, m)); d - Day(mod(dayofweek(d), 7)))

"Offset of Central European time from UTC (1 or 2 hours) at UTC instant `t`."
function utc_offset(t::DateTime)
    y = year(t)
    s = DateTime(lastsunday(y, 3)) + Hour(1)   # summer time starts 01:00 UTC, last Sunday of March
    e = DateTime(lastsunday(y, 10)) + Hour(1)  # and ends 01:00 UTC, last Sunday of October
    return s <= t < e ? 2 : 1
end

to_local(t::DateTime) = t + Hour(utc_offset(t))

"UTC instant of a local wall-clock time (for ambiguous October hours the first one)."
function local_to_utc(tl::DateTime)
    for off in (2, 1)
        t = tl - Hour(off)
        utc_offset(t) == off && return t
    end
    return tl - Hour(1)   # non-existent local time (spring gap): treat as CET
end

"UTC hours making up the local days `days` (23 or 25 hours on clock-change days)."
function local_days_to_utc_hours(days::AbstractVector{Date})
    out = DateTime[]
    for d in days
        t0, t1 = local_to_utc(DateTime(d)), local_to_utc(DateTime(d + Day(1)))
        append!(out, t0:Hour(1):(t1 - Hour(1)))
    end
    return out
end

parse_utc(s::AbstractString) = DateTime(first(s, 19))   # "2024-12-31T23:00:00Z" -> DateTime
parse_utc(t::DateTime) = t

"Day of year in 1:366, with 1 March = 61 in every year so seasons line up across leap years."
seasonday(d::Date) = dayofyear(d) + (isleapyear(d) || month(d) <= 2 ? 0 : 1)

"Circular distance in days between two season days."
seasondist(a::Integer, b::Integer) = (x = abs(a - b); min(x, 366 - x))
