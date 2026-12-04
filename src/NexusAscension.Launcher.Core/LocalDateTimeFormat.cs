using System.Globalization;

namespace NexusAscension.Launcher.Core;

/// <summary>
/// Formats feed dates and UTC instants in the user's local timezone (<see cref="TimeZoneInfo.Local"/>) and OS culture
/// (<see cref="CultureInfo.CurrentCulture"/>), so Melbourne (UTC+11) dates and UTC maintenance windows never appear a
/// day ahead or in raw UTC to players elsewhere.
/// </summary>
public static class LocalDateTimeFormat
{
    static readonly TimeSpan MelbourneDefaultOffset = TimeSpan.FromHours(11);

    /// <summary>Resolves a UTC instant or a Melbourne calendar date ("yyyy-MM-dd" or "d MMMM yyyy") to the user's local date/time.</summary>
    public static DateTimeOffset? ToLocal(DateTimeOffset? instant, string? fallbackDate, TimeZoneInfo? tz = null)
    {
        TimeZoneInfo target = tz ?? TimeZoneInfo.Local;
        if (instant is { } ts)
            return TimeZoneInfo.ConvertTime(ts, target);
        if (string.IsNullOrWhiteSpace(fallbackDate))
            return null;
        string s = fallbackDate.Trim();
        if (DateOnly.TryParseExact(s, "yyyy-MM-dd", CultureInfo.InvariantCulture, DateTimeStyles.None, out DateOnly isoDay)
            || DateOnly.TryParseExact(s, "d MMMM yyyy", CultureInfo.InvariantCulture, DateTimeStyles.None, out isoDay))
        {
            var melbourneStart = new DateTimeOffset(isoDay.Year, isoDay.Month, isoDay.Day, 0, 0, 0, MelbourneOffsetFor(isoDay));
            return TimeZoneInfo.ConvertTime(melbourneStart, target);
        }
        return null;
    }

    /// <summary>True when <paramref name="instant"/> carries an exact publish clock rather than a Melbourne start-of-day anchor.</summary>
    public static bool HasExactClock(DateTimeOffset? instant)
    {
        if (instant is not { } ts)
            return false;
        DateTimeOffset utc = ts.ToUniversalTime();
        // Melbourne midnight is 13:00:00Z (AEDT, UTC+11) or 14:00:00Z (AEST, UTC+10) with zero minutes/seconds.
        return !(utc.Minute == 0 && utc.Second == 0 && (utc.Hour == 13 || utc.Hour == 14));
    }

    /// <summary>Short month and day in the user's culture, e.g. "Dec 4" (en-US), "4 Dec" (en-GB/AU), "4. Dez." (de-DE).</summary>
    public static string MonthDay(DateOnly d, CultureInfo? culture = null)
    {
        CultureInfo c = culture ?? CultureInfo.CurrentCulture;
        string abbr = c.DateTimeFormat.GetAbbreviatedMonthName(d.Month);
        bool monthFirst = c.DateTimeFormat.MonthDayPattern.TrimStart().StartsWith('M');
        if (monthFirst)
            return $"{abbr} {d.Day}";
        string dot = c.TwoLetterISOLanguageName == "de" ? "." : "";
        return $"{d.Day}{dot} {abbr}";
    }

    /// <summary>Medium date with year in the user's culture, e.g. "Dec 4, 2026" (en-US), "4 Dec 2026" (en-GB/AU), "4. Dez. 2026" (de-DE).</summary>
    public static string MediumDate(DateOnly d, CultureInfo? culture = null)
    {
        CultureInfo c = culture ?? CultureInfo.CurrentCulture;
        string abbr = c.DateTimeFormat.GetAbbreviatedMonthName(d.Month);
        bool monthFirst = c.DateTimeFormat.MonthDayPattern.TrimStart().StartsWith('M');
        if (monthFirst)
            return $"{abbr} {d.Day}, {d.Year}";
        string dot = c.TwoLetterISOLanguageName == "de" ? "." : "";
        return $"{d.Day}{dot} {abbr} {d.Year}";
    }

