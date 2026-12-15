# National public holidays of the Core zones, used as model features.
# Lists cover nation-wide holidays only (no regional ones such as German state holidays);
# edit HOLIDAY_RULES if you want to add or change days.

"Western (Gregorian) Easter Sunday, anonymous Gregorian algorithm."
function easter(y::Integer)
    a = y % 19; b = y ÷ 100; c = y % 100; d = b ÷ 4; e = b % 4
    f = (b + 8) ÷ 25; g = (b - f + 1) ÷ 3; h = (19a + b - d - g + 15) % 30
    i = c ÷ 4; k = c % 4; l = (32 + 2e + 2i - h - k) % 7
    m = (a + 11h + 22l) ÷ 451
    month = (h + l - 7m + 114) ÷ 31; day = (h + l - 7m + 114) % 31 + 1
    return Date(y, month, day)
end

"Orthodox Easter Sunday as a Gregorian date (Meeus' Julian algorithm, valid 1900-2099)."
function orthodox_easter(y::Integer)
    a = y % 4; b = y % 7; c = y % 19
    d = (19c + 15) % 30; e = (2a + 4b - d + 34) % 7
    month = (d + e + 114) ÷ 31; day = (d + e + 114) % 31 + 1
    return Date(y, month, day) + Day(13)
end

# (month, day) fixed dates and offsets from (Western or Orthodox) Easter Sunday.
const _COMMON_FIXED = [(1, 1), (12, 25)]
const HOLIDAY_RULES = Dict(
    "AT" => (fixed=[(1, 6), (5, 1), (8, 15), (10, 26), (11, 1), (12, 8), (12, 26)], easter=[1, 39, 50, 60], orthodox=Int[]),
    "BE" => (fixed=[(5, 1), (7, 21), (8, 15), (11, 1), (11, 11)], easter=[1, 39, 50], orthodox=Int[]),
    "CZ" => (fixed=[(5, 1), (5, 8), (7, 5), (7, 6), (9, 28), (10, 28), (11, 17), (12, 24), (12, 26)], easter=[-2, 1], orthodox=Int[]),
    "DE_LU" => (fixed=[(5, 1), (10, 3), (12, 26)], easter=[-2, 1, 39, 50], orthodox=Int[]),
    "FR" => (fixed=[(5, 1), (5, 8), (7, 14), (8, 15), (11, 1), (11, 11)], easter=[1, 39, 50], orthodox=Int[]),
    "HR" => (fixed=[(1, 6), (5, 1), (5, 30), (6, 22), (8, 5), (8, 15), (11, 1), (11, 18), (12, 26)], easter=[1, 60], orthodox=Int[]),
    "HU" => (fixed=[(3, 15), (5, 1), (8, 20), (10, 23), (11, 1), (12, 26)], easter=[-2, 1, 50], orthodox=Int[]),
    "NL" => (fixed=[(5, 5), (12, 26)], easter=[1, 39, 50], orthodox=Int[]),            # King's Day added below
    "PL" => (fixed=[(1, 6), (5, 1), (5, 3), (8, 15), (11, 1), (11, 11), (12, 24), (12, 26)], easter=[1, 60], orthodox=Int[]),
    "RO" => (fixed=[(1, 2), (1, 6), (1, 7), (1, 24), (5, 1), (6, 1), (8, 15), (11, 30), (12, 1), (12, 26)], easter=Int[], orthodox=[-2, 1, 50]),
    "SI" => (fixed=[(1, 2), (2, 8), (4, 27), (5, 1), (5, 2), (6, 25), (8, 15), (10, 31), (11, 1), (12, 26)], easter=[1], orthodox=Int[]),
    "SK" => (fixed=[(1, 6), (5, 1), (5, 8), (7, 5), (8, 29), (9, 15), (11, 1), (11, 17), (12, 24), (12, 26)], easter=[-2, 1], orthodox=Int[]),
)

const _HOLIDAY_CACHE = Dict{Tuple{String,Int},Set{Date}}()

"Set of national public holidays of `zone` in year `y`."
function holidays(zone::AbstractString, y::Integer)
    get!(_HOLIDAY_CACHE, (String(zone), Int(y))) do
        r = HOLIDAY_RULES[zone]
        s = Set{Date}(Date(y, m, d) for (m, d) in vcat(_COMMON_FIXED, r.fixed))
        foreach(o -> push!(s, easter(y) + Day(o)), r.easter)
        foreach(o -> push!(s, orthodox_easter(y) + Day(o)), r.orthodox)
        if zone == "NL"   # King's Day: 27 April, moved to the 26th when the 27th is a Sunday
            k = Date(y, 4, 27); push!(s, dayofweek(k) == 7 ? k - Day(1) : k)
        end
        zone == "PL" && y < 2025 && delete!(s, Date(y, 12, 24))   # Christmas Eve is a holiday in Poland from 2025
        zone == "RO" && y < 2024 && foreach(d -> delete!(s, Date(y, 1, d)), (6, 7))  # Epiphany/St John from 2024
        s
    end
end

isholiday(zone::AbstractString, d::Date) = d in holidays(zone, year(d))
