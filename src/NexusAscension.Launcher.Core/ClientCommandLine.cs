using System.Text.RegularExpressions;

namespace NexusAscension.Launcher.Core;

/// <summary>
/// The client's command line. WildStar64.exe parses it only in the argv[0]-shifted form (the first token is
/// <c>/auth</c>, not the exe path; docs/client-launch.md). Each flag may start with <c>/</c> or <c>-</c>, and its value
/// is the next whitespace-separated token. <c>/auth</c> names the login host, <c>/authNc</c> the STS host.
/// A command line with a game login holds a one-time secret: it is never logged or shown; <see cref="Redact"/> is
/// the only form that may be.
/// </summary>
public static partial class ClientCommandLine
{
    /// <summary>The retail launcher's command line (our own trace, docs/client-launch.md), on the profile's hosts.</summary>
    public static string Default(ServerProfile p, string lang = "en") =>
        $"/auth {p.LoginHost} /authNc {p.StsHost} /lang {lang} /patcher {p.LoginHost} /SettingsKey WildStar /realmDataCenterId 9";

    /// <summary>
    /// Points <paramref name="args"/> (the default, or launch.ini's own line with any extra flags the player added) at
    /// the profile's hosts, drops any login left from an earlier launch and adds this one. <paramref name="lang"/> (a
    /// <see cref="GameLanguage"/> code) overrides the line's own <c>/lang</c>; null leaves the line as it is.
    /// </summary>
    public static string Build(ServerProfile p, GameLogin? login, string? existing = null, string? lang = null)
    {
        // A stale Steam shortcut flag opts the game into Steam authentication.
        if (existing is not null)
            existing = SteamFlag().Replace(existing, "").Trim();
        string args = string.IsNullOrWhiteSpace(existing) ? Default(p, lang ?? "en") : existing.Trim();
        // a missing flag goes in front, so set /lang and /authNc first and /auth stays the first token
        if (lang is not null)
            args = SetFlag(args, "lang", lang);
        args = SetFlag(args, "authNc", p.StsHost);
        args = SetFlag(args, "auth", p.LoginHost);
        args = StripLogin(args);
        if (login is { Ok: true })
            args += $" /account {login.Login} /password {login.Password}";
        return args;
    }

    /// <summary>Removes <c>/account</c>, <c>/password</c> and <c>/authtoken</c> with their values.</summary>
    public static string StripLogin(string args) => LoginFlags().Replace(args, "").Trim();

    /// <summary>The command line with every secret value replaced, safe to show or log.</summary>
    public static string Redact(string args) => SecretValues().Replace(args, m => m.Groups[1].Value + "(redacted)");

    /// <summary>
    /// authd's one-time logins are <c>name#l&lt;id&gt;</c> and base32 secrets; account names are
    /// <c>[A-Za-z0-9][A-Za-z0-9_.-]*</c>. Anything else could split or inject on the client's command line.
    /// </summary>
    public static bool IsArgSafe(string s) => s.Length is > 0 and < 200 && char.IsAsciiLetterOrDigit(s[0]) && s.All(ch =>
        char.IsAsciiLetterOrDigit(ch) || ch is '.' or '_' or '@' or '#' or '-');

    static string SetFlag(string args, string flag, string value)
    {
        var re = new Regex($@"(?<=(?:^|\s)[/-]{Regex.Escape(flag)}\s+)\S+", RegexOptions.IgnoreCase);
        return re.IsMatch(args) ? re.Replace(args, value, 1) : $"/{flag} {value} {args}".Trim();
    }

    [GeneratedRegex(@"(?<!\S)[/-]steam(?=\s|$)\s*", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant)]
    private static partial Regex SteamFlag();

    [GeneratedRegex(@"\s*(?<![^\s])[/-](?:account|password|authtoken)\s+\S+", RegexOptions.IgnoreCase)]
    private static partial Regex LoginFlags();

    [GeneratedRegex(@"((?<![^\s])[/-](?:password|authtoken)\s+)\S+", RegexOptions.IgnoreCase)]
    private static partial Regex SecretValues();
}