    /// <summary>Long date with full month and year (no weekday), e.g. "December 4, 2026" (en-US), "4 December 2026" (en-GB/AU), "4. Dezember 2026" (de-DE).</summary>
    public static string LongDate(DateOnly d, CultureInfo? culture = null)
    {
        CultureInfo c = culture ?? CultureInfo.CurrentCulture;
        string full = c.DateTimeFormat.GetMonthName(d.Month);
        bool monthFirst = c.DateTimeFormat.MonthDayPattern.TrimStart().StartsWith('M');
        if (monthFirst)
            return $"{full} {d.Day}, {d.Year}";
        string dot = c.TwoLetterISOLanguageName == "de" ? "." : "";
        return $"{d.Day}{dot} {full} {d.Year}";
    }

    /// <summary>Local date, clock time, and UTC offset, e.g. "Dec 4, 2026, 3:05 PM (UTC-5)" or "4. Dez. 2026, 21:05 (UTC+1)".</summary>
    public static string DateTimeWithZone(DateTimeOffset instant, TimeZoneInfo? tz = null, CultureInfo? culture = null)
    {
        CultureInfo c = culture ?? CultureInfo.CurrentCulture;
        DateTimeOffset local = TimeZoneInfo.ConvertTime(instant, tz ?? TimeZoneInfo.Local);
        var day = DateOnly.FromDateTime(local.DateTime);
        string clock = local.DateTime.ToString("t", c).Replace('\u202F', ' ').Replace('\u00A0', ' ');
        return $"{MediumDate(day, c)}, {clock} ({UtcOffsetLabel(local.Offset)})";
    }

    /// <summary>Formats a server status / maintenance notice with local start/end times when structured timestamps are provided.</summary>
    public static string? FormatStatusNotice(FeedStatus? status, DateTimeOffset? now = null, TimeZoneInfo? tz = null, CultureInfo? culture = null)
    {
        if (status is null || (status.State == "online" && status.Message is null && status.StartsAt is null))
            return null;

        DateTimeOffset refNow = now ?? DateTimeOffset.UtcNow;
        string? raw = status.RawMessage ?? status.Message;

        if (status.StartsAt is { } starts)
        {
            if (refNow < starts)
            {
                string startText = DateTimeWithZone(starts, tz, culture);
                return string.IsNullOrWhiteSpace(raw)
                    ? $"Planned maintenance {startText}."
                    : $"Planned maintenance {startText}: {raw}";
            }
            if (status.State == "maintenance")
            {
                string window = status.EndsAt is { } ends
                    ? $"until about {DateTimeWithZone(ends, tz, culture)}"
                    : $"started {DateTimeWithZone(starts, tz, culture)}";
                return string.IsNullOrWhiteSpace(raw)
                    ? $"The server is down for maintenance ({window})."
                    : $"{raw} ({window})";
            }
        }

        return status.Message ?? status.State switch
        {
            "maintenance" => "The server is down for maintenance.",
            "offline" => "The server is offline.",
            "degraded" => "The server is having problems.",
            _ => null,
        };
    }

    public static string UtcOffsetLabel(TimeSpan offset)
    {
        if (offset == TimeSpan.Zero)
            return "UTC";
        string sign = offset < TimeSpan.Zero ? "-" : "+";
        TimeSpan abs = offset.Duration();
        return abs.Minutes == 0 ? $"UTC{sign}{abs.Hours}" : $"UTC{sign}{abs.Hours}:{abs.Minutes:00}";
    }

    static TimeSpan MelbourneOffsetFor(DateOnly d)
    {
        try
        {
            TimeZoneInfo mel = TimeZoneInfo.FindSystemTimeZoneById("Australia/Melbourne");
            return mel.GetUtcOffset(new DateTime(d.Year, d.Month, d.Day, 12, 0, 0, DateTimeKind.Unspecified));
        }
        catch (Exception ex) when (ex is TimeZoneNotFoundException or InvalidTimeZoneException)
        {
            return MelbourneDefaultOffset;
        }
    }
}
